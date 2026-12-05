import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(os)
import os
#endif

/// Aave's public GraphQL API (https://api.v3.aave.com/graphql, no key).
///
/// Two jobs, both secondary to the chain read in Lending.swift:
/// - Fallback. When the chain read of an Aave market fails, the API's
///   supplies, borrows and health factor stand in so the loan still shows.
///   The result is marked `.aaveAPI` and is never treated as "answered", so it
///   cannot clear a loan from the ledger.
/// - Cross-check. After a good chain read, the API's health factor is
///   compared and a gap above `tolerance` is logged.
///
/// Spark is not on this API, so it gets neither.
enum AaveAPI {

    static let endpoint = URL(string: "https://api.v3.aave.com/graphql")!
    /// Relative gap between the two health factors worth logging. They are
    /// read a few seconds apart and interest accrues every block.
    static let tolerance = Decimal(string: "0.01")!

    static func chainID(_ chain: WalletChain) -> Int? {
        switch chain {
        case .ethereum: 1
        case .base: 8453
        case .arbitrum: 42161
        case .optimism: 10
        case .polygon: 137
        case .gnosis: 100
        case .scroll: 534352
        case .celo: 42220
        case .zksync: 324
        default: nil
        }
    }

    #if canImport(os)
    private static let log = Logger(subsystem: "com.paulbarba.cryptoledger", category: "AaveAPI")
    #endif

    static func note(_ message: String) {
        #if canImport(os)
        log.notice("\(message, privacy: .public)")
        #else
        print("[AaveAPI] \(message)")
        #endif
    }

    // MARK: - Fallback

    static func position(market: Lending.Market, user: String) async -> Lending.Position? {
        guard market.protocolName == "Aave", let id = chainID(market.chain) else { return nil }
        let query = """
        query($m: EvmAddress!, $u: EvmAddress!, $c: ChainId!) {
          state: userMarketState(request: { market: $m, user: $u, chainId: $c }) {
            healthFactor totalCollateralBase totalDebtBase currentLiquidationThreshold { value }
          }
          supplies: userSupplies(request: { markets: [{ address: $m, chainId: $c }], user: $u }) {
            currency { symbol address } balance { amount { value } usdPerToken } isCollateral
          }
          borrows: userBorrows(request: { markets: [{ address: $m, chainId: $c }], user: $u }) {
            currency { symbol address } debt { amount { value } usdPerToken }
          }
        }
        """
        guard let data = await post(query: query, variables: ["m": market.pool, "u": user, "c": id]),
              let state = data["state"] as? [String: Any],
              let supplies = data["supplies"] as? [[String: Any]],
              let borrows = data["borrows"] as? [[String: Any]] else { return nil }

        // The API gives one blended threshold, not one per asset. It is used
        // for every leg; the health card then calibrates to the reported
        // health factor, which is what matters for liquidation.
        let blended = decimal((state["currentLiquidationThreshold"] as? [String: Any])?["value"])
        func leg(_ item: [String: Any], amountKey: String, collateral: Bool) -> Lending.Leg? {
            guard let currency = item["currency"] as? [String: Any],
                  let symbol = currency["symbol"] as? String,
                  let address = (currency["address"] as? String)?.lowercased(),
                  let box = item[amountKey] as? [String: Any],
                  let amount = decimal((box["amount"] as? [String: Any])?["value"]), amount > 0 else { return nil }
            let price = decimal(box["usdPerToken"]).flatMap { $0 > 0 ? $0 : nil }
            return Lending.Leg(
                symbol: Lending.displaySymbol(for: address, chain: market.chain, tokenSymbol: symbol),
                amount: amount, underlying: address, unitPriceUSD: price,
                liquidationThreshold: collateral ? blended : nil,
                usedAsCollateral: collateral ? ((item["isCollateral"] as? Bool) ?? true) : true)
        }
        let collateral = supplies.compactMap { leg($0, amountKey: "balance", collateral: true) }
        let debt = borrows.compactMap { leg($0, amountKey: "debt", collateral: false) }
        // An empty answer from the API is not proof the loan is gone.
        guard !collateral.isEmpty || !debt.isEmpty else { return nil }

        let health = debt.isEmpty ? nil : decimal(state["healthFactor"])
        // The import hides aTokens and debt tokens so the loan is not counted
        // twice. The chain read normally supplies them; on this path the API
        // does, from the reserve behind each leg.
        let receipts = await receiptTokens(market: market, id: id, underlyings: (collateral + debt).map(\.underlying))
        Lending.rememberReceiptTokens(receipts, chain: market.chain.rawValue)
        note("chain read failed for \(market.protocolName) \(market.chain.rawValue); using Aave API")
        return Lending.Position(
            protocolName: market.protocolName,
            chain: market.chain.rawValue,
            chainLabel: market.chain.label,
            wallet: user,
            collateral: collateral.sorted { $0.amount > $1.amount },
            debt: debt.sorted { $0.amount > $1.amount },
            collateralUSD: decimal(state["totalCollateralBase"]) ?? 0,
            debtUSD: decimal(state["totalDebtBase"]) ?? 0,
            healthFactor: health,
            representedTokens: receipts,
            // Not a chain read. A refresh may update amounts from it but must
            // never drop a leg because the API left it out.
            fullyRead: false,
            source: .aaveAPI)
    }

    /// aToken and debt token addresses for the reserves behind these legs.
    /// Empty when the API does not answer; the position is still returned, and
    /// the cached list from earlier reads (if any) still hides its receipts.
    private static func receiptTokens(market: Lending.Market, id: Int, underlyings: [String]) async -> [String] {
        guard let query = AaveReserveTokens.query(underlyings: underlyings),
              let data = await post(query: query, variables: ["m": market.pool, "c": id]) else { return [] }
        return AaveReserveTokens.parse(data)
    }

    // MARK: - Cross-check

    static func healthFactor(market: Lending.Market, user: String) async -> Decimal? {
        guard let id = chainID(market.chain) else { return nil }
        let query = """
        query($m: EvmAddress!, $u: EvmAddress!, $c: ChainId!) {
          state: userMarketState(request: { market: $m, user: $u, chainId: $c }) { healthFactor }
        }
        """
        guard let data = await post(query: query, variables: ["m": market.pool, "u": user, "c": id]),
              let state = data["state"] as? [String: Any] else { return nil }
        return decimal(state["healthFactor"])
    }

    /// True when the two agree within `tolerance`, or either is missing.
    static func agrees(chain: Decimal?, api: Decimal?) -> Bool {
        guard let chain, let api, chain > 0 else { return true }
        let gap = chain > api ? chain - api : api - chain
        return gap / chain <= tolerance
    }

    static func crossCheck(position: Lending.Position, market: Lending.Market) async {
        guard let onchain = position.healthFactor else { return }
        let api = await healthFactor(market: market, user: position.wallet)
        if !agrees(chain: onchain, api: api), let api {
            note("health factor mismatch on \(market.protocolName) \(market.chain.rawValue): chain \(onchain), API \(api)")
        }
    }

    // MARK: - Transport

    private static func post(query: String, variables: [String: Any]) async -> [String: Any]? {
        var req = URLRequest(url: endpoint, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("argus", forHTTPHeaderField: "user-agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        guard let (body, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              obj["errors"] == nil else { return nil }
        return obj["data"] as? [String: Any]
    }

    static func decimal(_ any: Any?) -> Decimal? {
        switch any {
        case let s as String: return Decimal(string: s, locale: Locale(identifier: "en_US_POSIX"))
        case let n as NSNumber: return n.decimalValue
        default: return nil
        }
    }
}
