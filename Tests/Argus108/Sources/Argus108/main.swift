import Foundation

var failures = 0

@MainActor
func check(_ condition: Bool, _ message: String) {
    if !condition {
        failures += 1
        FileHandle.standardError.write("FAIL \(message)\n".data(using: .utf8)!)
    }
}

func d(_ s: String) -> Decimal { Decimal(string: s)! }

@MainActor
func near(_ a: Decimal?, _ b: Decimal, tol: Decimal = d("0.0001"), message: String) {
    guard let a else { check(false, "\(message): got nil"); return }
    let diff = a > b ? a - b : b - a
    check(diff <= tol, "\(message): got \(a), want \(b)")
}

// MARK: Refresh gate

let t0 = Date(timeIntervalSince1970: 1_000_000)

check(RefreshGate.decide(trigger: .launch, isRunning: false, lastCompletedAt: nil, backgroundedAt: nil, now: t0)
      == .run(forceWallet: false), "launch always runs")
check(RefreshGate.decide(trigger: .launch, isRunning: true, lastCompletedAt: nil, backgroundedAt: nil, now: t0)
      == .skipOverlap, "launch does not overlap")
check(RefreshGate.decide(trigger: .foreground, isRunning: true, lastCompletedAt: t0, backgroundedAt: t0, now: t0)
      == .skipOverlap, "foreground does not overlap")
check(RefreshGate.decide(trigger: .pullToRefresh, isRunning: true, lastCompletedAt: t0, backgroundedAt: t0, now: t0)
      == .skipOverlap, "pull to refresh does not overlap an in-flight run")

check(RefreshGate.decide(trigger: .foreground, isRunning: false, lastCompletedAt: t0,
                         backgroundedAt: t0.addingTimeInterval(-10), now: t0.addingTimeInterval(5))
      == .skipCooldown, "quick app switch respects the cooldown")
check(RefreshGate.decide(trigger: .foreground, isRunning: false, lastCompletedAt: t0.addingTimeInterval(-30),
                         backgroundedAt: t0.addingTimeInterval(-90), now: t0)
      == .skipCooldown, "a refresh from 30s ago is still fresh")
check(RefreshGate.decide(trigger: .foreground, isRunning: false, lastCompletedAt: t0.addingTimeInterval(-120),
                         backgroundedAt: t0.addingTimeInterval(-90), now: t0)
      == .run(forceWallet: false), "foreground refreshes after the cooldown")
check(RefreshGate.decide(trigger: .pullToRefresh, isRunning: false, lastCompletedAt: t0,
                         backgroundedAt: t0, now: t0.addingTimeInterval(5))
      == .run(forceWallet: true), "pull to refresh bypasses the cooldown and forces a wallet scan")
check(RefreshGate.cooldown == 60, "cooldown is about 60 seconds")
check(!RefreshGate.shouldReloadCatalog(trigger: .launch, loadedOnce: true),
      "launch skips a second market fetch after load")
check(RefreshGate.shouldReloadCatalog(trigger: .launch, loadedOnce: false),
      "launch still fetches when the catalog never loaded")
check(RefreshGate.shouldReloadCatalog(trigger: .foreground, loadedOnce: true),
      "foreground still reloads prices")
check(RefreshGate.shouldReloadCatalog(trigger: .pullToRefresh, loadedOnce: true),
      "pull to refresh still reloads prices")

// MARK: Market PnL

let cal = Calendar(identifier: .gregorian)
var utc = cal
utc.timeZone = TimeZone(secondsFromGMT: 0)!
let today = utc.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))
let yesterday = utc.date(byAdding: .day, value: -1, to: today)!
let weekAgo = utc.date(byAdding: .day, value: -7, to: today)!

let points: [(date: Date, value: Decimal)] = [
    (weekAgo, 10000),
    (yesterday, 11000),
    (today, 15000),
]

// Price move only: 11,000 to 12,000, no deposits.
let moved = MarketPnLMath.compute(currentNetWorth: 12000, startNetWorth: 11000, netDeposits: 0)
near(moved.amountUSD, 1000, message: "today pnl is the market move")
near(moved.fraction, d("0.090909"), tol: d("0.0001"), message: "today pnl percent")

// Added a 3,000 holding: tracked value rose 4,000, market pnl is 1,000.
let added = MarketPnLMath.compute(currentNetWorth: 15000, startNetWorth: 11000, netDeposits: 3000)
near(added.amountUSD, 1000, message: "deposits are not counted as pnl")

let depositFlow = PnLFlow(timestamp: today.addingTimeInterval(3600), assetID: "BTC",
                          qtyDelta: d("0.05"), isLiability: false, unitPriceUSD: 60000)
near(MarketPnLMath.netDeposits(flows: [depositFlow], from: today, to: today.addingTimeInterval(7200), spot: [:]),
     3000, message: "a buy in the window is a deposit")

let oldBuy = PnLFlow(timestamp: yesterday, assetID: "BTC", qtyDelta: 1, isLiability: false, unitPriceUSD: 60000)
near(MarketPnLMath.netDeposits(flows: [oldBuy], from: today, to: today.addingTimeInterval(7200), spot: [:]),
     0, message: "a buy before the window is not a deposit")

let borrow = PnLFlow(timestamp: today.addingTimeInterval(100), assetID: "USDC",
                     qtyDelta: -2000, isLiability: true, unitPriceUSD: 1)
near(MarketPnLMath.netDeposits(flows: [borrow], from: today, to: today.addingTimeInterval(7200), spot: [:]),
     -2000, message: "new debt is a withdrawal of net worth")

if let todayPnL = MarketPnLMath.today(currentNetWorth: 15000, points: points,
                                      flows: [depositFlow], spot: [:],
                                      now: today.addingTimeInterval(7200), calendar: utc) {
    near(todayPnL.startNetWorthUSD, 11000, message: "today starts from yesterday")
    near(todayPnL.amountUSD, 1000, message: "today pnl excludes the new holding")
} else {
    check(false, "today pnl missing")
}

if let weekPnL = MarketPnLMath.week(currentNetWorth: 15000, points: points,
                                    flows: [depositFlow], spot: [:],
                                    now: today.addingTimeInterval(7200), calendar: utc) {
    near(weekPnL.startNetWorthUSD, 10000, message: "7d starts from a week ago")
    near(weekPnL.amountUSD, 2000, message: "7d pnl excludes the new holding")
} else {
    check(false, "7d pnl missing")
}

check(MarketPnLMath.today(currentNetWorth: 100, points: [], flows: [], spot: [:], now: today, calendar: utc) == nil,
      "no history means no today pnl")

// First day: the only snapshot is after a cash deposit. Using that snapshot as
// the start-of-day value would subtract the deposit again and show a full loss.
let firstDayNow = today.addingTimeInterval(7200)
let firstDayPoints: [(date: Date, value: Decimal)] = [
    (today.addingTimeInterval(3600), 15000),
]
let cashDeposit = PnLFlow(timestamp: today.addingTimeInterval(3600), assetID: "USD",
                          qtyDelta: 15000, isLiability: false, unitPriceUSD: 1)
check(MarketPnLMath.today(currentNetWorth: 15000, points: firstDayPoints,
                          flows: [cashDeposit], spot: [:],
                          now: firstDayNow, calendar: utc) == nil,
      "first day with a deposit suppresses today pnl until a pre-midnight baseline exists")
check(MarketPnLMath.startValue(points: firstDayPoints, before: today) == nil,
      "a same-day snapshot is not a midnight baseline")

// V3 close plus V4 open: collateral and debt move together, net worth unchanged.
let migrationAt = today.addingTimeInterval(1800)
let beforeLoan = [
    MarketPnLMath.LendingBalance(account: "Aave Ethereum · 0xabc", assetID: "WSTETH", qty: d("59.5"), isLiability: false),
    MarketPnLMath.LendingBalance(account: "Aave Ethereum · 0xabc", assetID: "USDT", qty: d("-105000"), isLiability: true),
]
let afterLoan = [
    MarketPnLMath.LendingBalance(account: "Aave V4 Ethereum, Main · 0xabc", assetID: "WSTETH", qty: d("59.5"), isLiability: false),
    MarketPnLMath.LendingBalance(account: "Aave V4 Ethereum, Main · 0xabc", assetID: "USDT", qty: d("-105000"), isLiability: true),
]
let migrationFlows = MarketPnLMath.lendingTransferFlows(
    before: beforeLoan, after: afterLoan, at: migrationAt,
    prices: ["WSTETH": 2000, "USDT": 1])
let migrationDeposits = MarketPnLMath.netDeposits(
    flows: migrationFlows, from: today, to: today.addingTimeInterval(7200), spot: [:])
near(migrationDeposits, 0, tol: d("0.01"), message: "a V3 to V4 migration nets to zero deposits")
let migrated = MarketPnLMath.compute(currentNetWorth: 151914, startNetWorth: 151000, netDeposits: migrationDeposits)
near(migrated.amountUSD, 914, message: "migration is not counted as market PnL")

let tiny = MarketPnLMath.compute(currentNetWorth: 14226, startNetWorth: d("4234.58"), netDeposits: 0)
check(tiny.fraction == nil, "a tiny baseline suppresses the percent")
near(tiny.amountUSD, d("9991.42"), tol: d("0.01"), message: "the dollar move is still computed")
let artifact = MarketPnLMath.compute(currentNetWorth: 151914, startNetWorth: 14890, netDeposits: 0)
check(artifact.fraction == nil, "a move of 100 percent or more suppresses the percent")
let ordinary = MarketPnLMath.compute(currentNetWorth: 12000, startNetWorth: 11000, netDeposits: 0)
check(ordinary.fraction != nil, "an ordinary move still shows a percent")

let spiked: [(date: Date, value: Double)] = [
    (weekAgo, 150_000),
    (yesterday, 4_000),
    (today, 151_000),
]
let cleaned = NetWorthHistoryMath.cleaned(spiked)
check(cleaned.count == 2, "a spike that drops more than half and recovers is removed")
check(cleaned.last?.value == 151_000, "the recovered point stays")
let cliff: [(date: Date, value: Double)] = [
    (yesterday, 150_000),
    (today, 10_000),
]
check(NetWorthHistoryMath.cleaned(cliff).count == 1, "a last point that falls more than half is not charted")

// MARK: Privacy

check(PrivacyMode.money("$12,400.00", hidden: true) == PrivacyMode.redacted, "hidden money is redacted")
check(PrivacyMode.money("$12,400.00", hidden: false) == "$12,400.00", "visible money is unchanged")
check(PrivacyMode.quantity("0.50", hidden: true) == PrivacyMode.redacted, "hidden quantity is redacted")
check(PrivacyMode.accessibilityMoney("$12,400.00", hidden: true) == "hidden", "voiceover does not read a hidden figure")
check(!PrivacyMode.redacted.contains("\u{2014}"), "redaction mark has no em dash")

// MARK: Loan what-if

let eth = HealthLeg(symbol: "ETH", amount: 10, priceUSD: 2000, liquidationThreshold: d("0.8"))
let usdcDebt = HealthLeg(symbol: "USDC", amount: 8000, priceUSD: 1)
// HF = 16,000 / 8,000 = 2. Collateral USD = 20,000. Weighted / USD = 0.8.
near(LoanMath.collateralToAdd(target: 2, collateral: [eth], debt: [usdcDebt]), 0, message: "already at 2, add nothing")
// Target 2.5: need weighted 20,000. Gap 4,000. Add 4,000 / 0.8 = 5,000.
near(LoanMath.collateralToAdd(target: d("2.5"), collateral: [eth], debt: [usdcDebt]), 5000, message: "add collateral to 2.5")
near(LoanMath.withdrawableUSD(target: 2, collateral: [eth], debt: [usdcDebt]), 0, message: "at target, withdraw nothing")
// HF 2, target 1.5: spare weighted 16,000 - 12,000 = 4,000. Withdraw 5,000.
near(LoanMath.withdrawableUSD(target: d("1.5"), collateral: [eth], debt: [usdcDebt]), 5000, message: "withdraw down to 1.5")

// Stable debt, ETH collateral: HF scales with ETH price. Buffer is 1 - 1/HF = 50%.
near(LoanMath.liquidationBuffer(collateral: [eth], debt: [usdcDebt]), d("0.5"), tol: d("0.001"), message: "50 percent buffer at HF 2")
let tightDebt = HealthLeg(symbol: "USDC", amount: 16000, priceUSD: 1)
near(LoanMath.liquidationBuffer(collateral: [eth], debt: [tightDebt]), 0, message: "HF 1 has no buffer")
check(LoanMath.collateralToAdd(target: 2, collateral: [HealthLeg(symbol: "ETH", amount: 10, priceUSD: nil, liquidationThreshold: d("0.8"))], debt: [usdcDebt]) == nil,
      "missing price, no add amount")
check(LoanHealthText.addCollateralLine(5000, target: d("2.5"), locale: Locale(identifier: "en_US")).contains("5,000"),
      "add collateral copy")
check(LoanHealthText.withdrawLine(5000, target: d("1.5"), locale: Locale(identifier: "en_US")).contains("Withdraw up to"),
      "withdraw copy")

for localeID in ["en_US", "fr_FR", "de_DE"] {
    let locale = Locale(identifier: localeID)
    let visibleRepay = LoanHealthText.repayLine(4210, target: 2, locale: locale)
    let hiddenRepay = LoanHealthText.repayLine(4210, target: 2, locale: locale, privacyHidden: true)
    let formatted = LoanHealthText.dollars(4210, locale: locale)
    check(visibleRepay.contains(formatted), "visible repay keeps the \(localeID) amount")
    check(hiddenRepay.contains(LoanHealthText.hiddenFigure), "hidden repay redacts in \(localeID)")
    check(!hiddenRepay.contains(formatted), "hidden repay drops the \(localeID) amount")
    check(!hiddenRepay.contains("4210") && !hiddenRepay.contains("4,210") && !hiddenRepay.contains("4.210"),
          "hidden repay has no raw \(localeID) digits from the amount")

    let hiddenAdd = LoanHealthText.addCollateralLine(5000, target: d("2.5"), locale: locale, privacyHidden: true)
    check(!hiddenAdd.contains(LoanHealthText.dollars(5000, locale: locale)),
          "hidden add collateral drops the \(localeID) amount")
    let hiddenWithdraw = LoanHealthText.withdrawLine(5000, target: d("1.5"), locale: locale, privacyHidden: true)
    check(!hiddenWithdraw.contains(LoanHealthText.dollars(5000, locale: locale)),
          "hidden withdraw drops the \(localeID) amount")

    let liq = LiquidationPrice.price(price: 1840, current: 3200, dropFraction: d("0.425"))
    let hiddenLiq = LoanHealthText.liquidationLine(symbol: "ETH", liq, locale: locale, privacyHidden: true)
    check(hiddenLiq.contains(LoanHealthText.hiddenFigure), "hidden liquidation redacts in \(localeID)")
    check(!hiddenLiq.contains(LoanHealthText.dollars(1840, locale: locale)),
          "hidden liquidation drops the \(localeID) price")

    let hiddenSupply = LoanHealthText.supplyOnlyLine(name: "Aave", suppliedUSD: 1240, locale: locale, privacyHidden: true)
    check(!hiddenSupply.contains(LoanHealthText.dollars(1240, locale: locale)),
          "hidden supply line drops the \(localeID) amount")
}
check(LoanHealthText.bufferBadge(d("0.42")) == "42% buffer", "buffer badge")
check(LoanHealthText.bufferBadge(0) == "At liquidation", "zero buffer badge")
check(!LoanHealthText.addCollateralLine(1, target: 2).contains("\u{2014}"), "no em dash in add copy")
check(!LoanHealthText.withdrawLine(1, target: 2).contains("\u{2014}"), "no em dash in withdraw copy")

// Per-loan alert floor
var settings = LoanAlertSettings()
settings.healthEnabled = true
settings.healthThreshold = d("1.5")
settings.perLoanThresholds["L2"] = d("2.0")
check(settings.threshold(for: "L1") == d("1.5"), "missing per-loan floor uses the shared one")
check(settings.threshold(for: "L2") == d("2.0"), "per-loan floor wins")
let obs = LoanObservation(id: "L2", name: "Aave Base", kind: .debt(health: d("1.8"), proximity: []))
let fired = LoanAlertRules.evaluate([obs], settings: settings, state: .init())
check(fired.messages.count == 1, "per-loan floor fires above the shared 1.5")

check(!DailySummary.shouldSend(enabled: false, lastSent: nil), "summary stays off until enabled")
check(DailySummary.shouldSend(enabled: true, lastSent: nil), "first summary can send")
let noon = Date(timeIntervalSince1970: 1_700_000_000)
check(!DailySummary.shouldSend(enabled: true, lastSent: noon, now: noon.addingTimeInterval(60), calendar: utc),
      "same day summary stays quiet")
check(DailySummary.shouldSend(enabled: true, lastSent: noon, now: noon.addingTimeInterval(26 * 3600), calendar: utc),
      "next day summary can send")
let hiddenNote = DailySummary.message(netWorth: 12000, lowestHealth: d("1.8"), privacyHidden: true)
check(hiddenNote.body.contains("hidden"), "daily summary respects privacy")
check(!hiddenNote.body.contains("\u{2014}"), "no em dash in daily summary")

// MARK: Total unrealized PnL

let priced = UnrealizedPnLMath.aggregate([
    UnrealizedHolding(costBasisUSD: 21000, marketValueUSD: 32000),
    UnrealizedHolding(costBasisUSD: 3600, marketValueUSD: 6400),
])
near(priced.amountUSD, 13800, message: "unrealized sums priced holdings")
near(priced.costBasisUSD, 24600, message: "cost basis sums priced holdings")
near(priced.fraction, d("0.560975"), tol: d("0.0001"), message: "return vs entered cost")
check(priced.pricedHoldings == 2 && priced.totalHoldings == 2, "all holdings priced")
check(priced.missingPriceCaption == nil, "no caption when every holding has a price")

let mixed = UnrealizedPnLMath.aggregate([
    UnrealizedHolding(costBasisUSD: 21000, marketValueUSD: 32000),
    UnrealizedHolding(costBasisUSD: 0, marketValueUSD: 1200),
    UnrealizedHolding(costBasisUSD: 500, marketValueUSD: nil),
    UnrealizedHolding(costBasisUSD: 1800, marketValueUSD: 1800, isLiability: true),
])
near(mixed.amountUSD, 11000, message: "missing basis and liabilities stay out of the total")
check(mixed.pricedHoldings == 1 && mixed.totalHoldings == 3, "caption counts open holdings only")
check(mixed.missingPriceCaption == "Based on 1 of 3 holdings with an entered price", "missing price caption")

let loss = UnrealizedPnLMath.aggregate([
    UnrealizedHolding(costBasisUSD: 10000, marketValueUSD: 8000),
])
near(loss.amountUSD, -2000, message: "unrealized loss is negative")
near(loss.fraction, d("-0.2"), message: "loss percent")

let empty = UnrealizedPnLMath.aggregate([])
check(empty.amountUSD == 0 && empty.fraction == nil && empty.totalHoldings == 0, "empty book is zero")
check(!((mixed.missingPriceCaption ?? "").contains("\u{2014}")), "no em dash in unrealized caption")

if failures > 0 {
    print("\(failures) Argus 1.0.8 check(s) failed")
    exit(1)
}
print("Argus 1.0.8: all checks passed")
