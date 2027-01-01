import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Aave V4 public GraphQL API (no key).
///
/// Primary job: list spokes, because spokes are not enumerable from a single
/// on-chain registry the app can call without an index. Fallback job: when a
/// spoke's chain read fails, supplies, borrows and health stand in so the
/// loan still shows. The fallback is marked `.aaveAPI` and never counts as
/// answered, so it cannot clear a loan from the ledger.
///
/// Official endpoints: `https://api.v4.aave.com/graphql` and the alias
/// `https://api.aave.com/graphql`. `api.v3.aave.com` is V3 only.
enum AaveV4API {

    static let endpoint = URL(string: "https://api.v4.aave.com/graphql")!
    static let aliasEndpoint = URL(string: "https://api.aave.com/graphql")!

    struct Spoke: Hashable, Sendable {
        var name: String
        var address: String
        var chainId: Int
    }

    static func chainID(_ chain: WalletChain) -> Int? {
        switch chain {
        case .ethereum: 1
        case .base: 8453
        default: nil
        }
    }

    static func chain(for id: Int) -> WalletChain? {
        switch id {
        case 1: .ethereum
        case 8453: .base
        default: nil
        }
    }

    /// Cached fallback used only when the API does not answer. Live reads
    /// always prefer the API list so a new spoke is not missed.
    static let fallbackSpokes: [Spoke] = [
        Spoke(name: "Main", address: "0x94e7a5dcbe816e498b89ab752661904e2f56c485", chainId: 1),
        Spoke(name: "Bluechip", address: "0x973a023a77420ba610f06b3858ad991df6d85a08", chainId: 1),
        Spoke(name: "Lido", address: "0xe1900480ac69f0b296841cd01cc37546d92f35cd", chainId: 1),
        Spoke(name: "Etherfi", address: "0xbf10bdfe177de0336afd7fccf80a904e15386219", chainId: 1),
        Spoke(name: "Kelp", address: "0x3131fe68c4722e726fe6b2819ed68e514395b9a4", chainId: 1),
        Spoke(name: "Lombard", address: "0x7ec68b5695e803e98a21a9a05d744f28b0a7753d", chainId: 1),
        Spoke(name: "Forex", address: "0xd8b93635b8c6d0ff98cbe90b5988e3f2d1cd9da1", chainId: 1),
        Spoke(name: "Gold", address: "0x65407b940966954b23dfa3caa5c0702bb42984dc", chainId: 1),
        Spoke(name: "Ethena Ecosystem", address: "0xba1b3d55d249692b669a164024a838309b7508af", chainId: 1),
        Spoke(name: "USDG Pendle", address: "0x956d8e0a89cfa3744428c4641b5a53b56167a7f9", chainId: 1),
        Spoke(name: "Ethena Correlated", address: "0x58131e79531cab1d52301228d1f7b842f26b9649", chainId: 1),
        Spoke(name: "Maple SyrupUSDG", address: "0x774b9655413c34809c1f1b16b654465a89ebe989", chainId: 1),
        Spoke(name: "PAXG Gold", address: "0xad75ce6354f87f3135ce10621d385d8d1e2562c2", chainId: 1),
        Spoke(name: "Gold Correlated", address: "0x115af1c2db26cd8eca3f29055e4e424af4edf616", chainId: 1),
        Spoke(name: "OUSD Yield", address: "0xbb97b61ad6747d337e5805f2d159d275bb1f0828", chainId: 1),
        Spoke(name: "RLUSD Yield", address: "0x9ebf0c19bf7dfe859820cc09e846114b53814e52", chainId: 1),
        Spoke(name: "Bluechip", address: "0xa37e7cdc557f3c7f745fb3f337b6439979662c46", chainId: 1),
        Spoke(name: "Coinbase Stocks", address: "0x17905db0e4a3514467539956c084180616ae7b8d", chainId: 8453),
    ]

    private static let cachePrefix = "argus.aaveV4.spokes."

    static func spokes(chainId: Int) async -> [Spoke] {
        if let live = await fetchSpokes(chainId: chainId), !live.isEmpty {
            cache(live, chainId: chainId)
            return uniqued(live)
        }
        if let cached = loadCache(chainId: chainId), !cached.isEmpty {
            AaveAPI.note("V4 spoke list: using cached spokes for chain \(chainId)")
            return uniqued(cached)
        }
        AaveAPI.note("V4 spoke list: using the bundled fallback for chain \(chainId)")
        return uniqued(fallbackSpokes.filter { $0.chainId == chainId })
    }

    /// Two spokes can share a name on one chain. Keep the address in the
    /// label when that happens so the ledger keys stay distinct.
    static func uniqued(_ spokes: [Spoke]) -> [Spoke] {
        var counts: [String: Int] = [:]
        for s in spokes { counts[s.name, default: 0] += 1 }
        return spokes.map { s in
            guard (counts[s.name] ?? 0) > 1 else { return s }
            let short = String(s.address.suffix(4))
            return Spoke(name: "\(s.name) \(short)", address: s.address, chainId: s.chainId)
        }
    }

    // MARK: - Fallback position

    static func position(spoke: Spoke, chain: WalletChain, user: String) async -> Lending.Position? {
        let positionsQuery = """
        query($r: UserPositionsRequest!) {
          userPositions(request: $r) {
            spoke { name address }
            healthFactor { current }
            averageCollateralFactor { value }
            totalCollateral { current { value } }
            totalDebt { current { value } }
            netSupplyApy { current { value } }
            netBorrowApy { current { value } }
            riskPremium { current { value } }
          }
        }
        """
        let vars: [String: Any] = [
            "r": [
                "user": user,
                "filter": ["chainIds": [spoke.chainId]],
                "orderBy": ["netCollateral": "DESC"],
            ] as [String: Any],
        ]
        guard let data = await post(query: positionsQuery, variables: vars),
              let rows = data["userPositions"] as? [[String: Any]] else { return nil }
        let match = rows.first { row in
            let addr = ((row["spoke"] as? [String: Any])?["address"] as? String)?.lowercased()
            return addr == spoke.address.lowercased()
        }
        guard let match else { return nil }

        let supplies = await userSupplies(user: user, chainId: spoke.chainId, spoke: spoke.address)
        let borrows = await userBorrows(user: user, chainId: spoke.chainId, spoke: spoke.address)
        guard let supplies, let borrows else { return nil }

        let blended = decimal((match["averageCollateralFactor"] as? [String: Any])?["value"])
        var collateral: [Lending.Leg] = []
        for item in supplies {
            guard let leg = supplyLeg(item, chain: chain, fallbackCF: blended) else { continue }
            collateral.append(leg)
        }
        var debt: [Lending.Leg] = []
        for item in borrows {
            guard let leg = borrowLeg(item, chain: chain) else { continue }
            debt.append(leg)
        }
        guard !collateral.isEmpty || !debt.isEmpty else { return nil }

        // Per-leg rates are not on this fallback query. The position totals
        // still carry Aave's net supply and borrow APY so the card can show
        // a rate strip, marked as coming from the public API.
        let supplyAPY = decimal((match["netSupplyApy"] as? [String: Any]).flatMap { ($0["current"] as? [String: Any])?["value"] })
        let borrowAPY = decimal((match["netBorrowApy"] as? [String: Any]).flatMap { ($0["current"] as? [String: Any])?["value"] })
        let premium = decimal((match["riskPremium"] as? [String: Any]).flatMap { ($0["current"] as? [String: Any])?["value"] }) ?? 0
        if let supplyAPY {
            collateral = collateral.map { leg in
                var copy = leg
                copy.supplyAPY = supplyAPY
                return copy
            }
        }
        if let borrowAPY {
            let base = premium > 0 ? borrowAPY / (1 + premium) : borrowAPY
            debt = debt.map { leg in
                var copy = leg
                copy.borrowAPY = borrowAPY
                copy.baseBorrowAPY = base
                return copy
            }
        }

        let health = debt.isEmpty ? nil : decimal((match["healthFactor"] as? [String: Any])?["current"])
        AaveAPI.note("V4 chain read failed for \(spoke.name) on \(chain.rawValue); using Aave API")
        return Lending.Position(
            protocolName: "Aave V4",
            chain: chain.rawValue,
            chainLabel: chain.label,
            wallet: user,
            collateral: collateral.sorted { $0.amount > $1.amount },
            debt: debt.sorted { $0.amount > $1.amount },
            collateralUSD: decimal((match["totalCollateral"] as? [String: Any]).flatMap { ($0["current"] as? [String: Any])?["value"] }) ?? 0,
            debtUSD: decimal((match["totalDebt"] as? [String: Any]).flatMap { ($0["current"] as? [String: Any])?["value"] }) ?? 0,
            healthFactor: health,
            representedTokens: [],
            fullyRead: false,
            source: .aaveAPI,
            spokeName: spoke.name,
            spokeAddress: spoke.address.lowercased())
    }

    static func healthFactor(spoke: Spoke, user: String) async -> Decimal? {
        let query = """
        query($r: UserPositionsRequest!) {
          userPositions(request: $r) {
            spoke { address }
            healthFactor { current }
          }
        }
        """
        let vars: [String: Any] = [
            "r": [
                "user": user,
                "filter": ["chainIds": [spoke.chainId]],
                "orderBy": ["netCollateral": "DESC"],
            ] as [String: Any],
        ]
        guard let data = await post(query: query, variables: vars),
              let rows = data["userPositions"] as? [[String: Any]] else { return nil }
        let match = rows.first { row in
            ((row["spoke"] as? [String: Any])?["address"] as? String)?.lowercased() == spoke.address.lowercased()
        }
        return decimal((match?["healthFactor"] as? [String: Any])?["current"])
    }

    static func crossCheck(position: Lending.Position) async {
        guard let onchain = position.healthFactor,
              let spokeAddr = position.spokeAddress,
              let chain = WalletChain(rawValue: position.chain),
              let chainId = chainID(chain) else { return }
        let spoke = Spoke(name: position.spokeName ?? "", address: spokeAddr, chainId: chainId)
        let api = await healthFactor(spoke: spoke, user: position.wallet)
        if !AaveAPI.agrees(chain: onchain, api: api), let api {
            AaveAPI.note("V4 health factor mismatch on \(spokeAddr): chain \(onchain), API \(api)")
        }
    }

    // MARK: - GraphQL helpers

    private static func fetchSpokes(chainId: Int) async -> [Spoke]? {
        let query = """
        { spokes(request: { query: { chainIds: [\(chainId)] } }) { name address chain { chainId } } }
        """
        guard let data = await post(query: query, variables: nil),
              let rows = data["spokes"] as? [[String: Any]] else { return nil }
        return rows.compactMap { row in
            guard let name = row["name"] as? String,
                  let address = (row["address"] as? String)?.lowercased(),
                  address.hasPrefix("0x"), address.count == 42 else { return nil }
            let id = (row["chain"] as? [String: Any]).flatMap { intValue($0["chainId"]) } ?? chainId
            return Spoke(name: name, address: address, chainId: id)
        }
    }

    private static func userSupplies(user: String, chainId: Int, spoke: String) async -> [[String: Any]]? {
        let query = """
        query($request: UserSuppliesRequest!) {
          userSupplies(request: $request) {
            isCollateral
            reserve {
              settings { collateralFactor { value } }
              spoke { address }
              asset { underlying { address info { symbol decimals } } }
            }
            balance { amount { value } exchange { value } }
          }
        }
        """
        let vars: [String: Any] = [
            "request": [
                "query": ["userChains": ["user": user, "chainIds": [chainId]]],
                "orderBy": ["amount": "DESC"],
                "includeZeroBalances": false,
            ] as [String: Any],
        ]
        guard let data = await post(query: query, variables: vars),
              let rows = data["userSupplies"] as? [[String: Any]] else { return nil }
        return rows.filter {
            ((($0["reserve"] as? [String: Any])?["spoke"] as? [String: Any])?["address"] as? String)?
                .lowercased() == spoke.lowercased()
        }
    }

    private static func userBorrows(user: String, chainId: Int, spoke: String) async -> [[String: Any]]? {
        let query = """
        query($request: UserBorrowsRequest!) {
          userBorrows(request: $request) {
            reserve {
              spoke { address }
              asset { underlying { address info { symbol decimals } } }
            }
            debt { amount { value } exchange { value } }
          }
        }
        """
        let vars: [String: Any] = [
            "request": [
                "query": ["userChains": ["user": user, "chainIds": [chainId]]],
                "orderBy": ["amount": "DESC"],
                "includeZeroBalances": false,
            ] as [String: Any],
        ]
        guard let data = await post(query: query, variables: vars),
              let rows = data["userBorrows"] as? [[String: Any]] else { return nil }
        return rows.filter {
            ((($0["reserve"] as? [String: Any])?["spoke"] as? [String: Any])?["address"] as? String)?
                .lowercased() == spoke.lowercased()
        }
    }

    private static func supplyLeg(_ item: [String: Any], chain: WalletChain, fallbackCF: Decimal?) -> Lending.Leg? {
        guard let reserve = item["reserve"] as? [String: Any],
              let asset = reserve["asset"] as? [String: Any],
              let underlying = asset["underlying"] as? [String: Any],
              let address = (underlying["address"] as? String)?.lowercased(),
              let info = underlying["info"] as? [String: Any],
              let symbol = info["symbol"] as? String,
              let box = item["balance"] as? [String: Any],
              let amount = decimal((box["amount"] as? [String: Any])?["value"]), amount > 0 else { return nil }
        let price = decimal((box["exchange"] as? [String: Any])?["value"]).flatMap { usd -> Decimal? in
            amount > 0 && usd > 0 ? usd / amount : nil
        }
        let cf = decimal(((reserve["settings"] as? [String: Any])?["collateralFactor"] as? [String: Any])?["value"]) ?? fallbackCF
        let on = (item["isCollateral"] as? Bool) ?? true
        return Lending.Leg(
            symbol: Lending.displaySymbol(for: address, chain: chain, tokenSymbol: symbol),
            amount: amount, underlying: address, unitPriceUSD: price,
            liquidationThreshold: (cf ?? 0) > 0 ? cf : nil,
            usedAsCollateral: on)
    }

    private static func borrowLeg(_ item: [String: Any], chain: WalletChain) -> Lending.Leg? {
        guard let reserve = item["reserve"] as? [String: Any],
              let asset = reserve["asset"] as? [String: Any],
              let underlying = asset["underlying"] as? [String: Any],
              let address = (underlying["address"] as? String)?.lowercased(),
              let info = underlying["info"] as? [String: Any],
              let symbol = info["symbol"] as? String,
              let box = item["debt"] as? [String: Any],
              let amount = decimal((box["amount"] as? [String: Any])?["value"]), amount > 0 else { return nil }
        let price = decimal((box["exchange"] as? [String: Any])?["value"]).flatMap { usd -> Decimal? in
            amount > 0 && usd > 0 ? usd / amount : nil
        }
        return Lending.Leg(
            symbol: Lending.displaySymbol(for: address, chain: chain, tokenSymbol: symbol),
            amount: amount, underlying: address, unitPriceUSD: price)
    }

    private static func post(query: String, variables: [String: Any]?) async -> [String: Any]? {
        if let data = await post(url: endpoint, query: query, variables: variables) { return data }
        return await post(url: aliasEndpoint, query: query, variables: variables)
    }

    private static func post(url: URL, query: String, variables: [String: Any]?) async -> [String: Any]? {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("argus", forHTTPHeaderField: "user-agent")
        var body: [String: Any] = ["query": query]
        if let variables { body["variables"] = variables }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["errors"] == nil else { return nil }
        return obj["data"] as? [String: Any]
    }

    static func decimal(_ any: Any?) -> Decimal? { AaveAPI.decimal(any) }

    private static func intValue(_ any: Any?) -> Int? {
        switch any {
        case let n as Int: return n
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s)
        default: return nil
        }
    }

    private static func cache(_ spokes: [Spoke], chainId: Int) {
        let rows = spokes.map { ["name": $0.name, "address": $0.address, "chainId": $0.chainId] as [String: Any] }
        UserDefaults.standard.set(rows, forKey: cachePrefix + String(chainId))
    }

    private static func loadCache(chainId: Int) -> [Spoke]? {
        guard let rows = UserDefaults.standard.array(forKey: cachePrefix + String(chainId)) as? [[String: Any]] else {
            return nil
        }
        return rows.compactMap { row in
            guard let name = row["name"] as? String,
                  let address = row["address"] as? String,
                  let id = intValue(row["chainId"]) else { return nil }
            return Spoke(name: name, address: address.lowercased(), chainId: id)
        }
    }
}
