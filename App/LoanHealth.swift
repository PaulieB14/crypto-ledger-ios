import Foundation

// Health factor and liquidation math for one Aave-style loan.
//
// Pure Foundation so the app, the widget extension and the SwiftPM test in
// Tests/LoanHealth all compile the same file. Every function returns nil (or
// `.unknown`) when an input is missing. A health number that only looks safe
// because a price or threshold was not read is worse than no number, which is
// the same rule the Aave reader follows for a failed read.

/// One side of a loan, valued for health math.
struct HealthLeg: Codable, Hashable, Sendable {
    var symbol: String
    var amount: Decimal
    /// Oracle price in USD. Nil means "not read", never zero.
    var priceUSD: Decimal?
    /// Liquidation threshold as a fraction (0.83 for 83%). Collateral only.
    var liquidationThreshold: Decimal?
    /// False when the user switched "use as collateral" off for this supply.
    /// Such a supply still belongs to the user but does not protect the loan.
    var usedAsCollateral: Bool = true

    /// Supply APY as a fraction (0.013 for 1.3%). Collateral only.
    var supplyAPY: Decimal? = nil
    /// Borrow APY as a fraction. For Aave V4 this is the user's effective
    /// rate, base drawn rate times one plus the risk premium.
    var borrowAPY: Decimal? = nil
    /// Base borrow APY before the V4 risk premium. Nil when it matches
    /// `borrowAPY` or the protocol has no separate base rate.
    var baseBorrowAPY: Decimal? = nil

    init(symbol: String, amount: Decimal, priceUSD: Decimal?,
         liquidationThreshold: Decimal? = nil, usedAsCollateral: Bool = true,
         supplyAPY: Decimal? = nil, borrowAPY: Decimal? = nil, baseBorrowAPY: Decimal? = nil) {
        self.symbol = symbol
        self.amount = amount
        self.priceUSD = priceUSD
        self.liquidationThreshold = liquidationThreshold
        self.usedAsCollateral = usedAsCollateral
        self.supplyAPY = supplyAPY
        self.borrowAPY = borrowAPY
        self.baseBorrowAPY = baseBorrowAPY
    }
}

/// Color band for a health factor.
///
/// Thresholds, used by the gauge, the label, and the alerts:
/// - safe: health factor above 2.0, green, "Comfortable"
/// - caution: 1.5 up to and including 2.0, amber, "Watch"
/// - danger: below 1.5, red, "At risk"
///
/// A health factor of 1.92 is Watch, not an emergency. Liquidation is at 1.0.
enum HealthBand: String, Codable, Sendable {
    case safe      // above 2
    case caution   // 1.5 to 2
    case danger    // below 1.5
    case unknown

    init(healthFactor: Decimal?) {
        guard let hf = healthFactor else { self = .unknown; return }
        if hf > 2 { self = .safe }
        else if hf >= Decimal(string: "1.5")! { self = .caution }
        else { self = .danger }
    }

    /// Short status next to the health factor. Kept in this file so the
    /// card, the tests, and the docs name the same bands.
    var statusLabel: String {
        switch self {
        case .safe: "Comfortable"
        case .caution: "Watch"
        case .danger: "At risk"
        case .unknown: "Unknown"
        }
    }
}

/// Gauge scale. Health 1.0 is the empty end of the arc and 5.0 is full.
/// Values above 5 stay full, with a cap mark, so 3.31 and 4.41 no longer
/// draw the same arc. Ticks sit at the band thresholds 1.5 and 2.0.
enum HealthGaugeScale {
    static let floor = Decimal(1)
    static let cap = Decimal(5)

    static func progress(_ healthFactor: Decimal?) -> Double {
        guard let healthFactor, healthFactor > 0 else { return 0 }
        let clamped = min(max(healthFactor, floor), cap)
        let span = cap - floor
        return NSDecimalNumber(decimal: (clamped - floor) / span).doubleValue
    }

    static func tickProgress(_ healthFactor: Decimal) -> Double {
        progress(healthFactor)
    }
}

/// Where a collateral asset's price would trigger liquidation.
enum LiquidationPrice: Equatable, Sendable {
    /// Liquidates when the price reaches `price`, a fall of `dropFraction`
    /// (0.42 for 42%) from `current`. A fraction at or below zero means the
    /// loan is already liquidatable at today's price.
    case price(price: Decimal, current: Decimal, dropFraction: Decimal)
    /// A stablecoin. Its price is not expected to move, so none is shown.
    case stable
    /// The other collateral alone covers the debt, so no price of this asset
    /// can liquidate the loan while the others hold.
    case notReachable
    /// A price or threshold is missing.
    case unknown
}

enum LoanMath {

    /// Symbols treated as dollar-pegged. Their price is held constant in the
    /// what-if math and no liquidation price is shown for them.
    static let stablecoins: Set<String> = [
        "USDC", "USDC.E", "USDBC", "USDT", "USDT0", "DAI", "XDAI", "WXDAI", "USDS",
        "GHO", "PYUSD", "FRAX", "LUSD", "USDE", "SUSDE", "RLUSD", "CRVUSD", "USDP",
        "TUSD", "FDUSD", "EUSD", "USD0", "BOLD", "MAI", "USDA",
    ]

    static func isStable(_ symbol: String) -> Bool {
        stablecoins.contains(symbol.uppercased())
    }

    /// Sum of collateral value weighted by liquidation threshold, with every
    /// non-stable price scaled by `scale` (1 means today).
    static func weightedCollateral(_ legs: [HealthLeg], scale: Decimal = 1, calibration: Decimal = 1) -> Decimal? {
        var total: Decimal = 0
        for leg in legs where leg.usedAsCollateral && leg.amount > 0 {
            guard let price = leg.priceUSD, let lt = leg.liquidationThreshold else { return nil }
            let p = isStable(leg.symbol) ? price : price * scale
            total += leg.amount * p * lt * calibration
        }
        return total
    }

    static func debtValue(_ legs: [HealthLeg], scale: Decimal = 1) -> Decimal? {
        var total: Decimal = 0
        for leg in legs where leg.amount > 0 {
            guard let price = leg.priceUSD else { return nil }
            total += leg.amount * (isStable(leg.symbol) ? price : price * scale)
        }
        return total
    }

    /// Health factor from legs alone. Nil when there is no debt (nothing to
    /// liquidate) or an input is missing.
    static func healthFactor(collateral: [HealthLeg], debt: [HealthLeg], calibration: Decimal = 1) -> Decimal? {
        guard let w = weightedCollateral(collateral, calibration: calibration),
              let d = debtValue(debt), d > 0 else { return nil }
        return w / d
    }

    /// The factor that makes the leg math agree with the health factor the
    /// protocol reported. Aave's E-Mode and isolation rules change effective
    /// thresholds per user, so the protocol's own number is the truth and the
    /// per-asset thresholds are scaled to match it. Nil when the two are too
    /// far apart to trust (more than 2x either way) or an input is missing.
    static func calibration(reported: Decimal?, collateral: [HealthLeg], debt: [HealthLeg]) -> Decimal? {
        guard let reported, reported > 0,
              let computed = healthFactor(collateral: collateral, debt: debt), computed > 0 else { return nil }
        let k = reported / computed
        guard k >= Decimal(string: "0.5")!, k <= 2 else { return nil }
        return k
    }

    /// Price of `collateral[index]` at which health reaches 1, holding every
    /// other price where it is today. Debt in the same asset moves with it.
    static func liquidationPrice(of index: Int, collateral: [HealthLeg], debt: [HealthLeg],
                                 calibration: Decimal = 1) -> LiquidationPrice {
        guard collateral.indices.contains(index) else { return .unknown }
        let target = collateral[index]
        if isStable(target.symbol) { return .stable }
        guard let current = target.priceUSD, current > 0,
              let lt = target.liquidationThreshold, target.usedAsCollateral, target.amount > 0 else { return .unknown }
        guard debtValue(debt) != nil else { return .unknown }

        var otherCollateral: Decimal = 0
        for (i, leg) in collateral.enumerated() where i != index && leg.usedAsCollateral && leg.amount > 0 {
            guard let p = leg.priceUSD, let l = leg.liquidationThreshold else { return .unknown }
            otherCollateral += leg.amount * p * l * calibration
        }
        var otherDebt: Decimal = 0
        var sameAssetDebt: Decimal = 0
        for leg in debt where leg.amount > 0 {
            if leg.symbol.uppercased() == target.symbol.uppercased() {
                sameAssetDebt += leg.amount
            } else if let p = leg.priceUSD {
                otherDebt += leg.amount * p
            } else {
                return .unknown
            }
        }
        // target.amount * p * lt * k + otherCollateral = otherDebt + sameAssetDebt * p
        let slope = target.amount * lt * calibration - sameAssetDebt
        let gap = otherDebt - otherCollateral
        guard slope > 0, gap > 0 else { return .notReachable }
        let price = gap / slope
        return .price(price: price, current: current, dropFraction: 1 - price / current)
    }

    /// Health factor if every non-stable price fell by `drop` (0.3 for 30%).
    static func healthAfterDrop(_ drop: Decimal, collateral: [HealthLeg], debt: [HealthLeg],
                                calibration: Decimal = 1) -> Decimal? {
        let scale = 1 - min(max(drop, 0), 1)
        guard let w = weightedCollateral(collateral, scale: scale, calibration: calibration),
              let d = debtValue(debt, scale: scale), d > 0 else { return nil }
        return w / d
    }

    /// Dollars of debt to repay so health reaches `target`, at today's prices.
    /// Zero when health is already at or above it. Nil when an input is missing.
    static func repayToReach(_ target: Decimal, collateral: [HealthLeg], debt: [HealthLeg],
                             calibration: Decimal = 1) -> Decimal? {
        guard target > 0,
              let w = weightedCollateral(collateral, calibration: calibration),
              let d = debtValue(debt), d > 0 else { return nil }
        let needed = d - w / target
        return needed > 0 ? needed : 0
    }

    /// Unweighted USD of collateral that currently protects the loan.
    static func collateralValue(_ legs: [HealthLeg]) -> Decimal? {
        var total: Decimal = 0
        for leg in legs where leg.usedAsCollateral && leg.amount > 0 {
            guard let price = leg.priceUSD else { return nil }
            total += leg.amount * price
        }
        return total
    }

    /// Extra USD of collateral, added in the same mix as today's collateral,
    /// to lift health to `target`. Zero when health is already there.
    static func collateralToAdd(target: Decimal, collateral: [HealthLeg], debt: [HealthLeg],
                                calibration: Decimal = 1) -> Decimal? {
        guard target > 0,
              let w = weightedCollateral(collateral, calibration: calibration), w > 0,
              let d = debtValue(debt), d > 0,
              let c = collateralValue(collateral), c > 0 else { return nil }
        let neededWeighted = target * d - w
        guard neededWeighted > 0 else { return 0 }
        return neededWeighted * c / w
    }

    /// USD of collateral that can come out, in today's mix, while health stays
    /// at or above `target`. Zero when health is already at or below it.
    static func withdrawableUSD(target: Decimal, collateral: [HealthLeg], debt: [HealthLeg],
                                calibration: Decimal = 1) -> Decimal? {
        guard target > 0,
              let w = weightedCollateral(collateral, calibration: calibration), w > 0,
              let d = debtValue(debt), d > 0,
              let c = collateralValue(collateral), c > 0 else { return nil }
        let spareWeighted = w - target * d
        guard spareWeighted > 0 else { return 0 }
        let usd = spareWeighted * c / w
        return min(usd, c)
    }

    /// Smallest uniform drop in non-stable prices that brings health to 1.0.
    /// Zero when the loan is already at or below 1. Nil when even a full drop
    /// cannot liquidate it, or an input is missing.
    static func liquidationBuffer(collateral: [HealthLeg], debt: [HealthLeg],
                                  calibration: Decimal = 1) -> Decimal? {
        guard let now = healthAfterDrop(0, collateral: collateral, debt: debt, calibration: calibration) else {
            return nil
        }
        if now <= 1 { return 0 }
        guard let full = healthAfterDrop(1, collateral: collateral, debt: debt, calibration: calibration) else {
            return nil
        }
        if full > 1 { return nil }
        var low: Decimal = 0
        var high: Decimal = 1
        for _ in 0..<24 {
            let mid = (low + high) / 2
            guard let hf = healthAfterDrop(mid, collateral: collateral, debt: debt, calibration: calibration) else {
                return nil
            }
            if hf > 1 { low = mid } else { high = mid }
        }
        return high
    }
}

// MARK: - Copy

enum LoanHealthText {

    static func healthNumber(_ hf: Decimal?) -> String {
        guard let hf else { return "unknown" }
        if hf >= 100 { return "100+" }
        return hf.formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "en_US_POSIX")))
    }

    /// Placeholder used when Hide balances is on. Kept here so this file stays
    /// compilable without PrivacyMode (widget and SwiftPM checks).
    static let hiddenFigure = "••••"

    static func dollars(_ value: Decimal, locale: Locale = .current, privacyHidden: Bool = false) -> String {
        if privacyHidden { return hiddenFigure }
        let digits = value >= 100 ? 0 : 2
        return value.formatted(.currency(code: "USD").precision(.fractionLength(digits)).locale(locale))
    }

    static func percent(_ fraction: Decimal) -> String {
        let pct = NSDecimalNumber(decimal: fraction * 100).doubleValue
        return "\(Int(pct.rounded()))%"
    }

    /// Headline when every collateral price can fall together.
    /// "Liquidation if all collateral falls 48%".
    static func combinedLiquidationLine(_ buffer: Decimal?) -> String {
        guard let buffer else { return "Liquidation drop unknown" }
        if buffer <= 0 { return "At liquidation at today's prices" }
        return "Liquidation if all collateral falls \(percent(buffer))"
    }

    /// "ETH liquidates at $1,840 (42% below now)".
    static func liquidationLine(
        symbol: String,
        _ value: LiquidationPrice,
        locale: Locale = .current,
        privacyHidden: Bool = false
    ) -> String {
        switch value {
        case let .price(price, _, drop):
            if drop <= 0 {
                return "\(symbol) is at or below its liquidation price (\(dollars(price, locale: locale, privacyHidden: privacyHidden)))"
            }
            return "\(symbol) liquidates at \(dollars(price, locale: locale, privacyHidden: privacyHidden)) (\(percent(drop)) below now)"
        case .stable:
            return "\(symbol) is a stablecoin, no liquidation price shown"
        case .notReachable:
            return "\(symbol) alone cannot trigger liquidation while other prices hold"
        case .unknown:
            return "\(symbol) liquidation price unknown"
        }
    }

    /// "Aave Arbitrum: $1,240 supplied, no debt".
    static func supplyOnlyLine(
        name: String,
        suppliedUSD: Decimal,
        locale: Locale = .current,
        privacyHidden: Bool = false
    ) -> String {
        "\(name): \(dollars(suppliedUSD, locale: locale, privacyHidden: privacyHidden)) supplied, no debt"
    }

    /// Plain words for an unknown state. Never says "no debt".
    static func unknownLine(_ reason: LoanState.Reason?) -> String {
        switch reason {
        case .partialRead: "Only part of this loan could be read, so its state is unknown."
        case .noCollateral: "This loan shows debt with no collateral behind it, so its health is unknown."
        case .noHealthFactor: "The protocol gave no usable health factor, so health is unknown."
        case .unpriced: "A price is missing for this loan, so its health is unknown."
        case .readFailed, .none: "The last read of this loan failed, so its health is unknown."
        }
    }

    /// "Repay $4,210 to get back to 2.0".
    static func repayLine(
        _ amount: Decimal?,
        target: Decimal = 2,
        locale: Locale = .current,
        privacyHidden: Bool = false
    ) -> String {
        let t = healthNumber(target).replacingOccurrences(of: ".00", with: ".0")
        guard let amount else { return "Repay amount unknown" }
        if amount <= 0 { return "Health is already at \(t) or higher" }
        return "Repay \(dollars(amount, locale: locale, privacyHidden: privacyHidden)) to get back to \(t)"
    }

    static func addCollateralLine(
        _ amount: Decimal?,
        target: Decimal,
        locale: Locale = .current,
        privacyHidden: Bool = false
    ) -> String {
        let t = healthNumber(target).replacingOccurrences(of: ".00", with: ".0")
        guard let amount else { return "Add collateral amount unknown" }
        if amount <= 0 { return "Health is already at \(t) or higher" }
        return "Add \(dollars(amount, locale: locale, privacyHidden: privacyHidden)) of collateral to reach \(t)"
    }

    static func withdrawLine(
        _ amount: Decimal?,
        target: Decimal,
        locale: Locale = .current,
        privacyHidden: Bool = false
    ) -> String {
        let t = healthNumber(target).replacingOccurrences(of: ".00", with: ".0")
        guard let amount else { return "Withdraw amount unknown" }
        if amount <= 0 { return "Nothing can come out while staying at \(t)" }
        return "Withdraw up to \(dollars(amount, locale: locale, privacyHidden: privacyHidden)) and stay at \(t)"
    }

    static func bufferBadge(_ fraction: Decimal?, beforeDrop: Bool = false) -> String {
        guard let fraction else { return "Buffer unknown" }
        if fraction <= 0 { return beforeDrop ? "At liquidation after the drop" : "At liquidation" }
        let base = "\(percent(fraction)) buffer"
        return beforeDrop ? "\(base) after the drop" : base
    }

    /// Buffer left after a uniform price drop. The stored buffer is the drop
    /// from today's prices that reaches liquidation, so a drop already taken
    /// leaves `(buffer - drop) / (1 - drop)` of the new prices.
    static func bufferAfterDrop(_ buffer: Decimal?, drop: Decimal) -> Decimal? {
        guard let buffer else { return nil }
        guard drop > 0 else { return buffer }
        if drop >= buffer { return 0 }
        let remain = 1 - drop
        guard remain > 0 else { return 0 }
        return (buffer - drop) / remain
    }

    /// One line when both repay and add-collateral are already satisfied.
    static func targetAlreadyMet(repay: Decimal?, add: Decimal?, target: Decimal) -> String? {
        guard let repay, let add, repay <= 0, add <= 0 else { return nil }
        let t = healthNumber(target).replacingOccurrences(of: ".00", with: ".0")
        return "Health is already at \(t) or higher"
    }

    /// One line for the target section when health is already at the target.
    /// Withdraw stays on that same line so the card does not stack two notes.
    static func targetSectionLine(
        repay: Decimal?,
        add: Decimal?,
        withdraw: Decimal?,
        target: Decimal,
        locale: Locale = .current,
        privacyHidden: Bool = false
    ) -> String? {
        guard let met = targetAlreadyMet(repay: repay, add: add, target: target) else { return nil }
        guard let withdraw, withdraw > 0 else { return met }
        let t = healthNumber(target).replacingOccurrences(of: ".00", with: ".0")
        let amount = dollars(withdraw, locale: locale, privacyHidden: privacyHidden)
        return "\(met). Withdraw up to \(amount) and stay at \(t)"
    }

    /// "4.26%" from a fraction. Rates stay visible in Privacy Mode.
    static func ratePercent(_ fraction: Decimal) -> String {
        let pct = NSDecimalNumber(decimal: fraction * 100).doubleValue
        let digits = abs(pct) >= 10 ? 1 : 2
        return pct.formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "en_US_POSIX"))) + "%"
    }

    static func signedRatePercent(_ fraction: Decimal) -> String {
        let sign = fraction > 0 ? "+" : ""
        return sign + ratePercent(fraction)
    }
}

/// Borrow, supply, and net carry for one loan.
///
/// Rates are fractions (0.0426 = 4.26%). Dollar figures are annual.
/// Aave's V4 `netApy` is the supply yield minus the borrow cost, divided by
/// net equity (collateral minus debt). Net carry adds wstETH staking yield
/// on top of that same cash flow, still divided by collateral, so a loan
/// can be checked against whether the collateral pays for the debt.
struct LoanRateSummary: Equatable, Sendable {
    var borrowAPY: Decimal?
    var supplyAPY: Decimal?
    /// Supply yield plus wstETH staking, as a fraction of collateral.
    var earnAPY: Decimal?
    /// Aave-style net APY on equity, without staking.
    var netAPY: Decimal?
    /// Staking plus supply versus borrow, as a fraction of collateral.
    var netCarryAPY: Decimal?
    var annualDebtCostUSD: Decimal?
    var annualSupplyYieldUSD: Decimal?
    var annualStakingYieldUSD: Decimal?
    var includesStaking: Bool
}

enum LoanRateMath {
    static let ray = Decimal(string: "1000000000000000000000000000")!

    /// Ray (1e27) rate to a fraction.
    static func fractionFromRay(_ rayRate: Decimal) -> Decimal {
        rayRate / ray
    }

    /// Aave quotes the ray rate as an APR. The figure people see is the
    /// compounded APY: (1 + apr / secondsPerYear) ^ secondsPerYear - 1.
    static func apy(fromAPR apr: Decimal) -> Decimal {
        guard apr > 0 else { return 0 }
        let seconds = 31_536_000.0
        let rate = (apr as NSDecimalNumber).doubleValue
        let compounded = pow(1 + rate / seconds, seconds) - 1
        return Decimal(compounded)
    }

    /// V4 effective borrow rate: base drawn rate times (1 + risk premium).
    /// `riskPremiumBPS` is the spoke's `getUserAccountData` word, in BPS.
    static func effectiveBorrowAPY(base: Decimal, riskPremiumBPS: Decimal) -> Decimal {
        base * (1 + riskPremiumBPS / 10_000)
    }

    /// Hub supply rate from drawn rate, utilization, and the liquidity fee.
    static func supplyAPY(drawnRate: Decimal, utilization: Decimal, liquidityFeeBPS: Decimal) -> Decimal {
        let fee = min(max(liquidityFeeBPS / 10_000, 0), 1)
        let util = min(max(utilization, 0), 1)
        return drawnRate * util * (1 - fee)
    }

    static func utilization(liquidity: Decimal, drawn: Decimal, swept: Decimal) -> Decimal? {
        let total = liquidity + drawn + swept
        guard total > 0 else { return nil }
        return drawn / total
    }

    static func usd(_ leg: HealthLeg) -> Decimal? {
        guard let price = leg.priceUSD, price > 0, leg.amount > 0 else { return nil }
        return leg.amount * price
    }

    static func summary(
        collateral: [HealthLeg],
        debt: [HealthLeg],
        stakingAPR: Decimal? = nil,
        stakingSymbol: String = "wstETH"
    ) -> LoanRateSummary? {
        var supplyYield: Decimal = 0
        var collateralUSD: Decimal = 0
        var supplyCovered = false
        var stakingUSD: Decimal = 0
        for leg in collateral where leg.amount > 0 && leg.usedAsCollateral {
            guard let value = usd(leg) else { continue }
            collateralUSD += value
            if leg.symbol.caseInsensitiveCompare(stakingSymbol) == .orderedSame {
                stakingUSD += value
            }
            if let apy = leg.supplyAPY {
                supplyYield += value * apy
                supplyCovered = true
            }
        }

        var borrowCost: Decimal = 0
        var debtUSD: Decimal = 0
        var borrowCovered = false
        for leg in debt where leg.amount > 0 {
            guard let value = usd(leg) else { continue }
            debtUSD += value
            if let apy = leg.borrowAPY {
                borrowCost += value * apy
                borrowCovered = true
            }
        }

        guard collateralUSD > 0 || debtUSD > 0 else { return nil }
        let supplyAPY = supplyCovered && collateralUSD > 0 ? supplyYield / collateralUSD : nil
        let borrowAPY = borrowCovered && debtUSD > 0 ? borrowCost / debtUSD : nil

        var stakingYield: Decimal = 0
        var includesStaking = false
        if let stakingAPR, stakingAPR > 0, stakingUSD > 0 {
            stakingYield = stakingUSD * stakingAPR
            includesStaking = true
        }
        let earnYield = (supplyCovered ? supplyYield : 0) + stakingYield
        let earnAPY: Decimal? = (supplyCovered || includesStaking) && collateralUSD > 0
            ? earnYield / collateralUSD : nil

        let equity = collateralUSD - debtUSD
        let netAPY: Decimal? = supplyCovered && borrowCovered && equity > 0
            ? (supplyYield - borrowCost) / equity : nil
        let netCarry: Decimal? = (supplyCovered || includesStaking) && borrowCovered && collateralUSD > 0
            ? (earnYield - borrowCost) / collateralUSD : nil

        return LoanRateSummary(
            borrowAPY: borrowAPY,
            supplyAPY: supplyAPY,
            earnAPY: earnAPY,
            netAPY: netAPY,
            netCarryAPY: includesStaking ? netCarry : netAPY,
            annualDebtCostUSD: borrowCovered ? borrowCost : nil,
            annualSupplyYieldUSD: supplyCovered ? supplyYield : nil,
            annualStakingYieldUSD: includesStaking ? stakingYield : nil,
            includesStaking: includesStaking
        )
    }
}

// MARK: - Shared with the widget

/// What the widget shows. Written by the app to the shared App Group after
/// each refresh; read by the widget extension.
///
/// `loans` holds only positions that matter to a health number: loans with
/// debt, and loans whose state is unknown. A supply-only position has no
/// health factor and is counted in `supplyOnly` instead, so it can neither
/// lower the lowest value nor make the widget look like it has loans to watch.
struct LoanHealthSnapshot: Codable, Equatable, Sendable {
    struct Loan: Codable, Equatable, Sendable {
        var name: String
        /// Nil when the read is unknown.
        var healthFactor: Decimal?
        var known: Bool
    }
    var loans: [Loan]
    var updatedAt: Date
    /// Supply-only positions seen. Optional so older saved snapshots decode.
    var supplyOnly: Int? = nil
    /// Portfolio net worth for the medium widget. Optional so older snapshots decode.
    var netWorthUSD: Decimal? = nil
    /// When true, the widget redacts dollar amounts.
    var privacyHidden: Bool? = nil

    /// Lowest known health factor across loans with debt.
    var lowest: Decimal? {
        loans.compactMap { $0.known ? $0.healthFactor : nil }.min()
    }
    var unknownCount: Int { loans.filter { !$0.known }.count }

    static let appGroup = "group.com.paulbarba.cryptoledger"
    private static let key = "argus.loanHealth.snapshot"

    static func load(defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) -> LoanHealthSnapshot? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(LoanHealthSnapshot.self, from: data)
    }

    func save(defaults: UserDefaults? = UserDefaults(suiteName: LoanHealthSnapshot.appGroup)) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults?.set(data, forKey: Self.key)
    }
}

// MARK: - Loan state (shared by every lending protocol)

/// What the app should show for one lending position. Aave and Spark feed this
/// today. Morpho, Fluid and Compound plug in by producing `LoanFacts` from
/// their position and being listed in `LoanProtocolSupport`.
enum LoanState: Equatable, Sendable {
    /// Debt is open. Full health card.
    case hasDebt
    /// Collateral supplied, no debt. A compact row with the supplied value.
    case supplyOnly(suppliedUSD: Decimal)
    /// Nothing worth a row: no legs, or dust.
    case hidden
    /// The read failed, was partial, or the numbers cannot be trusted. Never
    /// rendered as "no debt" or as a safe health factor.
    case unknown(Reason)

    enum Reason: String, Equatable, Sendable {
        case readFailed
        case partialRead
        case noCollateral    // debt with nothing backing it: bad data
        case noHealthFactor  // debt, but the protocol gave no usable health factor
        case unpriced        // a value that decides the state could not be priced
    }
}

/// Protocol-agnostic input to `LoanClassifier`.
struct LoanFacts: Sendable {
    var protocolName: String
    /// False when the market did not answer.
    var readOK: Bool
    /// True only when every reserve answered.
    var fullyRead: Bool
    var collateral: [HealthLeg]
    var debt: [HealthLeg]
    /// The protocol's own health factor.
    var reportedHealth: Decimal?
    /// Protocol totals, used only when a leg has no price.
    var collateralUSD: Decimal?
    var debtUSD: Decimal?
}

/// Which protocols get a health card and what-if tools. Add a name here when
/// its reader supplies a trustworthy health factor.
enum LoanProtocolSupport {
    static let healthCard: Set<String> = ["Aave", "Aave V4", "Spark"]
    static func supportsHealthCard(_ protocolName: String) -> Bool { healthCard.contains(protocolName) }
}

enum LoanClassifier {

    /// Supplied value below this is dust and gets no row.
    static let dustSupplyUSD = Decimal(1)
    /// Debt below this is dust. A sub-cent leftover is not a loan to watch.
    static let dustDebtUSD = Decimal(string: "0.01")!

    static func classify(_ f: LoanFacts) -> LoanState {
        guard f.readOK else { return .unknown(.readFailed) }

        let debtLegs = f.debt.filter { $0.amount > 0 }
        let collateralLegs = f.collateral.filter { $0.amount > 0 }

        // Value of debt: priced legs, else the protocol's total.
        var debtValue: Decimal? = debtLegs.isEmpty ? nil : LoanMath.debtValue(debtLegs)
        if debtValue == nil, let total = f.debtUSD, total > 0 { debtValue = total }
        let debtPresent = !debtLegs.isEmpty || (f.debtUSD ?? 0) > 0

        if debtPresent {
            if let v = debtValue, v < dustDebtUSD {
                // Dust debt, treated as none below.
            } else {
                // Debt we cannot value is not "safe".
                guard debtValue != nil else { return .unknown(.unpriced) }
                let backed = collateralLegs.contains { $0.usedAsCollateral } || (f.collateralUSD ?? 0) > 0
                guard backed else { return .unknown(.noCollateral) }
                guard let hf = f.reportedHealth, hf > 0 else { return .unknown(.noHealthFactor) }
                return .hasDebt
            }
        }

        // No debt. Only a complete read can say so.
        guard f.fullyRead else { return .unknown(.partialRead) }

        var supplied: Decimal = 0
        if !collateralLegs.isEmpty {
            if collateralLegs.allSatisfy({ $0.priceUSD != nil }) {
                supplied = collateralLegs.reduce(Decimal(0)) { $0 + $1.amount * ($1.priceUSD ?? 0) }
            } else if let total = f.collateralUSD, total > 0 {
                supplied = total
            } else {
                return .unknown(.unpriced)
            }
        }
        return supplied < dustSupplyUSD ? .hidden : .supplyOnly(suppliedUSD: supplied)
    }
}

// MARK: - One loan, as the health card sees it

struct LoanHealthReport: Identifiable, Hashable, Sendable {
    enum Status: Hashable, Sendable {
        /// The protocol answered. `reported` is its own health factor (nil
        /// when there is no debt). `legsComplete` is false after a partial
        /// read, when per-asset figures would be built on missing legs.
        case read(reported: Decimal?, collateral: [HealthLeg], debt: [HealthLeg], legsComplete: Bool, fromAPI: Bool)
        /// The read failed. Nothing is shown but "unknown".
        case unknown
    }

    /// The ledger account, `Aave Ethereum · 0x…`.
    var id: String
    /// `Aave Ethereum`.
    var name: String
    var status: Status
    var updatedAt: Date
    var protocolName: String = "Aave"
    /// Protocol totals, a fallback when a leg has no price.
    var collateralUSD: Decimal? = nil
    var debtUSD: Decimal? = nil
    /// True only for a complete chain read. The Aave API fallback is not one,
    /// so it can never support a "no debt" claim. (`legsComplete` inside
    /// `status` is a different question: whether per-asset math may run.)
    var fullyRead: Bool = true

    /// What to show. Everything else on the report is derived from this, so
    /// the card, the compact row and the widget cannot disagree.
    var state: LoanState {
        guard case let .read(reported, collateral, debt, _, _) = status else { return .unknown(.readFailed) }
        return LoanClassifier.classify(LoanFacts(
            protocolName: protocolName, readOK: true, fullyRead: fullyRead,
            collateral: collateral, debt: debt, reportedHealth: reported,
            collateralUSD: collateralUSD, debtUSD: debtUSD))
    }

    /// The protocol's health factor, only for a position with debt.
    var healthFactor: Decimal? {
        guard state == .hasDebt, case let .read(reported, _, _, _, _) = status else { return nil }
        return reported
    }

    var isKnown: Bool {
        if case .unknown = state { return false }
        return true
    }

    var hasDebt: Bool { state == .hasDebt }

    var suppliedUSD: Decimal? {
        if case let .supplyOnly(usd) = state { return usd }
        return nil
    }

    var unknownReason: LoanState.Reason? {
        if case let .unknown(reason) = state { return reason }
        return nil
    }

    var band: HealthBand { HealthBand(healthFactor: healthFactor) }

    var fromAPI: Bool {
        if case let .read(_, _, _, _, api) = status { return api }
        return false
    }

    /// Thresholds scaled to agree with the protocol's own health factor.
    /// Nil whenever per-asset math cannot be trusted.
    var calibration: Decimal? {
        guard case let .read(reported, collateral, debt, complete, _) = status, complete else { return nil }
        return LoanMath.calibration(reported: reported, collateral: collateral, debt: debt)
    }

    var collateralSymbols: [String] {
        if case let .read(_, collateral, _, _, _) = status {
            return collateral.filter { $0.amount > 0 }.map(\.symbol)
        }
        return []
    }

    /// One entry per collateral asset, `.unknown` when the math can't be trusted.
    var liquidationPrices: [(symbol: String, value: LiquidationPrice)] {
        guard case let .read(_, collateral, debt, _, _) = status else { return [] }
        let legs = collateral.filter { $0.amount > 0 }
        guard let k = calibration else {
            return legs.map { ($0.symbol, LoanMath.isStable($0.symbol) ? .stable : .unknown) }
        }
        return legs.indices.map { i in
            (legs[i].symbol, LoanMath.liquidationPrice(of: i, collateral: legs, debt: debt, calibration: k))
        }
    }

    func healthAfterDrop(_ drop: Decimal) -> Decimal? {
        guard case let .read(_, collateral, debt, _, _) = status, let k = calibration else { return nil }
        return LoanMath.healthAfterDrop(drop, collateral: collateral, debt: debt, calibration: k)
    }

    func repayToReach(_ target: Decimal) -> Decimal? {
        guard case let .read(_, collateral, debt, _, _) = status, let k = calibration else { return nil }
        return LoanMath.repayToReach(target, collateral: collateral, debt: debt, calibration: k)
    }

    func collateralToAdd(_ target: Decimal) -> Decimal? {
        guard case let .read(_, collateral, debt, _, _) = status, let k = calibration else { return nil }
        return LoanMath.collateralToAdd(target: target, collateral: collateral, debt: debt, calibration: k)
    }

    func withdrawableUSD(_ target: Decimal) -> Decimal? {
        guard case let .read(_, collateral, debt, _, _) = status, let k = calibration else { return nil }
        return LoanMath.withdrawableUSD(target: target, collateral: collateral, debt: debt, calibration: k)
    }

    func liquidationBuffer() -> Decimal? {
        guard case let .read(_, collateral, debt, _, _) = status, let k = calibration else { return nil }
        return LoanMath.liquidationBuffer(collateral: collateral, debt: debt, calibration: k)
    }

    /// Borrow and supply rates carried on the legs. Nil when no leg has a rate.
    func rateSummary(stakingAPR: Decimal? = nil) -> LoanRateSummary? {
        guard case let .read(_, collateral, debt, _, _) = status else { return nil }
        return LoanRateMath.summary(collateral: collateral, debt: debt, stakingAPR: stakingAPR)
    }

    /// The widget's view of this loan. Nil for supply-only and hidden
    /// positions: they have no health factor to watch.
    var snapshotLoan: LoanHealthSnapshot.Loan? {
        switch state {
        case .hasDebt: .init(name: name, healthFactor: healthFactor, known: true)
        case .unknown: .init(name: name, healthFactor: nil, known: false)
        case .supplyOnly, .hidden: nil
        }
    }
}
