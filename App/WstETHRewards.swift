import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// wstETH staking rewards.
///
/// wstETH does not rebase. One token is worth more ETH as Lido staking
/// rewards accrue, and that growth is `stEthPerToken()`. Rewards in ETH are
/// the wstETH amount times the rise in that rate since acquisition.
///
/// Current rate comes from the wstETH contract on Ethereum. Historical rate
/// comes from an archive `eth_call` on a public no-key RPC when the ledger
/// has an acquisition date. If that read fails, Argus records the rate the
/// first time it sees the holding and labels the figure as tracked from then.
enum WstETHMath {

    static let symbol = "WSTETH"
    static let contract = "0x7f39c581f595b53c5cb19bd0b3f8da6c935e2ca0"
    /// `stEthPerToken()`
    static let rateSelector = "035faf82"
    static let rateScale = 18

    /// ETH earned by `amount` wstETH between two exchange rates.
    /// Nil when an input is missing or not positive. A rate that did not rise
    /// earns zero, never a negative reward.
    static func earnedETH(amount: Decimal, startRate: Decimal, currentRate: Decimal) -> Decimal? {
        guard amount > 0, startRate > 0, currentRate > 0 else { return nil }
        let delta = currentRate - startRate
        return delta > 0 ? amount * delta : 0
    }

    static func earnedUSD(earnedETH: Decimal, ethPriceUSD: Decimal?) -> Decimal? {
        guard let ethPriceUSD, ethPriceUSD > 0 else { return nil }
        return earnedETH * ethPriceUSD
    }

    /// "wstETH earned 0.42 ETH ($680) at 2.9% APR"
    static func line(
        earnedETH: Decimal,
        earnedUSD: Decimal?,
        aprPercent: Decimal?,
        sinceTracking: Bool,
        privacyHidden: Bool = false
    ) -> String {
        if privacyHidden { return "wstETH rewards hidden" }
        let eth = earnedETH.formatted(.number.precision(.fractionLength(2...4)).locale(Locale(identifier: "en_US_POSIX")))
        var text = "wstETH earned \(eth) ETH"
        if let earnedUSD {
            text += " (\(LoanHealthText.dollars(earnedUSD, locale: Locale(identifier: "en_US"))))"
        }
        if let aprPercent {
            let apr = aprPercent.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US_POSIX")))
            text += " at \(apr)% APR"
        }
        if sinceTracking { text += ", since Argus started tracking" }
        return text
    }
}

/// One wstETH rewards reading, ready for the holding detail and the loan card.
struct WstETHRewardSnapshot: Equatable, Sendable {
    var amount: Decimal
    var earnedETH: Decimal
    var earnedUSD: Decimal?
    var aprPercent: Decimal?
    var currentRate: Decimal
    var startRate: Decimal
    /// True when the start rate is the first rate Argus recorded, not the
    /// rate on the ledger acquisition date.
    var sinceTracking: Bool
    var account: String?

    func line(privacyHidden: Bool = false) -> String {
        WstETHMath.line(
            earnedETH: earnedETH, earnedUSD: earnedUSD, aprPercent: aprPercent,
            sinceTracking: sinceTracking, privacyHidden: privacyHidden)
    }
}

enum WstETHRewards {

    static let liveRPC = "https://ethereum-rpc.publicnode.com"
    /// Public archive RPC, no key. PublicNode refuses historical `eth_call`.
    static let archiveRPC = "https://cloudflare-eth.com"
    static let aprURL = URL(string: "https://eth-api.lido.fi/v1/protocol/steth/apr/sma")!

    private static let baselineKey = "argus.wsteth.baselines"

    struct Baseline: Codable, Equatable, Sendable {
        var rate: Decimal
        var recordedAt: Date
        var acquisition: Date?
        var historical: Bool
    }

    struct Lot: Sendable {
        var account: String
        var amount: Decimal
        var acquired: Date
    }

    /// Remaining wstETH lots by account, from holdings and Aave collateral.
    /// Each acquisition keeps its own date. A later sale consumes the oldest
    /// lot first, so a new purchase is not credited with rewards from before
    /// it was held.
    static func amounts(in lots: [(account: String, asset: String, quantity: Decimal, liability: Bool, date: Date)]) -> [Lot] {
        var moves: [String: [(date: Date, qty: Decimal)]] = [:]
        for lot in lots where lot.asset.uppercased() == WstETHMath.symbol && !lot.liability && lot.quantity != 0 {
            moves[lot.account, default: []].append((lot.date, lot.quantity))
        }
        var out: [Lot] = []
        for (account, rows) in moves {
            var open: [(date: Date, qty: Decimal)] = []
            for row in rows.sorted(by: { $0.date < $1.date }) {
                if row.qty > 0 {
                    open.append(row)
                    continue
                }
                var sell = -row.qty
                while sell > 0, !open.isEmpty {
                    if open[0].qty <= sell {
                        sell -= open[0].qty
                        open.removeFirst()
                    } else {
                        open[0].qty -= sell
                        sell = 0
                    }
                }
            }
            for lot in open where lot.qty > 0 {
                out.append(Lot(account: account, amount: lot.qty, acquired: lot.date))
            }
        }
        return out.sorted { ($0.account, $0.acquired) < ($1.account, $1.acquired) }
    }

    /// The lower-bound search returns the first block at or after `target`.
    /// Rewards need the last block at or before the acquisition, so a later
    /// block is stepped back by one.
    static func blockAtOrBefore(target: Int, firstAtOrAfter: Int, timestamp: Int) -> Int {
        if timestamp > target && firstAtOrAfter > 1 { return firstAtOrAfter - 1 }
        return firstAtOrAfter
    }

    static func refresh(lots: [Lot], ethPriceUSD: Decimal?) async -> [WstETHRewardSnapshot] {
        guard !lots.isEmpty else { return [] }
        guard let current = await currentRate() else { return [] }
        let apr = await stakingAPR()
        var baselines = loadBaselines()
        var byAccount: [String: [WstETHRewardSnapshot]] = [:]
        for lot in lots {
            let key = baselineKey(account: lot.account, acquired: lot.acquired)
            let resolved = await resolveBaseline(
                account: key, acquired: lot.acquired, current: current, baselines: &baselines)
            guard let earned = WstETHMath.earnedETH(amount: lot.amount, startRate: resolved.rate, currentRate: current)
            else { continue }
            byAccount[lot.account, default: []].append(WstETHRewardSnapshot(
                amount: lot.amount,
                earnedETH: earned,
                earnedUSD: WstETHMath.earnedUSD(earnedETH: earned, ethPriceUSD: ethPriceUSD),
                aprPercent: apr,
                currentRate: current,
                startRate: resolved.rate,
                sinceTracking: !resolved.historical,
                account: lot.account))
        }
        saveBaselines(baselines)
        return byAccount.keys.sorted().compactMap { account in
            guard let rows = byAccount[account], let combined = total(rows) else { return nil }
            var snap = combined
            snap.account = account
            return snap
        }
    }

    private static func baselineKey(account: String, acquired: Date) -> String {
        "\(account)|\(Int(acquired.timeIntervalSince1970))"
    }

    static func total(_ rows: [WstETHRewardSnapshot]) -> WstETHRewardSnapshot? {
        guard let first = rows.first else { return nil }
        let amount = rows.reduce(Decimal(0)) { $0 + $1.amount }
        let earned = rows.reduce(Decimal(0)) { $0 + $1.earnedETH }
        let usd: Decimal? = rows.allSatisfy({ $0.earnedUSD != nil })
            ? rows.reduce(Decimal(0)) { $0 + ($1.earnedUSD ?? 0) } : nil
        return WstETHRewardSnapshot(
            amount: amount, earnedETH: earned, earnedUSD: usd, aprPercent: first.aprPercent,
            currentRate: first.currentRate, startRate: first.startRate,
            sinceTracking: rows.contains(where: \.sinceTracking), account: nil)
    }

    // MARK: - Baselines

    private static func resolveBaseline(
        account: String, acquired: Date, current: Decimal, baselines: inout [String: Baseline]
    ) async -> Baseline {
        if let existing = baselines[account], existing.historical, existing.acquisition == acquired {
            return existing
        }
        if let historical = await historicalRate(at: acquired) {
            let row = Baseline(rate: historical, recordedAt: Date(), acquisition: acquired, historical: true)
            baselines[account] = row
            return row
        }
        if let existing = baselines[account] { return existing }
        let row = Baseline(rate: current, recordedAt: Date(), acquisition: acquired, historical: false)
        baselines[account] = row
        return row
    }

    private static func loadBaselines() -> [String: Baseline] {
        guard let data = UserDefaults.standard.data(forKey: baselineKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Baseline].self, from: data)) ?? [:]
    }

    private static func saveBaselines(_ rows: [String: Baseline]) {
        guard let data = try? JSONEncoder().encode(rows) else { return }
        UserDefaults.standard.set(data, forKey: baselineKey)
    }

    // MARK: - Chain and Lido

    static func currentRate() async -> Decimal? {
        await rate(endpoint: liveRPC, block: "latest")
    }

    static func historicalRate(at date: Date) async -> Decimal? {
        guard let block = await blockNumber(near: date) else { return nil }
        return await rate(endpoint: archiveRPC, block: hexBlock(block))
    }

    static func stakingAPR() async -> Decimal? {
        var req = URLRequest(url: aprURL, timeoutInterval: 15)
        req.setValue("argus", forHTTPHeaderField: "user-agent")
        guard let (body, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let data = obj["data"] as? [String: Any] else { return nil }
        return decimal(data["smaApr"])
    }

    private static func rate(endpoint: String, block: String) async -> Decimal? {
        guard let words = await ethCall(endpoint: endpoint, to: WstETHMath.contract,
                                         data: "0x" + WstETHMath.rateSelector, block: block),
              let first = words.first else { return nil }
        let raw = uint(first)
        guard raw > 0 else { return nil }
        return raw / pow10(WstETHMath.rateScale)
    }

    /// Latest block at or before `date`, found by timestamp on the archive RPC.
    private static func blockNumber(near date: Date) async -> Int? {
        guard let latestHex = await rpc(archiveRPC, method: "eth_blockNumber", params: []),
              let latest = Int(latestHex.dropFirst(2), radix: 16), latest > 0 else { return nil }
        let target = Int(date.timeIntervalSince1970)
        guard let latestTS = await blockTimestamp(latest) else { return nil }
        if target >= latestTS { return latest }
        var low = max(1, latest - 2_600_000)
        var high = latest
        if let lowTS = await blockTimestamp(low), lowTS > target {
            low = 1
        }
        for _ in 0..<40 {
            if low >= high { break }
            let mid = (low + high) / 2
            guard let ts = await blockTimestamp(mid) else { return nil }
            if ts < target { low = mid + 1 } else { high = mid }
        }
        guard let ts = await blockTimestamp(high) else { return nil }
        return blockAtOrBefore(target: target, firstAtOrAfter: high, timestamp: ts)
    }

    private static func blockTimestamp(_ number: Int) async -> Int? {
        guard let obj = await rpcObject(archiveRPC, method: "eth_getBlockByNumber",
                                         params: [hexBlock(number), false]),
              let ts = obj["timestamp"] as? String else { return nil }
        return Int(ts.dropFirst(2), radix: 16)
    }

    private static func hexBlock(_ number: Int) -> String {
        "0x" + String(number, radix: 16)
    }

    private static func ethCall(endpoint: String, to: String, data: String, block: String) async -> [String]? {
        guard let hex = await rpc(endpoint, method: "eth_call", params: [["to": to, "data": data], block]),
              hex.hasPrefix("0x") else { return nil }
        let raw = String(hex.dropFirst(2))
        guard raw.count >= 64 else { return nil }
        return [String(raw.suffix(64))]
    }

    private static func rpc(_ url: String, method: String, params: [Any]) async -> String? {
        guard let result = await rpcValue(url, method: method, params: params) as? String else { return nil }
        return result
    }

    private static func rpcObject(_ url: String, method: String, params: [Any]) async -> [String: Any]? {
        await rpcValue(url, method: method, params: params) as? [String: Any]
    }

    private static func rpcValue(_ url: String, method: String, params: [Any]) async -> Any? {
        guard let endpoint = URL(string: url) else { return nil }
        var req = URLRequest(url: endpoint, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("argus", forHTTPHeaderField: "user-agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": method, "params": params,
        ])
        guard let (body, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              obj["error"] == nil else { return nil }
        return obj["result"]
    }

    private static func uint(_ word: String) -> Decimal {
        var value = Decimal(0)
        for ch in word {
            guard let n = ch.hexDigitValue else { return 0 }
            value = value * 16 + Decimal(n)
        }
        return value
    }

    private static func pow10(_ n: Int) -> Decimal {
        var r = Decimal(1)
        for _ in 0..<max(0, n) { r *= 10 }
        return r
    }

    private static func decimal(_ any: Any?) -> Decimal? {
        switch any {
        case let n as NSNumber: return n.decimalValue
        case let s as String: return Decimal(string: s, locale: Locale(identifier: "en_US_POSIX"))
        default: return nil
        }
    }
}
