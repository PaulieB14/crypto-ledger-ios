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
check(failed.snapshotLoan?.known == false, "failed read is unknown in the widget")
check(failed.liquidationPrices.isEmpty, "failed read shows no prices")
let noDebt = LoanHealthReport(id: "z", name: "Aave Base",
    status: .read(reported: nil, collateral: [eth], debt: [], legsComplete: true, fromAPI: false), updatedAt: Date())
check(noDebt.state == .supplyOnly(suppliedUSD: 20000), "no debt with real collateral is supply only")
check(noDebt.snapshotLoan == nil, "supply only never reaches the widget's loans")
check(noDebt.healthFactor == nil, "supply only has no health factor")


// MARK: Loan state classification (shared across protocols)
func facts(read: Bool = true, full: Bool = true, collateral: [HealthLeg] = [], debt: [HealthLeg] = [],
           hf: Decimal? = nil, cUSD: Decimal? = nil, dUSD: Decimal? = nil, proto: String = "Aave") -> LoanFacts {
    LoanFacts(protocolName: proto, readOK: read, fullyRead: full, collateral: collateral, debt: debt,
              reportedHealth: hf, collateralUSD: cUSD, debtUSD: dUSD)
}
let ethLeg = HealthLeg(symbol: "ETH", amount: 10, priceUSD: 2000, liquidationThreshold: d("0.8"))
let usdc = HealthLeg(symbol: "USDC", amount: 8000, priceUSD: 1)

// Debt with collateral and a health factor: full card.
check(LoanClassifier.classify(facts(collateral: [ethLeg], debt: [usdc], hf: 2)) == .hasDebt, "debt is a health card")
// Supply only: compact row with the value.
check(LoanClassifier.classify(facts(collateral: [ethLeg])) == .supplyOnly(suppliedUSD: 20000), "supply only")
// The real Arbitrum case: 0.0000049 WETH, no debt: dust, hidden.
let dust = HealthLeg(symbol: "ETH", amount: d("0.000004936549808497"), priceUSD: d("1337"), liquidationThreshold: d("0.83"))
check(LoanClassifier.classify(facts(collateral: [dust])) == .hidden, "Arbitrum dust supply is hidden")
check(LoanClassifier.classify(facts(collateral: [HealthLeg(symbol: "ETH", amount: d("0.0007"), priceUSD: 1400)])) == .hidden, "just under $1 is hidden")
check(LoanClassifier.classify(facts(collateral: [HealthLeg(symbol: "ETH", amount: d("0.0008"), priceUSD: 1400)])) == .supplyOnly(suppliedUSD: d("1.12")), "just over $1 is shown")
// Empty read: hidden. No legs, nothing owed.
check(LoanClassifier.classify(facts()) == .hidden, "empty is hidden")
// Dust debt does not make a loan.
check(LoanClassifier.classify(facts(collateral: [ethLeg], debt: [HealthLeg(symbol: "USDC", amount: d("0.004"), priceUSD: 1)], hf: 999)) == .supplyOnly(suppliedUSD: 20000),
      "sub-cent debt is dust")
// Failed read: unknown, never no debt.
check(LoanClassifier.classify(facts(read: false)) == .unknown(.readFailed), "failed read is unknown")
check(LoanClassifier.classify(facts(read: false, collateral: [], debt: [])) != .hidden, "failed read is never hidden")
// Partial read with no debt seen: unknown, never no debt.
check(LoanClassifier.classify(facts(full: false, collateral: [ethLeg])) == .unknown(.partialRead), "partial read without debt is unknown")
check(LoanClassifier.classify(facts(full: false)) == .unknown(.partialRead), "partial empty read is unknown")
// Partial read that saw debt and a protocol health factor still shows the health number.
check(LoanClassifier.classify(facts(full: false, collateral: [ethLeg], debt: [usdc], hf: d("1.8"))) == .hasDebt, "partial read with debt and HF is a card")
// Debt with no collateral: bad data, unknown.
check(LoanClassifier.classify(facts(debt: [usdc], hf: 2)) == .unknown(.noCollateral), "debt without collateral is unknown")
var off2 = ethLeg; off2.usedAsCollateral = false
check(LoanClassifier.classify(facts(collateral: [off2], debt: [usdc], hf: 2)) == .unknown(.noCollateral), "debt with collateral switched off is unknown")
// Debt with no usable health factor: unknown, not safe.
check(LoanClassifier.classify(facts(collateral: [ethLeg], debt: [usdc], hf: nil)) == .unknown(.noHealthFactor), "debt without HF is unknown")
check(LoanClassifier.classify(facts(collateral: [ethLeg], debt: [usdc], hf: 0)) == .unknown(.noHealthFactor), "zero HF is unknown")
check(LoanClassifier.classify(facts(collateral: [ethLeg], debt: [usdc], hf: -1)) == .unknown(.noHealthFactor), "negative HF is unknown")
// Unpriced debt cannot be called safe.
check(LoanClassifier.classify(facts(collateral: [ethLeg], debt: [HealthLeg(symbol: "XYZ", amount: 5, priceUSD: nil)], hf: 3)) == .unknown(.unpriced),
      "unpriced debt is unknown")
// Unpriced supply uses the protocol's total, or is unknown without one.
let unpricedSupply = HealthLeg(symbol: "XYZ", amount: 5, priceUSD: nil)
check(LoanClassifier.classify(facts(collateral: [unpricedSupply], cUSD: 250)) == .supplyOnly(suppliedUSD: 250), "protocol total backs an unpriced supply")
check(LoanClassifier.classify(facts(collateral: [unpricedSupply])) == .unknown(.unpriced), "unpriced supply with no total is unknown")
// Debt known only from the protocol total (no itemised legs) still counts.
check(LoanClassifier.classify(facts(collateral: [ethLeg], hf: 2, dUSD: 5000)) == .hasDebt, "debt from the protocol total")
// Supply only counts every supplied leg, collateral on or off, exactly once.
check(LoanClassifier.classify(facts(collateral: [ethLeg, off2])) == .supplyOnly(suppliedUSD: 40000), "supplied value sums each leg once")

// Protocol plug-in point.
check(LoanProtocolSupport.supportsHealthCard("Aave") && LoanProtocolSupport.supportsHealthCard("Spark"), "Aave and Spark have cards")
check(LoanProtocolSupport.supportsHealthCard("Aave V4"), "Aave V4 has a health card")
check(!LoanProtocolSupport.supportsHealthCard("Fluid") && !LoanProtocolSupport.supportsHealthCard("Morpho"), "others plug in later")

// Reports: state drives health factor, snapshot and copy.
func report(_ status: LoanHealthReport.Status, full: Bool = true, cUSD: Decimal? = nil, dUSD: Decimal? = nil) -> LoanHealthReport {
    LoanHealthReport(id: "i", name: "Aave Arbitrum", status: status, updatedAt: Date(), collateralUSD: cUSD, debtUSD: dUSD, fullyRead: full)
}
let arbitrum = report(.read(reported: nil, collateral: [dust], debt: [], legsComplete: true, fromAPI: false))
check(arbitrum.state == .hidden, "report: Arbitrum dust is hidden")
check(arbitrum.snapshotLoan == nil, "report: hidden never reaches the widget")
let supply = report(.read(reported: nil, collateral: [ethLeg], debt: [], legsComplete: true, fromAPI: false))
check(LoanHealthText.supplyOnlyLine(name: "Aave Arbitrum", suppliedUSD: 20000, locale: Locale(identifier: "en_US")) == "Aave Arbitrum: $20,000 supplied, no debt", "supply only copy")
check(supply.suppliedUSD == 20000, "supplied value on the report")
// API fallback is never a chain read, so it cannot claim "no debt".
let apiNoDebt = report(.read(reported: nil, collateral: [ethLeg], debt: [], legsComplete: true, fromAPI: true), full: false)
check(apiNoDebt.state == .unknown(.partialRead), "API fallback cannot claim no debt")
check(apiNoDebt.snapshotLoan?.known == false, "API no debt is unknown in the widget")
for reason in [LoanState.Reason.readFailed, .partialRead, .noCollateral, .noHealthFactor, .unpriced] {
    let line = LoanHealthText.unknownLine(reason)
    check(line.contains("unknown") && !line.lowercased().contains("no debt"), "unknown copy for \(reason) never says no debt")
    check(!line.contains("\u{2014}"), "no em dash in unknown copy for \(reason)")
}
check(!LoanHealthText.supplyOnlyLine(name: "x", suppliedUSD: 5).contains("\u{2014}"), "no em dash in supply copy")

// Widget snapshot: lowest HF among debt positions only.
let debtReport = report(.read(reported: d("1.57"), collateral: [ethLeg], debt: [usdc], legsComplete: true, fromAPI: false))
let loans = [debtReport, supply, arbitrum].compactMap(\.snapshotLoan)
check(loans.count == 1 && loans[0].healthFactor == d("1.57"), "widget gets debt positions only")
let mixed = LoanHealthSnapshot(loans: loans, updatedAt: Date(), supplyOnly: 1)
near(mixed.lowest, d("1.57"), message: "lowest ignores supply-only")
check(mixed.unknownCount == 0, "supply only is not unknown")
// Old snapshots (no supplyOnly key) still decode.
let oldJSON = #"{"loans":[{"name":"Aave Ethereum","healthFactor":1.57,"known":true}],"updatedAt":0}"#.data(using: .utf8)!
check((try? JSONDecoder().decode(LoanHealthSnapshot.self, from: oldJSON)) != nil, "old snapshot still decodes")

// MARK: Receipt tokens (Codex fixes on PR #10)
func freshDefaults() -> (UserDefaults, String) {
    let name = "argus.receipts.test.\(UUID().uuidString)"
    return (UserDefaults(suiteName: name)!, name)
}
let aWETH = "0x4d5F47FA6A74757f35c14fD3a6Ef8E3C9BC514E8"
let vUSDC = "0xeA51d7853EEFb32b6ee06b1C12E6dcCA88Be0fFE"

// P2: the unpriced import path and the priced path share one scoped key.
let blockedSet: Set<String> = [ReceiptTokenStore.scopedKey(chain: "ethereum", contract: aWETH)]
check(ReceiptTokenStore.isBlocked(chain: "ethereum", contract: aWETH.lowercased(), in: blockedSet), "scoped key blocks the receipt token")
check(ReceiptTokenStore.isBlocked(chain: "Ethereum", contract: aWETH, in: blockedSet), "key is case-insensitive")
check(!ReceiptTokenStore.isBlocked(chain: "base", contract: aWETH, in: blockedSet), "the same address on another chain is a different token")
check(!blockedSet.contains(aWETH.lowercased()), "a bare address never matches a scoped set (the unpriced-path bug)")

// P2: the pre-1.0.7 cache is read and migrated.
do {
    let (defaults, name) = freshDefaults()
    defaults.set([aWETH.lowercased(), vUSDC.lowercased(), "garbage"], forKey: ReceiptTokenStore.legacyKey)
    let known = ReceiptTokenStore.known(defaults: defaults)
    check(known.contains(ReceiptTokenStore.scopedKey(chain: "ethereum", contract: aWETH)), "legacy aToken is blocked on ethereum after upgrade")
    check(known.contains(ReceiptTokenStore.scopedKey(chain: "arbitrum", contract: vUSDC)), "legacy debt token is blocked on an Aave chain")
    check(!known.contains { $0.hasSuffix("garbage") }, "junk legacy entries are dropped")
    check(defaults.stringArray(forKey: ReceiptTokenStore.legacyKey) == nil, "legacy key is removed after migration")
    check(Set(defaults.stringArray(forKey: ReceiptTokenStore.key) ?? []) == known, "migrated list is saved under .v2")
    check(ReceiptTokenStore.known(defaults: defaults) == known, "migration is idempotent")
    // A later remember keeps the migrated entries.
    ReceiptTokenStore.remember(["0x1111111111111111111111111111111111111111"], chain: "base", defaults: defaults)
    check(ReceiptTokenStore.known(defaults: defaults).isSuperset(of: known), "remember keeps migrated entries")
    defaults.removePersistentDomain(forName: name)
}

// Concurrent saves from several markets keep every token (the PR #9 note).
do {
    let (defaults, name) = freshDefaults()
    let chains = ["ethereum", "base", "arbitrum", "optimism", "polygon", "gnosis", "scroll", "celo"]
    nonisolated(unsafe) let shared = defaults
    DispatchQueue.concurrentPerform(iterations: chains.count * 5) { i in
        let chain = chains[i % chains.count]
        let token = "0x" + String(format: "%040x", i + 1)
        ReceiptTokenStore.remember([token], chain: chain, defaults: shared)
    }
    check(ReceiptTokenStore.known(defaults: defaults).count == chains.count * 5, "concurrent remembers lose nothing")
    defaults.removePersistentDomain(forName: name)
}

// P1: the API fallback names aToken and vToken from the reserve query.
let q = AaveReserveTokens.query(underlyings: ["0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2", "0xc02aaa39b223fe8d0a0e5c4f27ead9083c756cc2", "0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf"])
check(q != nil && q!.contains("reserve(request:") && q!.contains("aToken { address }") && q!.contains("vToken { address }"), "reserve query asks for aToken and vToken")
check(q?.components(separatedBy: "underlyingToken").count == 3, "reserve query dedupes the same underlying")
check(AaveReserveTokens.query(underlyings: ["0xnot-an-address\" } evil"]) == nil, "non-hex input never reaches the query")
check(AaveReserveTokens.query(underlyings: []) == nil, "no underlyings, no query")
let reserveData: [String: Any] = [
    "r0": ["aToken": ["address": aWETH], "vToken": ["address": vUSDC]],
    "r1": ["aToken": ["address": "0x5c647cE0Ae10658ec44FA4E11A51c96e94efd1Dd"], "vToken": NSNull()],
    "r2": NSNull(),
]
let parsed = AaveReserveTokens.parse(reserveData)
check(parsed.contains(aWETH.lowercased()) && parsed.contains(vUSDC.lowercased()), "parse returns aToken and vToken lowercased")
check(parsed.contains("0x5c647ce0ae10658ec44fa4e11a51c96e94efd1dd"), "parse keeps a reserve with only an aToken")
check(parsed.count == 3, "a reserve the API did not return adds nothing")
check(AaveReserveTokens.parse([:]).isEmpty, "empty answer, no tokens")


// MARK: Alerts: price targets
func priceAlert(_ dir: PriceAlert.Direction, _ target: Decimal, rearms: Bool? = nil) -> PriceAlert {
    PriceAlert(assetID: "ETH", targetUSD: target, direction: dir, rearms: rearms)
}
// One-shot (older behavior): fires once, then switches off.
do {
    var a = priceAlert(.above, 2000)
    var r = PriceAlertRules.step(a, price: 1900); check(!r.fire, "below target does not fire")
    r = PriceAlertRules.step(a, price: 2000); check(r.fire && !r.alert.isActive, "crossing fires and one-shot switches off")
    a = r.alert
    check(!PriceAlertRules.step(a, price: 2500).fire, "a switched-off alert stays quiet")
}
// Re-arming: once per crossing, quiet while it stays crossed, re-arms after a 2% recovery.
do {
    var a = priceAlert(.above, 2000, rearms: true)
    var r = PriceAlertRules.step(a, price: 2050); check(r.fire && r.alert.isActive && r.alert.triggered == true, "re-arming alert fires and stays active")
    a = r.alert
    for p in [Decimal(2100), 2300, 2001] { check(!PriceAlertRules.step(a, price: p).fire, "no repeat while above target (\(p))") }
    r = PriceAlertRules.step(a, price: 1970); check(!r.fire && r.alert.triggered == true, "inside the 2% band is still triggered")
    a = r.alert
    r = PriceAlertRules.step(a, price: 1960); check(!r.fire && r.alert.triggered == nil, "2% below target re-arms")
    a = r.alert
    check(PriceAlertRules.step(a, price: 2010).fire, "fires again on the next crossing")
}
do {
    var a = priceAlert(.below, 1500, rearms: true)
    var r = PriceAlertRules.step(a, price: 1490); check(r.fire, "below alert fires")
    a = r.alert
    check(PriceAlertRules.step(a, price: 1520).alert.triggered == true, "1.3% back is not enough to re-arm")
    r = PriceAlertRules.step(a, price: 1531); check(r.alert.triggered == nil && !r.fire, "2% back re-arms a below alert")
}
// A missing or failed quote changes nothing, in either direction.
do {
    let a = priceAlert(.above, 2000, rearms: true)
    check(PriceAlertRules.step(a, price: nil) == (a, false), "no price, no change")
    check(PriceAlertRules.step(a, price: 0).fire == false, "zero price never fires")
    var fired = a; fired.triggered = true
    check(PriceAlertRules.step(fired, price: nil).alert.triggered == true, "a failed quote does not re-arm")
}
// Old saved alerts (no rearms or triggered keys) still decode and stay one-shot.
let oldAlert = #"{"id":"6C0B5E0A-0000-4000-8000-000000000001","assetID":"BTC","targetUSD":90000,"direction":"above","isActive":true,"createdAt":0}"#.data(using: .utf8)!
let decodedOld = try? JSONDecoder().decode(PriceAlert.self, from: oldAlert)
check(decodedOld != nil && decodedOld?.rearms == nil, "old price alert still decodes as one-shot")
// Wrapped assets follow their base.
check(AlertPriceLookup.price(for: "cbBTC", in: ["BTC": 90000]) == 90000, "cbBTC follows BTC")
check(AlertPriceLookup.price(for: "WETH", in: ["ETH": 2000]) == 2000, "WETH follows ETH")
check(AlertPriceLookup.price(for: "cbBTC", in: ["CBBTC": 91000, "BTC": 90000]) == 91000, "own quote wins")
check(AlertPriceLookup.price(for: "XYZ", in: ["BTC": 1]) == nil, "unknown asset has no price")

// MARK: Alerts: loans
func debtObs(_ id: String = "L1", hf: Decimal, near: [LoanObservation.Proximity] = []) -> LoanObservation {
    LoanObservation(id: id, name: "Aave Ethereum", kind: .debt(health: hf, proximity: near))
}
let unknownObs = LoanObservation(id: "L1", name: "Aave Ethereum", kind: .unknown)
let noneObs = LoanObservation(id: "L1", name: "Aave Ethereum", kind: .none)
func run(_ obs: [LoanObservation], _ s: LoanAlertSettings, _ st: LoanAlertState) -> (LoanAlertState, [AlertMessage]) {
    let r = LoanAlertRules.evaluate(obs, settings: s, state: st); return (r.state, r.messages)
}
var on = LoanAlertSettings(); on.healthEnabled = true   // threshold 1.5

// Off by default, nothing fires.
check(!LoanAlertSettings().anyEnabled, "alerts are off by default")
check(LoanAlertSettings().healthThreshold == d("1.5"), "suggested threshold is 1.5")
check(run([debtObs(hf: d("1.1"))], LoanAlertSettings(), .init()).1.isEmpty, "disabled settings never fire")

// Trigger, dedupe, hysteresis.
do {
    var st = LoanAlertState()
    var (n, m) = run([debtObs(hf: d("1.6"))], on, st); check(m.isEmpty, "above threshold is quiet"); st = n
    (n, m) = run([debtObs(hf: d("1.49"))], on, st); check(m.count == 1 && m[0].id == "health:L1", "below threshold fires once"); st = n
    (n, m) = run([debtObs(hf: d("1.40"))], on, st); check(m.isEmpty, "no repeat while still low"); st = n
    (n, m) = run([debtObs(hf: d("1.55"))], on, st); check(m.isEmpty, "back above threshold alone does not re-arm"); st = n
    (n, m) = run([debtObs(hf: d("1.30"))], on, st); check(m.isEmpty, "bouncing near the line does not repeat"); st = n
    (n, m) = run([debtObs(hf: d("1.60"))], on, st); check(m.isEmpty && n.loans["L1"]?.healthFired == false, "threshold plus 0.1 re-arms"); st = n
    (n, m) = run([debtObs(hf: d("1.2"))], on, st); check(m.count == 1, "fires again after recovery"); st = n
    check(!m[0].body.contains("\u{2014}") && !m[0].title.contains("\u{2014}"), "no em dash in health alert")
}
// Exactly at the threshold is not below it.
check(run([debtObs(hf: d("1.5"))], on, .init()).1.isEmpty, "equal to threshold does not fire")

// Unknown reads: never fire a health alert, never reset an arm, never read as safe.
do {
    var st = LoanAlertState()
    st = run([debtObs(hf: d("1.3"))], on, st).0
    for _ in 0..<5 {
        let (n, m) = run([unknownObs], on, st); check(m.isEmpty, "unknown read sends nothing by default"); st = n
    }
    check(st.loans["L1"]?.healthFired == true, "unknown reads keep the fired arm")
    let (_, m) = run([debtObs(hf: d("1.35"))], on, st); check(m.isEmpty, "no repeat after a gap of unknown reads")
    // A fresh loan whose first reads are unknown never alerts as low.
    var st2 = LoanAlertState()
    for _ in 0..<5 { let (n, m) = run([unknownObs], on, st2); check(m.isEmpty, "unknown never triggers a low health alert"); st2 = n }
}
// Optional "couldn't check" notice: off by default, quiet, once, resets after a good read.
do {
    var s = on; s.unreachableEnabled = true
    var st = LoanAlertState()
    var msgs: [AlertMessage] = []
    for i in 1...6 { let (n, m) = run([unknownObs], s, st); st = n; msgs += m
        if i < 3 { check(m.isEmpty, "no notice before 3 failures (\(i))") } }
    check(msgs.count == 1 && msgs[0].id == "unreachable:L1", "one couldn't-check notice after 3 failures")
    check(!msgs[0].body.lowercased().contains("no debt") && !msgs[0].body.lowercased().contains("safe"), "notice never claims safe")
    st = run([debtObs(hf: d("2.5"))], s, st).0
    check(st.loans["L1"]?.failures == 0 && st.loans["L1"]?.unreachableSent == false, "a good read resets the failure count")
    var off = LoanAlertSettings(); off.healthEnabled = true
    var st2 = LoanAlertState(); var any: [AlertMessage] = []
    for _ in 0..<6 { let (n, m) = run([unknownObs], off, st2); st2 = n; any += m }
    check(any.isEmpty, "couldn't-check notice is off by default")
}
// A loan with no debt resets its arms, so a new loan can alert again.
do {
    var st = run([debtObs(hf: d("1.2"))], on, .init()).0
    check(st.loans["L1"]?.healthFired == true, "fired")
    st = run([noneObs], on, st).0
    check(st.loans["L1"] == nil, "no debt clears the loan's state")
    check(run([debtObs(hf: d("1.2"))], on, st).1.count == 1, "a new loan alerts again")
    let closed = LoanAlertRules.evaluate([], settings: on, state: run([debtObs(hf: d("1.2"))], on, .init()).0, closed: ["L1"])
    check(closed.state.loans["L1"] == nil, "a closed loan clears its state")
}
// Loans not asked this round keep their state; different loans are independent.
do {
    var st = run([debtObs("A", hf: d("1.2")), debtObs("B", hf: d("3"))], on, .init()).0
    check(st.loans["A"]?.healthFired == true && st.loans["B"]?.healthFired == false, "loans are independent")
    st = run([debtObs("B", hf: d("3"))], on, st).0
    check(st.loans["A"]?.healthFired == true, "an unasked loan keeps its state")
}
// Turning an alert off clears its arm, so turning it on while low alerts.
do {
    var st = run([debtObs(hf: d("1.2"))], on, .init()).0
    st = run([debtObs(hf: d("1.2"))], LoanAlertSettings(healthEnabled: false), st).0
    check(run([debtObs(hf: d("1.2"))], on, st).1.count == 1, "re-enabling while low alerts")
}

// Liquidation proximity.
func prox(_ drop: Decimal, _ sym: String = "ETH") -> LoanObservation.Proximity {
    .init(symbol: sym, price: 2000, liquidationPrice: 2000 * (1 - drop), dropFraction: drop)
}
do {
    var p = LoanAlertSettings(); p.proximityEnabled = true   // 20%
    check(!p.healthEnabled, "proximity is independent of health alerts")
    var st = LoanAlertState()
    var (n, m) = run([debtObs(hf: 3, near: [prox(d("0.35"))])], p, st); check(m.isEmpty, "far from liquidation is quiet"); st = n
    (n, m) = run([debtObs(hf: 3, near: [prox(d("0.19"))])], p, st); check(m.count == 1 && m[0].id == "proximity:L1:ETH", "within 20% fires"); st = n
    (n, m) = run([debtObs(hf: 3, near: [prox(d("0.10"))])], p, st); check(m.isEmpty, "no repeat while closer"); st = n
    (n, m) = run([debtObs(hf: 3, near: [prox(d("0.21"))])], p, st); check(m.isEmpty, "just outside is not enough to re-arm"); st = n
    (n, m) = run([debtObs(hf: 3, near: [prox(d("0.23"))])], p, st); check(m.isEmpty && n.loans["L1"]?.proximityFired.isEmpty == true, "2 points past the limit re-arms"); st = n
    (n, m) = run([debtObs(hf: 3, near: [prox(d("0.10"))])], p, st); check(m.count == 1, "fires again after recovery"); st = n
    // Each asset is its own arm.
    let two = run([debtObs(hf: 3, near: [prox(d("0.1"), "ETH"), prox(d("0.1"), "BTC")])], p, .init()).1
    check(two.count == 2, "each collateral asset alerts separately")
    // Already liquidatable.
    let liq = run([debtObs(hf: d("0.9"), near: [prox(d("-0.05"))])], p, .init()).1
    check(liq.count == 1 && liq[0].body.contains("at or below"), "already past liquidation price")
    // Unknown reads change nothing here either.
    var st2 = run([debtObs(hf: 3, near: [prox(d("0.1"))])], p, .init()).0
    st2 = run([unknownObs], p, st2).0
    check(run([debtObs(hf: 3, near: [prox(d("0.1"))])], p, st2).1.isEmpty, "unknown does not re-arm proximity")
}

// Observations come from the same state rules as the screen.
do {
    let debt = HealthLeg(symbol: "USDC", amount: 12000, priceUSD: 1)
    let eth = HealthLeg(symbol: "ETH", amount: 10, priceUSD: 2000, liquidationThreshold: d("0.8"))
    let rep = LoanHealthReport(id: "L1", name: "Aave Ethereum",
        status: .read(reported: d("1.3333"), collateral: [eth], debt: [debt], legsComplete: true, fromAPI: false), updatedAt: Date())
    if case let .debt(hf, near) = rep.observation.kind {
        check(hf == d("1.3333"), "observation health")
        check(near.count == 1 && near[0].symbol == "ETH" && near[0].dropFraction > d("0.24") && near[0].dropFraction < d("0.26"), "observation carries the liquidation distance")
    } else { check(false, "debt report is a debt observation") }
    let failedRep = LoanHealthReport(id: "L1", name: "x", status: .unknown, updatedAt: Date())
    check(failedRep.observation.kind == .unknown, "failed read is an unknown observation")
    let supplyRep = LoanHealthReport(id: "L1", name: "x",
        status: .read(reported: nil, collateral: [eth], debt: [], legsComplete: true, fromAPI: false), updatedAt: Date())
    check(supplyRep.observation.kind == .none, "supply only has nothing to alert on")
    let noCollateral = LoanHealthReport(id: "L1", name: "x",
        status: .read(reported: 2, collateral: [], debt: [debt], legsComplete: true, fromAPI: false), updatedAt: Date())
    check(noCollateral.observation.kind == .unknown, "debt with no collateral is unknown, not low or safe")
    let api = LoanHealthReport(id: "L1", name: "x",
        status: .read(reported: nil, collateral: [eth], debt: [], legsComplete: true, fromAPI: true), updatedAt: Date(), fullyRead: false)
    check(api.observation.kind == .unknown, "API fallback with no debt is unknown")
}

// Persistence: settings and state survive a relaunch, and a second run does not repeat.
do {
    let name = "argus.alerts.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    check(LoanAlertStorage.process([debtObs(hf: d("1.1"))], defaults: defaults).isEmpty, "nothing enabled, nothing posted")
    var s = LoanAlertSettings(); s.healthEnabled = true; s.healthThreshold = d("1.8")
    LoanAlertStorage.saveSettings(s, defaults)
    check(LoanAlertStorage.loadSettings(defaults) == s, "settings round trip")
    check(LoanAlertStorage.process([debtObs(hf: d("1.7"))], defaults: defaults).count == 1, "first low read posts")
    check(LoanAlertStorage.process([debtObs(hf: d("1.7"))], defaults: defaults).isEmpty, "second run does not repeat (state persisted)")
    check(LoanAlertStorage.loadState(defaults).loans["L1"]?.healthFired == true, "fired state persisted")
    check(LoanAlertStorage.process([debtObs(hf: d("1.95"))], defaults: defaults).isEmpty, "recovery is quiet")
    check(LoanAlertStorage.process([debtObs(hf: d("1.7"))], defaults: defaults).count == 1, "re-armed after recovery")
    defaults.removePersistentDomain(forName: name)
}
check(!AlertMessage(id: "x", title: LoanAlertRules.proximityBody("Aave", prox(d("0.1"))), body: "").title.contains("\u{2014}"), "no em dash in proximity copy")

// MARK: Aave V4 fixture (Main spoke, pinned collateral factors)
// Live-shaped amounts from the 2027-01-01 test wallet, frozen so the math
// does not depend on the oracle moving. CF is the V4 collateral factor.
let v4Wst = HealthLeg(symbol: "wstETH", amount: d("59.514538653760078522"),
                      priceUSD: d("2022.44162121"), liquidationThreshold: d("0.82"))
let v4Btc = HealthLeg(symbol: "cbBTC", amount: d("2.49450473"),
                      priceUSD: d("49040.13206106"), liquidationThreshold: d("0.85"))
let v4Usdt = HealthLeg(symbol: "USDT", amount: d("105507.088316"), priceUSD: d("0.99872598"))
let v4HF = LoanMath.healthFactor(collateral: [v4Wst, v4Btc], debt: [v4Usdt])
near(v4HF, d("1.9234613"), tol: d("0.0001"), message: "V4 health factor from effective collateral factors")
if case let .price(p, _, drop) = LoanMath.liquidationPrice(of: 0, collateral: [v4Wst, v4Btc], debt: [v4Usdt]) {
    near(p, d("28.5123"), tol: d("0.01"), message: "V4 wstETH liquidation price")
    check(drop > d("0.98"), "V4 wstETH drop is large because cbBTC covers most of the debt")
} else { check(false, "V4 wstETH liquidation price missing") }
if case let .price(p, _, drop) = LoanMath.liquidationPrice(of: 1, collateral: [v4Wst, v4Btc], debt: [v4Usdt]) {
    near(p, d("3147.45"), tol: d("0.1"), message: "V4 cbBTC liquidation price")
    check(drop > d("0.93"), "V4 cbBTC drop is large because wstETH covers most of the debt")
} else { check(false, "V4 cbBTC liquidation price missing") }
check(LoanProtocolSupport.supportsHealthCard("Aave V4"), "V4 report uses the health card")
let v4Report = LoanHealthReport(
    id: "Aave V4 Ethereum, Main, 0x94e7 · 0xabc",
    name: "Aave V4, Main",
    status: .read(reported: d("1.9235"), collateral: [v4Wst, v4Btc], debt: [v4Usdt],
                  legsComplete: true, fromAPI: false),
    updatedAt: Date(), protocolName: "Aave V4", fullyRead: true)
check(v4Report.state == .hasDebt, "V4 debt is a health card")
check(v4Report.snapshotLoan?.name == "Aave V4, Main", "widget label is Aave V4, Main")
near(v4Report.healthAfterDrop(0), d("1.9235"), tol: d("0.001"), message: "V4 what-if calibrates to reported HF")
check(v4Report.band == .caution, "HF 1.92 is the watch band")
check(HealthBand(healthFactor: d("1.92")).statusLabel == "Watch", "HF 1.92 is labeled Watch")
check(HealthGaugeScale.progress(d("3.31")) < HealthGaugeScale.progress(d("4.41")),
      "gauge scale separates 3.31 from 4.41")
check(HealthGaugeScale.progress(d("5.4")) == HealthGaugeScale.progress(5), "health above 5 stays at the cap")
check(LoanHealthText.bufferBadge(d("0.693"), beforeDrop: true) == "69% buffer after the drop",
      "what-if buffer shows the value left after the drop")
near(LoanHealthText.bufferAfterDrop(d("0.77"), drop: d("0.25")), d("0.6933"), tol: d("0.001"),
     message: "buffer left after a 25 percent drop")
check(LoanHealthText.targetAlreadyMet(repay: 0, add: 0, target: 2) == "Health is already at 2.0 or higher",
      "repay and add collateral collapse to one line")
let metLine = LoanHealthText.targetSectionLine(
    repay: 0, add: 0, withdraw: 34756, target: 2, locale: Locale(identifier: "en_US"))
check(metLine == "Health is already at 2.0 or higher. Withdraw up to $34,756 and stay at 2.0",
      "target section collapses the already line and withdraw into one line")
let hiddenMet = LoanHealthText.targetSectionLine(
    repay: 0, add: 0, withdraw: 34756, target: 2, locale: Locale(identifier: "en_US"), privacyHidden: true)
check(hiddenMet?.contains("$34,756") == false, "hidden target line drops the withdraw amount")
check(LoanHealthText.targetSectionLine(repay: 100, add: 0, withdraw: 10, target: 2) == nil,
      "target section stays split until the target is met")
check(HealthBand(healthFactor: d("2.01")).statusLabel == "Comfortable", "above 2 is Comfortable")
check(HealthBand(healthFactor: d("1.49")).statusLabel == "At risk", "below 1.5 is At risk")
check(LoanHealthText.combinedLiquidationLine(d("0.48")) == "Liquidation if all collateral falls 48%",
      "combined liquidation headline")

// MARK: Borrow rates and net carry
near(LoanRateMath.apy(fromAPR: d("0.041738")), d("0.04262"), tol: d("0.00002"),
     message: "4.1738 percent APR compounds to about 4.26 percent APY")
near(LoanRateMath.effectiveBorrowAPY(base: d("0.0417"), riskPremiumBPS: 0), d("0.0417"),
     message: "zero risk premium leaves the base rate")
near(LoanRateMath.effectiveBorrowAPY(base: d("0.05"), riskPremiumBPS: 5000), d("0.075"),
     message: "50 percent risk premium raises a 5 percent base to 7.5 percent")
near(LoanRateMath.supplyAPY(drawnRate: d("0.04"), utilization: d("0.8"), liquidityFeeBPS: 1000), d("0.0288"),
     message: "supply APY is drawn rate times utilization after the fee")
let rateCollateral = [
    HealthLeg(symbol: "wstETH", amount: 10, priceUSD: 2000, liquidationThreshold: d("0.82"), supplyAPY: d("0.001")),
    HealthLeg(symbol: "cbBTC", amount: 1, priceUSD: 20000, liquidationThreshold: d("0.85"), supplyAPY: d("0.002")),
]
let rateDebt = [
    HealthLeg(symbol: "USDT", amount: 10000, priceUSD: 1, borrowAPY: d("0.0426"), baseBorrowAPY: d("0.0417")),
]
guard let rates = LoanRateMath.summary(collateral: rateCollateral, debt: rateDebt, stakingAPR: d("0.024")) else {
    check(false, "rate summary missing")
    exit(1)
}
near(rates.borrowAPY, d("0.0426"), message: "borrow APY")
near(rates.annualDebtCostUSD, 426, message: "yearly debt cost")
// Collateral 40,000. Supply yield 10*2000*0.001 + 20000*0.002 = 60.
// Staking 20,000 * 0.024 = 480. Borrow cost 426.
near(rates.earnAPY, d("0.0135"), message: "earn APY includes staking on the wstETH share")
near(rates.netCarryAPY, d("0.00285"), message: "net carry is staking plus supply minus borrow, over collateral")
near(rates.netAPY, (d("60") - d("426")) / d("30000"), tol: d("0.0001"), message: "Aave net APY is on equity")
check(LoanHealthText.ratePercent(d("0.0426")) == "4.26%", "rate percent copy")
check(!LoanHealthText.combinedLiquidationLine(d("0.48")).contains("\u{2014}"), "liquidation copy has no em dash")

// MARK: wstETH staking rewards
near(WstETHMath.earnedETH(amount: d("59.514538653760078522"), startRate: d("1.250597899917282"), currentRate: d("1.2535536417935347")),
     d("0.1759"), tol: d("0.001"), message: "wstETH rewards from fixture rates")
near(WstETHMath.earnedETH(amount: 10, startRate: d("1.25"), currentRate: d("1.25")), 0, message: "flat rate earns nothing")
check(WstETHMath.earnedETH(amount: 10, startRate: 0, currentRate: d("1.25")) == nil, "missing start rate earns nothing usable")
near(WstETHMath.earnedUSD(earnedETH: d("0.42"), ethPriceUSD: 3200), 1344, message: "rewards USD")
let rewardLine = WstETHMath.line(earnedETH: d("0.42"), earnedUSD: 680, aprPercent: d("2.9"), sinceTracking: false)
check(rewardLine.contains("0.42") && rewardLine.contains("2.9% APR") && !rewardLine.contains("\u{2014}"), "reward line copy")
let tracked = WstETHMath.line(earnedETH: d("0.01"), earnedUSD: 32, aprPercent: d("2.4"), sinceTracking: true)
check(tracked.contains("since Argus started tracking"), "first-seen baseline is labeled")
check(WstETHMath.line(earnedETH: 1, earnedUSD: 1, aprPercent: 2, sinceTracking: false, privacyHidden: true) == "wstETH rewards hidden",
      "privacy hides reward line")
let day1 = Date(timeIntervalSince1970: 1_700_000_000)
let day2 = Date(timeIntervalSince1970: 1_700_086_400)
let lots = WstETHRewards.amounts(in: [
    (account: "Wallet", asset: "WSTETH", quantity: 10, liability: false, date: day1),
    (account: "Wallet", asset: "WSTETH", quantity: 5, liability: false, date: day2),
])
check(lots.count == 2, "later wstETH buys stay separate lots")
check(lots[0].acquired == day1 && lots[0].amount == 10, "first lot keeps its own date")
check(lots[1].acquired == day2 && lots[1].amount == 5, "later lot is not given the first baseline")
let afterSale = WstETHRewards.amounts(in: [
    (account: "Wallet", asset: "WSTETH", quantity: 10, liability: false, date: day1),
    (account: "Wallet", asset: "WSTETH", quantity: 5, liability: false, date: day2),
    (account: "Wallet", asset: "WSTETH", quantity: -4, liability: false, date: day2.addingTimeInterval(60)),
])
check(afterSale.count == 2 && afterSale[0].amount == 6 && afterSale[1].amount == 5,
      "a sale consumes the oldest wstETH lot first")
check(WstETHRewards.blockAtOrBefore(target: 110, firstAtOrAfter: 8, timestamp: 112) == 7,
      "historical rate uses the block at or before acquisition")
check(WstETHRewards.blockAtOrBefore(target: 112, firstAtOrAfter: 8, timestamp: 112) == 8,
      "a block stamped at the acquisition time is kept")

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
