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
