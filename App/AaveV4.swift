import Foundation

/// Aave V4 hub-and-spoke positions.
///
/// A hub holds liquidity. A spoke is the user-facing market. A reserve is one
/// asset on one spoke, keyed by reserveId, never by symbol: the same token
/// can appear on several spokes. Health uses the position's pinned dynamic
/// config, not the reserve's latest config.
///
/// On-chain reads are primary. The public V4 GraphQL API lists spokes and is
/// a fallback when a spoke's chain read fails.
enum AaveV4 {

    static let protocolName = "Aave V4"

    /// Value unit for `totalCollateralValue`: USD scaled by 1e26.
    static let collateralValueScale = 26
    /// `totalDebtValueRay` is Value * RAY, and Value is 1e26, so 1e53.
    static let debtValueRayScale = 53

    static func rpc(for chain: WalletChain) -> String? {
        Lending.rpc[chain] ?? {
            switch chain {
            case .ethereum: "https://ethereum-rpc.publicnode.com"
            case .base: "https://base-rpc.publicnode.com"
            default: nil
            }
        }()
    }

    static func scan(user: String, chains: Set<WalletChain>, only: Set<String>?) async -> Lending.Scan {
        var out = Lending.Scan()
        let targets = chains.filter { AaveV4API.chainID($0) != nil && rpc(for: $0) != nil }
        for chain in targets {
            let chainKey = Lending.v4ScopeKey(chain)
            if let only, !only.contains(chainKey), !only.contains(where: { $0.hasPrefix(chainKey + ":") }) {
                continue
            }
            guard let chainId = AaveV4API.chainID(chain), let rpc = rpc(for: chain) else { continue }
            let spokes = await AaveV4API.spokes(chainId: chainId)
            if spokes.isEmpty {
                out.failed.insert(chainKey)
                continue
            }
            var chainAnswered = true
            await withTaskGroup(of: (AaveV4API.Spoke, Bool, Lending.Position?).self) { group in
                for spoke in spokes {
                    group.addTask {
                        let (ok, position) = await fetch(spoke: spoke, chain: chain, rpc: rpc, user: user)
                        return (spoke, ok, position)
                    }
                }
                for await (spoke, ok, position) in group {
                    let key = Lending.v4ScopeKey(chain, spoke: spoke.address)
                    if ok { out.answered.insert(key) }
                    else {
                        chainAnswered = false
                        out.failed.insert(key)
                    }
                    if let position { out.positions.append(position) }
                    if !ok, let fallback = await AaveV4API.position(spoke: spoke, chain: chain, user: user) {
                        out.positions.append(fallback)
                    }
                }
            }
            if chainAnswered { out.answered.insert(chainKey) }
            else { out.failed.insert(chainKey) }
        }
        return out
    }

    /// One spoke. `(true, nil)` means the spoke answered and the wallet has
    /// nothing there. `(false, nil)` means the read failed.
    static func fetch(spoke: AaveV4API.Spoke, chain: WalletChain, rpc: String, user: String) async -> (Bool, Lending.Position?) {
        let userWord = Lending.addressWord(user)
        guard let account = await Lending.ethCall(rpc: rpc, to: spoke.address,
                                                   data: Lending.callData("bf92857c", userWord)),
              account.count >= 7 else { return (false, nil) }

        let healthWad = Lending.uint(account[2])
        let collateralValue = Lending.uint(account[3])
        let debtRay = Lending.uint(account[4])
        let collateralUSD = collateralValue / Lending.pow10(collateralValueScale)
        let debtUSD = debtRay / Lending.pow10(debtValueRayScale)
        // Account totals leave out supplies whose collateral flag is off, so a
        // supply-only spoke can read as all zeros. Always walk the reserves.
        // Treating a zero total as empty would miss that supply on import and
        // let a later refresh clear a stored V4 loan as repaid.

        let health: Decimal? = debtRay > 0 && healthWad > 0 && !account[2].allSatisfy({ $0 == "f" })
            ? healthWad / Lending.pow10(18) : nil
        // Word 0 is the user risk premium in BPS. Effective borrow rate is
        // the hub drawn rate times (1 + premium).
        let riskPremiumBPS = Lending.uint(account[0])

        guard let countWords = await Lending.ethCall(rpc: rpc, to: spoke.address, data: "0x99806546"),
              let countWord = countWords.first else { return (false, nil) }
        let reserveCount = Lending.int(Lending.uint(countWord))
        guard reserveCount >= 0, reserveCount < 256 else { return (false, nil) }

        guard let oracle = await Lending.addressCall(rpc: rpc, to: spoke.address, selector: "38013f02") else {
            return (false, nil)
        }
        let oracleDecimals: Int
        if let decWords = await Lending.ethCall(rpc: rpc, to: oracle, data: "0x313ce567"),
           let first = decWords.first, let d = Lending.tokenDecimals(Lending.uint(first)) {
            oracleDecimals = d
        } else {
            oracleDecimals = 8
        }

        var collateral: [Lending.Leg] = []
        var debt: [Lending.Leg] = []
        var fullyRead = true
        let ids = Array(0..<reserveCount)
        let batches = stride(from: 0, to: ids.count, by: 4).map { Array(ids[$0..<min($0 + 4, ids.count)]) }
        for batch in batches {
            await withTaskGroup(of: ReserveRead?.self) { group in
                for reserveId in batch {
                    group.addTask {
                        await readReserve(reserveId: reserveId, spoke: spoke.address, oracle: oracle,
                                          oracleDecimals: oracleDecimals, rpc: rpc, user: user, chain: chain,
                                          riskPremiumBPS: riskPremiumBPS)
                    }
                }
                for await row in group {
                    guard let row else { fullyRead = false; continue }
                    if let leg = row.collateral { collateral.append(leg) }
                    if let leg = row.debt { debt.append(leg) }
                }
            }
        }

        guard fullyRead || !collateral.isEmpty || !debt.isEmpty else { return (false, nil) }
        if collateral.isEmpty && debt.isEmpty {
            return (fullyRead && collateralValue == 0 && debtRay == 0, nil)
        }

        func total(_ legs: [Lending.Leg], fallback: Decimal) -> Decimal {
            guard legs.allSatisfy({ $0.unitPriceUSD != nil }) else { return fallback }
            return legs.reduce(Decimal(0)) { $0 + $1.amount * ($1.unitPriceUSD ?? 0) }
        }
        return (true, Lending.Position(
            protocolName: protocolName,
            chain: chain.rawValue,
            chainLabel: chain.label,
            wallet: user,
            collateral: collateral.sorted { $0.amount > $1.amount },
            debt: debt.sorted { $0.amount > $1.amount },
            collateralUSD: total(collateral, fallback: collateralUSD),
            debtUSD: total(debt, fallback: debtUSD),
            healthFactor: health,
            representedTokens: [],
            fullyRead: fullyRead,
            spokeName: spoke.name,
            spokeAddress: spoke.address.lowercased()))
    }

    private struct ReserveRead: Sendable {
        var collateral: Lending.Leg?
        var debt: Lending.Leg?
    }

    private static func readReserve(
        reserveId: Int, spoke: String, oracle: String, oracleDecimals: Int,
        rpc: String, user: String, chain: WalletChain, riskPremiumBPS: Decimal
    ) async -> ReserveRead? {
        let idWord = uintWord(reserveId)
        let userWord = Lending.addressWord(user)
        async let suppliedW = Lending.ethCall(rpc: rpc, to: spoke, data: Lending.callData("f1568a89", idWord + userWord))
        async let debtW = Lending.ethCall(rpc: rpc, to: spoke, data: Lending.callData("9b7172a6", idWord + userWord))
        let (suppliedWords, debtWords) = await (suppliedW, debtW)
        guard let suppliedWords, let suppliedFirst = suppliedWords.first,
              let debtWords, let debtFirst = debtWords.first else { return nil }
        let supplied = Lending.uint(suppliedFirst)
        let owed = Lending.uint(debtFirst)
        guard supplied > 0 || owed > 0 else { return ReserveRead() }

        async let reserveW = Lending.ethCall(rpc: rpc, to: spoke, data: Lending.callData("77778db3", idWord))
        async let statusW = Lending.ethCall(rpc: rpc, to: spoke, data: Lending.callData("a2a522f1", idWord + userWord))
        async let posW = Lending.ethCall(rpc: rpc, to: spoke, data: Lending.callData("869da9db", idWord + userWord))
        async let priceW = Lending.ethCall(rpc: rpc, to: oracle, data: Lending.callData("d45c35ff", idWord))
        let (reserveWords, statusWords, posWords, priceWords) = await (reserveW, statusW, posW, priceW)
        guard let reserveWords, reserveWords.count >= 4,
              let decimals = Lending.tokenDecimals(Lending.uint(reserveWords[3])) else { return nil }
        let underlying = Lending.address(fromWord: reserveWords[0])
        guard !Lending.isZero(underlying) else { return nil }

        let collateralOn = statusWords.flatMap { $0.first }.map { Lending.uint($0) != 0 } ?? true
        var threshold: Decimal?
        if supplied > 0, let posWords, posWords.count >= 5 {
            let dynKey = Lending.int(Lending.uint(posWords[4]))
            if let dyn = await Lending.ethCall(rpc: rpc, to: spoke,
                                               data: Lending.callData("ec17bb00", idWord + uintWord(dynKey, width: 64))),
               let cf = dyn.first {
                let bps = Lending.uint(cf)
                if bps > 0 { threshold = bps / 10_000 }
            }
        }

        guard let symW = await Lending.ethCall(rpc: rpc, to: underlying, data: "0x95d89b41"),
              let rawSymbol = Lending.decodeSymbol(symW), !rawSymbol.isEmpty else { return nil }
        let symbol = Lending.displaySymbol(for: underlying, chain: chain, tokenSymbol: rawSymbol)
        let scale = Lending.pow10(decimals)
        let px: Decimal? = priceWords.flatMap { $0.isEmpty ? nil : Lending.uint($0[0]) / Lending.pow10(oracleDecimals) }
        let price = (px ?? 0) > 0 ? px : nil
        let hub = Lending.address(fromWord: reserveWords[1])
        let assetId = Lending.int(Lending.uint(reserveWords[2]))
        let rates = await hubRates(rpc: rpc, hub: hub, assetId: assetId, riskPremiumBPS: riskPremiumBPS)

        var out = ReserveRead()
        if supplied > 0 {
            out.collateral = Lending.Leg(
                symbol: symbol, amount: supplied / scale, underlying: underlying.lowercased(),
                unitPriceUSD: price, liquidationThreshold: threshold, usedAsCollateral: collateralOn,
                supplyAPY: rates.supply)
        }
        if owed > 0 {
            out.debt = Lending.Leg(
                symbol: symbol, amount: owed / scale, underlying: underlying.lowercased(),
                unitPriceUSD: price, borrowAPY: rates.borrow, baseBorrowAPY: rates.base)
        }
        return out
    }

    /// Hub drawn rate, supply rate, and the user's effective borrow rate.
    /// `getAsset` words: 0 liquidity, 4 swept, 6 drawnShares, 8 liquidityFee,
    /// 9 drawnIndex, 10 drawnRate. Rates are ray.
    private static func hubRates(
        rpc: String, hub: String, assetId: Int, riskPremiumBPS: Decimal
    ) async -> (supply: Decimal?, borrow: Decimal?, base: Decimal?) {
        guard !Lending.isZero(hub), assetId >= 0 else { return (nil, nil, nil) }
        let idWord = uintWord(assetId)
        async let rateW = Lending.ethCall(rpc: rpc, to: hub, data: Lending.callData("8accc4a3", idWord))
        async let assetW = Lending.ethCall(rpc: rpc, to: hub, data: Lending.callData("eac8f5b8", idWord))
        let (rateWords, assetWords) = await (rateW, assetW)
        let ray = LoanRateMath.ray
        let base: Decimal? = rateWords.flatMap { $0.first }.map { Lending.uint($0) / ray }
            ?? assetWords.flatMap { $0.count > 10 ? Lending.uint($0[10]) / ray : nil }
        guard let base else { return (nil, nil, nil) }
        let effectiveAPR = LoanRateMath.effectiveBorrowAPY(base: base, riskPremiumBPS: riskPremiumBPS)
        let borrow = LoanRateMath.apy(fromAPR: effectiveAPR)
        let baseAPY = LoanRateMath.apy(fromAPR: base)
        var supply: Decimal?
        if let assetWords, assetWords.count > 10 {
            let liquidity = Lending.uint(assetWords[0])
            let swept = Lending.uint(assetWords[4])
            let drawnShares = Lending.uint(assetWords[6])
            let drawnIndex = Lending.uint(assetWords[9])
            let fee = Lending.uint(assetWords[8])
            let drawn = drawnShares * drawnIndex / ray
            if let util = LoanRateMath.utilization(liquidity: liquidity, drawn: drawn, swept: swept) {
                let supplyAPR = LoanRateMath.supplyAPY(drawnRate: base, utilization: util, liquidityFeeBPS: fee)
                supply = LoanRateMath.apy(fromAPR: supplyAPR)
            }
        }
        return (supply, borrow, baseAPY)
    }

    static func uintWord(_ value: Int, width: Int = 64) -> String {
        let hex = String(max(0, value), radix: 16)
        return String(repeating: "0", count: max(0, width - hex.count)) + hex
    }
}
