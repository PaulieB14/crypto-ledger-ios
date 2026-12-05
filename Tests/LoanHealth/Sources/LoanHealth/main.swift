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

// MARK: Bands
check(HealthBand(healthFactor: d("2.01")) == .safe, "above 2 is safe")
check(HealthBand(healthFactor: 2) == .caution, "exactly 2 is caution")
check(HealthBand(healthFactor: d("1.5")) == .caution, "exactly 1.5 is caution")
check(HealthBand(healthFactor: d("1.49")) == .danger, "below 1.5 is danger")
check(HealthBand(healthFactor: nil) == .unknown, "missing is unknown")

// MARK: One collateral, stable debt
// 10 ETH at $2,000, LT 0.80, 8,000 USDC debt: HF = 16,000 / 8,000 = 2.
let eth = HealthLeg(symbol: "ETH", amount: 10, priceUSD: 2000, liquidationThreshold: d("0.8"))
let usdcDebt = HealthLeg(symbol: "USDC", amount: 8000, priceUSD: 1)
near(LoanMath.healthFactor(collateral: [eth], debt: [usdcDebt]), 2, message: "single HF")
// Liquidates when 10 * p * 0.8 = 8000, p = 1000, a 50% drop.
if case let .price(p, current, drop) = LoanMath.liquidationPrice(of: 0, collateral: [eth], debt: [usdcDebt]) {
    near(p, 1000, message: "single liquidation price")
    near(current, 2000, message: "current price carried")
    near(drop, d("0.5"), message: "single drop")
} else { check(false, "single liquidation price missing") }
check(LoanHealthText.liquidationLine(symbol: "ETH",
        LoanMath.liquidationPrice(of: 0, collateral: [eth], debt: [usdcDebt]),
        locale: Locale(identifier: "en_US")) == "ETH liquidates at $1,000 (50% below now)",
      "liquidation copy")

// MARK: Two collateral assets, others held constant
// cbBTC 1 at $60,000 LT 0.75 (45,000 weighted) + ETH 10 at $2,000 LT 0.80 (16,000).
// Debt 50,000 USDC. HF = 61,000 / 50,000 = 1.22.
let btc = HealthLeg(symbol: "cbBTC", amount: 1, priceUSD: 60000, liquidationThreshold: d("0.75"))
near(LoanMath.healthFactor(collateral: [btc, eth], debt: [HealthLeg(symbol: "USDC", amount: 50000, priceUSD: 1)]),
     d("1.22"), message: "two-asset HF")
let bigDebt = [HealthLeg(symbol: "USDC", amount: 50000, priceUSD: 1)]
// ETH liquidation with BTC fixed: 10 * p * 0.8 + 45,000 = 50,000, p = 625.
if case let .price(p, _, _) = LoanMath.liquidationPrice(of: 1, collateral: [btc, eth], debt: bigDebt) {
    near(p, 625, message: "ETH price with BTC held")
} else { check(false, "ETH price with BTC held missing") }
// BTC liquidation with ETH fixed: p * 0.75 + 16,000 = 50,000, p = 45,333.33.
if case let .price(p, _, _) = LoanMath.liquidationPrice(of: 0, collateral: [btc, eth], debt: bigDebt) {
    near(p, d("45333.3333"), message: "BTC price with ETH held")
} else { check(false, "BTC price with ETH held missing") }
// Other collateral alone covers the debt.
let smallDebt = [HealthLeg(symbol: "USDC", amount: 10000, priceUSD: 1)]
check(LoanMath.liquidationPrice(of: 1, collateral: [btc, eth], debt: smallDebt) == .notReachable,
      "ETH cannot liquidate when BTC covers the debt")

// MARK: Stablecoin collateral
let usdcCol = HealthLeg(symbol: "USDC", amount: 5000, priceUSD: 1, liquidationThreshold: d("0.78"))
check(LoanMath.liquidationPrice(of: 1, collateral: [eth, usdcCol], debt: [usdcDebt]) == .stable,
      "stable collateral shows no price")
check(LoanHealthText.liquidationLine(symbol: "USDC", .stable).contains("stablecoin"), "stable copy")

// MARK: Same asset borrowed and supplied
// 10 ETH supplied (LT 0.8), 2 ETH borrowed + 4,000 USDC.
// 8p = 4000 + 2p, p = 666.67.
let mixedDebt = [HealthLeg(symbol: "ETH", amount: 2, priceUSD: 2000), HealthLeg(symbol: "USDC", amount: 4000, priceUSD: 1)]
if case let .price(p, _, _) = LoanMath.liquidationPrice(of: 0, collateral: [eth], debt: mixedDebt) {
    near(p, d("666.6667"), message: "same-asset debt moves with price")
} else { check(false, "same-asset debt price missing") }

// MARK: Unknown inputs never look safe
let unpriced = HealthLeg(symbol: "ETH", amount: 10, priceUSD: nil, liquidationThreshold: d("0.8"))
check(LoanMath.healthFactor(collateral: [unpriced], debt: [usdcDebt]) == nil, "missing price gives no HF")
check(LoanMath.liquidationPrice(of: 0, collateral: [unpriced], debt: [usdcDebt]) == .unknown, "missing price is unknown")
let noLT = HealthLeg(symbol: "ETH", amount: 10, priceUSD: 2000)
check(LoanMath.healthFactor(collateral: [noLT], debt: [usdcDebt]) == nil, "missing threshold gives no HF")
check(LoanMath.healthAfterDrop(d("0.1"), collateral: [noLT], debt: [usdcDebt]) == nil, "what-if needs a threshold")
check(LoanMath.repayToReach(2, collateral: [unpriced], debt: [usdcDebt]) == nil, "repay needs prices")
check(LoanMath.healthFactor(collateral: [eth], debt: []) == nil, "no debt has no HF")
check(LoanHealthText.healthNumber(nil) == "unknown", "unknown copy")
check(LoanHealthText.repayLine(nil) == "Repay amount unknown", "unknown repay copy")

// Collateral switched off does not protect the loan.
var off = eth; off.usedAsCollateral = false
check(LoanMath.healthFactor(collateral: [off, btc], debt: [usdcDebt]) == LoanMath.healthFactor(collateral: [btc], debt: [usdcDebt]),
      "collateral switched off is ignored")

// MARK: What-if
// 30% drop on ETH with stable debt: 16,000 * 0.7 / 8,000 = 1.4.
near(LoanMath.healthAfterDrop(d("0.3"), collateral: [eth], debt: [usdcDebt]), d("1.4"), message: "30% drop")
near(LoanMath.healthAfterDrop(0, collateral: [eth], debt: [usdcDebt]), 2, message: "0% drop is today")
// Stable collateral does not drop: 16,000*0.5 + 3,900 = 11,900 / 8,000.
near(LoanMath.healthAfterDrop(d("0.5"), collateral: [eth, usdcCol], debt: [usdcDebt]), d("1.4875"), message: "stable collateral holds")

// Repay to 2.0 from HF 1.22 (61,000 weighted / 50,000): 50,000 - 30,500 = 19,500.
near(LoanMath.repayToReach(2, collateral: [btc, eth], debt: bigDebt), 19500, message: "repay to 2.0")
near(LoanMath.repayToReach(2, collateral: [eth], debt: [HealthLeg(symbol: "USDC", amount: 5000, priceUSD: 1)]), 0, message: "already above target")
near(LoanMath.repayToReach(2, collateral: [eth], debt: smallDebt), 2000, message: "1.6 to 2.0 needs 2,000")
check(LoanHealthText.repayLine(19500, locale: Locale(identifier: "en_US")) == "Repay $19,500 to get back to 2.0", "repay copy")
check(LoanHealthText.repayLine(0) == "Health is already at 2.0 or higher", "no repay copy")

// MARK: Calibration to the protocol's reported HF (E-Mode)
// Legs say 2.0; Aave says 2.2 (higher thresholds in E-Mode): k = 1.1.
let k = LoanMath.calibration(reported: d("2.2"), collateral: [eth], debt: [usdcDebt])
near(k, d("1.1"), message: "calibration factor")
near(LoanMath.healthFactor(collateral: [eth], debt: [usdcDebt], calibration: k ?? 1), d("2.2"), message: "calibrated HF matches reported")
check(LoanMath.calibration(reported: d("9"), collateral: [eth], debt: [usdcDebt]) == nil, "wild mismatch is not trusted")
check(LoanMath.calibration(reported: nil, collateral: [eth], debt: [usdcDebt]) == nil, "no reported HF, no calibration")

// MARK: Snapshot
let snap = LoanHealthSnapshot(loans: [
    .init(name: "Aave Ethereum", healthFactor: d("1.57"), known: true),
    .init(name: "Spark Ethereum", healthFactor: nil, known: false),
    .init(name: "Aave Base", healthFactor: d("3.1"), known: true),
], updatedAt: Date(timeIntervalSince1970: 0))
near(snap.lowest, d("1.57"), message: "lowest known HF")
check(snap.unknownCount == 1, "unknown count")
let suite = "argus.loanhealth.test.\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
snap.save(defaults: defaults)
check(LoanHealthSnapshot.load(defaults: defaults) == snap, "snapshot round trip")
defaults.removePersistentDomain(forName: suite)


// MARK: Report
let readReport = LoanHealthReport(id: "Aave Ethereum · 0xabc", name: "Aave Ethereum",
    status: .read(reported: d("2.2"), collateral: [eth], debt: [usdcDebt], legsComplete: true, fromAPI: false),
    updatedAt: Date())
check(readReport.band == .safe, "report band")
if case let .price(p, _, _) = readReport.liquidationPrices.first?.value {
    // Calibrated k = 1.1: 10 * p * 0.8 * 1.1 = 8000, p = 909.09.
    near(p, d("909.0909"), message: "calibrated liquidation price")
} else { check(false, "report liquidation price missing") }
near(readReport.healthAfterDrop(0), d("2.2"), message: "report what-if at 0 matches reported")
let partial = LoanHealthReport(id: "x", name: "Aave Ethereum",
    status: .read(reported: d("1.8"), collateral: [eth], debt: [usdcDebt], legsComplete: false, fromAPI: false),
    updatedAt: Date())
check(partial.healthFactor == d("1.8"), "partial read keeps the protocol's HF")
check(partial.liquidationPrices.first?.value == .unknown, "partial read hides liquidation prices")
check(partial.healthAfterDrop(d("0.2")) == nil, "partial read hides what-if")
check(partial.repayToReach(2) == nil, "partial read hides repay")
let failed = LoanHealthReport(id: "y", name: "Spark Ethereum", status: .unknown, updatedAt: Date())
check(failed.healthFactor == nil && failed.band == .unknown, "failed read is unknown")
check(failed.snapshotLoan.known == false, "failed read is unknown in the widget")
check(failed.liquidationPrices.isEmpty, "failed read shows no prices")
let noDebt = LoanHealthReport(id: "z", name: "Aave Base",
    status: .read(reported: nil, collateral: [eth], debt: [], legsComplete: true, fromAPI: false), updatedAt: Date())
check(noDebt.snapshotLoan.known && noDebt.snapshotLoan.healthFactor == nil, "no debt is known with no HF")

// No em dash in any copy.
let copy = [
    LoanHealthText.liquidationLine(symbol: "ETH", .notReachable),
    LoanHealthText.liquidationLine(symbol: "ETH", .unknown),
    LoanHealthText.liquidationLine(symbol: "ETH", .price(price: 10, current: 5, dropFraction: -1)),
    LoanHealthText.repayLine(5),
]
check(!copy.contains { $0.contains("\u{2014}") }, "no em dash in copy")

if failures > 0 {
    print("\(failures) loan health check(s) failed")
    exit(1)
}
print("Loan health math: all checks passed")
