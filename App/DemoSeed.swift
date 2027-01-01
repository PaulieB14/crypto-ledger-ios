import Foundation
#if DEBUG
import LedgerCore

/// Illustrative holdings for App Store screenshots.
///
/// Compiled only into Debug builds, and inert unless the process was launched
/// with `-ArgusDemoScreenshots`. Release archives (TestFlight, the App Store)
/// do not contain this code. It never reads a wallet and never writes the
/// on-device ledger: `LedgerStore.save` and `SnapshotStore.save` refuse it.
///
/// The amounts are round demo figures. They are not a real address and not
/// the sample portfolio that was removed for App Review. Every screen uses
/// a rising book so 24h and 7d gains stay positive.
enum DemoSeed {
    static let launchArgument = "-ArgusDemoScreenshots"
    static let screenArgument = "-ArgusScreenshot"

    static var isEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains(launchArgument)
    }

    /// `portfolio`, `loan`, `whatif`, `staking`, `gains`, `privacy`, plus the
    /// older `dust`, `shown`, `btc`, `cycle`, and `import` keys.
    static var screen: String {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: screenArgument), index + 1 < args.count else {
            return "portfolio"
        }
        return args[index + 1]
    }

    /// Dark appearance, privacy, and the small-balance cutoff, before any view reads them.
    static func prepareLaunchState() {
        guard isEnabled else { return }
        let defaults = UserDefaults.standard
        defaults.set("dark", forKey: "appearance")
        defaults.set(screen == "privacy", forKey: PrivacyMode.hiddenKey)
        defaults.set(false, forKey: PrivacyMode.shakeKey)
        switch screen {
        case "dust":
            defaults.set(SmallBalancePreset.ten.rawValue, forKey: SmallBalancePolicy.presetKey)
            defaults.set(false, forKey: SmallBalancePolicy.showingAllKey)
        case "shown":
            defaults.set(SmallBalancePreset.ten.rawValue, forKey: SmallBalancePolicy.presetKey)
            defaults.set(true, forKey: SmallBalancePolicy.showingAllKey)
        default:
            defaults.set(SmallBalancePreset.off.rawValue, forKey: SmallBalancePolicy.presetKey)
            defaults.set(false, forKey: SmallBalancePolicy.showingAllKey)
        }
        seedDelegates()
    }

    /// Spot × quantity for the demo rows. The chart's last point is the
    /// engine's net worth, which should land on this number.
    static var illustrativeNetWorth: Double {
        var total = Decimal(0)
        for entry in entries() {
            let price = entry.assetID == "USD" ? 1 : (spots[entry.assetID] ?? entry.unitPriceUSD ?? 0)
            if entry.kind == .liability {
                let owed = entry.qtyDelta < 0 ? -entry.qtyDelta : entry.qtyDelta
                total -= owed * price
            } else {
                total += entry.qtyDelta * price
            }
        }
        return (total as NSDecimalNumber).doubleValue
    }

    static var spots: [String: Decimal] {
        [
            "BTC": dec("64000"),
            "ETH": dec("3200"),
            "SOL": dec("150"),
            "DOGE": dec("0.08"),
            "ADA": dec("0.35"),
            "DOT": dec("6"),
            "LPT": dec("8.40"),
            "GRT": dec("0.18"),
            "USDC": dec("1"),
            "USDT": dec("1"),
            "wstETH": dec("3800"),
            "cbBTC": dec("64000"),
        ]
    }

    /// Purchased below the spot above, so gains stay positive.
    static func entries() -> [LedgerEntry] {
        let when = monthsAgo(4)
        var rows = [
            holding("btc", "BTC", "0.5", "42000", when, account: "Manual"),
            holding("eth", "ETH", "2", "1800", when, account: "Wallet demo.eth"),
            cash("4200", when),
            holding("sol", "SOL", "8", "90", when, account: "Manual"),
            holding("doge", "DOGE", "40", "0.05", when, account: "Manual"),
            holding("ada", "ADA", "3", "0.20", when, account: "Manual"),
            holding("dot", "DOT", "0.4", "4", when, account: "Manual"),
        ]
        if showsLoan {
            rows.append(holding("aave-eth", "ETH", "2", "2400", when, account: loanAccount))
            rows.append(liability("aave-usdc", "USDC", "1800", "1", when, account: loanAccount, health: "2.93"))
            rows.append(holding("aave-v4-wsteth", "wstETH", "10", "1800", when, account: v4LoanAccount))
            rows.append(holding("aave-v4-cbbtc", "cbBTC", "0.4", "42000", when, account: v4LoanAccount))
            rows.append(liability("aave-v4-usdt", "USDT", "12000", "1", when, account: v4LoanAccount, health: "1.92"))
        }
        if showsStaking {
            rows.append(holding("stakewise", "ETH", "1.25", "2100", when, account: "StakeWise Genesis Vault"))
            rows.append(holding("lpt", "LPT", "420", "5.10", when, account: lptAccount))
            rows.append(holding("grt", "GRT", "18000", "0.11", when, account: grtAccount))
        }
        if showsLoan || screen == "staking" {
            rows.append(holding("wallet-wsteth", "wstETH", "1.5", "2400", when, account: "Wallet demo.eth"))
        }
        if screen == "gains" || screen == "portfolio" || screen == "privacy" || screen == "staking" {
            rows.append(sale("btc-sale", "BTC", "0.05", "58000", daysAgo(12), account: "Manual"))
            rows.append(cashProceeds("btc-sale-cash", "2900", daysAgo(12)))
        }
        return rows
    }

    static var showsLoan: Bool {
        ["portfolio", "loan", "whatif", "gains", "privacy", "staking"].contains(screen)
    }

    static var showsStaking: Bool {
        ["portfolio", "staking", "gains", "privacy"].contains(screen)
    }

    static let demoWallet = "0x71c4a8e2b9d04f16c3a75e18d2b64f90c1a39e2a"
    static let loanAccount = "Aave Ethereum · 0x71c4a8e2b9d04f16c3a75e18d2b64f90c1a39e2a"
    static let v4LoanAccount = "Aave V4 Ethereum, Main, 0x94e7a5dcbe816e498b89ab752661904e2f56c485 · 0x71c4a8e2b9d04f16c3a75e18d2b64f90c1a39e2a"
    static let lptAccount = "Livepeer Orchestrator 0xa0…b82f"
    static let grtAccount = "The Graph Indexer 0x9f…21aa"

    /// Demo wstETH rewards for the loan card and holding detail.
    static func wstethRewards() -> [WstETHRewardSnapshot] {
        guard showsLoan || screen == "staking" else { return [] }
        let amount = dec("10")
        let earned = dec("0.084")
        return [
            WstETHRewardSnapshot(
                amount: amount,
                earnedETH: earned,
                earnedUSD: earned * (spots["ETH"] ?? 3200),
                aprPercent: dec("2.4"),
                currentRate: dec("1.2536"),
                startRate: dec("1.2452"),
                sinceTracking: false,
                account: v4LoanAccount)
        ]
    }

    /// Healthy Aave V3 book for the loan and what-if screenshots.
    static func loanReports() -> [LoanHealthReport] {
        guard showsLoan else { return [] }
        let collateral = [
            HealthLeg(symbol: "ETH", amount: 2, priceUSD: spots["ETH"], liquidationThreshold: dec("0.825"),
                      supplyAPY: dec("0.018")),
        ]
        let debt = [
            HealthLeg(symbol: "USDC", amount: 1800, priceUSD: 1, borrowAPY: dec("0.041"), baseBorrowAPY: dec("0.041")),
        ]
        let reported = LoanMath.healthFactor(collateral: collateral, debt: debt) ?? dec("2.93")
        let v4Collateral = [
            HealthLeg(symbol: "wstETH", amount: 10, priceUSD: spots["wstETH"], liquidationThreshold: dec("0.82"),
                      supplyAPY: dec("0.001")),
            HealthLeg(symbol: "cbBTC", amount: dec("0.4"), priceUSD: spots["cbBTC"], liquidationThreshold: dec("0.85"),
                      supplyAPY: dec("0.002")),
        ]
        let v4Debt = [
            HealthLeg(symbol: "USDT", amount: 12000, priceUSD: 1,
                      borrowAPY: dec("0.0426"), baseBorrowAPY: dec("0.0417")),
        ]
        let v4Reported = LoanMath.healthFactor(collateral: v4Collateral, debt: v4Debt) ?? dec("1.92")
        // Loan and what-if frames lead with the V4 card the redesign is for.
        let v4 = LoanHealthReport(
            id: v4LoanAccount,
            name: "Aave V4, Main",
            status: .read(reported: v4Reported, collateral: v4Collateral, debt: v4Debt,
                          legsComplete: true, fromAPI: false),
            updatedAt: Date(),
            protocolName: "Aave V4",
            collateralUSD: 10 * (spots["wstETH"] ?? 3800) + dec("0.4") * (spots["cbBTC"] ?? 64000),
            debtUSD: 12000,
            fullyRead: true
        )
        let v3 = LoanHealthReport(
            id: loanAccount,
            name: "Aave Ethereum",
            status: .read(reported: reported, collateral: collateral, debt: debt,
                          legsComplete: true, fromAPI: false),
            updatedAt: Date(),
            protocolName: "Aave",
            collateralUSD: 6400,
            debtUSD: 1800,
            fullyRead: true
        )
        if screen == "loan" || screen == "whatif" { return [v4] }
        return [v4, v3]
    }

    /// Deterministic market-like history: a rise, a dip, and a recovery,
    /// ending on today's net worth. Cash stays flat so the allocation bar
    /// can show both segments.
    static func history(endingAt total: Double) -> [NetWorthSnapshot] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let today = calendar.startOfDay(for: Date())
        let days = 28
        let cash = 4200.0
        var seed: UInt64 = 0xA17C_5EED
        func noise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1
            let unit = Double(seed % 10_000) / 10_000
            return (unit - 0.5) * 0.018
        }
        var values: [Double] = []
        var level = total * 0.90
        for index in 0..<days {
            let t = Double(index) / Double(days - 1)
            let drift = total * (0.90 + 0.10 * t)
            let dip = index >= 16 && index <= 20 ? total * 0.045 : 0
            level = drift - dip + noise() * total
            values.append(level)
        }
        let scale = total / max(values.last ?? total, 1)
        return (0..<days).map { index in
            let date = calendar.date(byAdding: .day, value: -(days - 1 - index), to: today) ?? today
            let value = values[index] * scale
            return NetWorthSnapshot(date: date, netWorthUSD: value, cashUSD: cash, cryptoUSD: max(0, value - cash))
        }
    }

    private static func seedDelegates() {
        StakedDelegates.record([
            StakedDelegate(account: lptAccount, protocolName: "Livepeer", symbol: "LPT",
                           kind: .livepeer, address: "0xa0b82f000000000000000000000000000000b82f",
                           wallets: [demoWallet]),
            StakedDelegate(account: grtAccount, protocolName: "The Graph", symbol: "GRT",
                           kind: .graph, address: "0x9f21aa00000000000000000000000000000021aa",
                           wallets: [demoWallet]),
        ])
        UserDefaults.standard.set([
            "0xa0b82f000000000000000000000000000000b82f": ["name": "northstake.eth", "at": Date().timeIntervalSince1970],
            "0x9f21aa00000000000000000000000000000021aa": ["name": "ledgerworks.eth", "at": Date().timeIntervalSince1970],
        ], forKey: "argus.delegateNames.v1")
    }

    private static func holding(_ id: String, _ asset: String, _ qty: String, _ cost: String, _ date: Date, account: String) -> LedgerEntry {
        LedgerEntry(
            id: "demo-\(id)",
            sourceID: "demo",
            externalRef: "demo-\(id)",
            timestamp: date,
            accountID: account,
            assetID: asset,
            qtyDelta: dec(qty),
            kind: .airdrop,
            unitPriceUSD: dec(cost)
        )
    }

    private static func liability(_ id: String, _ asset: String, _ qty: String, _ cost: String, _ date: Date, account: String, health: String) -> LedgerEntry {
        LedgerEntry(
            id: "demo-\(id)",
            sourceID: "demo",
            externalRef: "demo-\(id)",
            timestamp: date,
            accountID: account,
            assetID: asset,
            qtyDelta: -dec(qty),
            kind: .liability,
            unitPriceUSD: dec(cost),
            healthFactor: dec(health)
        )
    }

    private static func dec(_ value: String) -> Decimal {
        Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")) ?? 0
    }

    private static func monthsAgo(_ months: Int) -> Date {
        Calendar(identifier: .gregorian).date(byAdding: .month, value: -months, to: Date()) ?? Date()
    }

    private static func daysAgo(_ days: Int) -> Date {
        Calendar(identifier: .gregorian).date(byAdding: .day, value: -days, to: Date()) ?? Date()
    }

    private static func cash(_ amount: String, _ date: Date) -> LedgerEntry {
        LedgerEntry(
            id: "demo-cash",
            sourceID: "demo",
            externalRef: "demo-cash",
            timestamp: date,
            accountID: "Manual",
            assetID: "USD",
            qtyDelta: dec(amount),
            kind: .deposit,
            unitPriceUSD: 1
        )
    }

    private static func cashProceeds(_ id: String, _ amount: String, _ date: Date) -> LedgerEntry {
        LedgerEntry(
            id: "demo-\(id)",
            sourceID: "demo",
            externalRef: "demo-\(id)",
            timestamp: date,
            accountID: "Manual",
            assetID: "USD",
            qtyDelta: dec(amount),
            kind: .deposit,
            unitPriceUSD: 1,
            groupID: "demo-btc-sale"
        )
    }

    private static func sale(_ id: String, _ asset: String, _ qty: String, _ price: String, _ date: Date, account: String) -> LedgerEntry {
        LedgerEntry(
            id: "demo-\(id)",
            sourceID: "demo",
            externalRef: "demo-\(id)",
            timestamp: date,
            accountID: account,
            assetID: asset,
            qtyDelta: -dec(qty),
            kind: .sell,
            unitPriceUSD: dec(price),
            groupID: "demo-btc-sale"
        )
    }
}
#endif
