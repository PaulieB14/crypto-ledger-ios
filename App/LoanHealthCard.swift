import SwiftUI

extension HealthBand {
    /// Green above 2, amber from 1.5 to 2, red below 1.5.
    var color: Color {
        switch self {
        case .safe: Theme.gain
        case .caution: Color(light: 0xB26206, dark: 0xF5B13C)
        case .danger: Theme.loss
        case .unknown: Theme.inkSecondary
        }
    }

    var label: String { statusLabel }
}

/// Health factor, liquidation prices and what-if tools for one Aave or Spark loan.
struct LoanHealthCard: View {
    let report: LoanHealthReport
    var privacyHidden: Bool = false
    /// Starting what-if drop, used by the App Store demo screen.
    var initialDrop: Double = 0
    /// wstETH staking rewards line for this loan, when it holds wstETH.
    var wstethRewards: WstETHRewardSnapshot? = nil
    /// Screenshot framing: keep the gauge and the what-if slider in one view.
    var screenshotCompact: Bool = false
    /// Price drop for the what-if slider, 0 to 0.9.
    @State private var drop: Double = 0
    /// Target health factor for repay, add collateral, and withdraw.
    @State private var targetHF: Double = 2.0
    @State private var ratesExpanded = false
    @State private var liquidationExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            gaugeBlock
            if report.state == .hasDebt {
                rateStrip
            }
            switch report.state {
            case .hasDebt:
                usageBar
                if !screenshotCompact {
                    assetRows
                    if let wstethRewards {
                        rewardsLine(wstethRewards)
                    }
                    liquidationRows
                }
                whatIf
            case .unknown(let reason):
                Text(LoanHealthText.unknownLine(reason))
                    .font(.subheadline)
                    .foregroundStyle(Theme.inkSecondary)
            case .supplyOnly, .hidden:
                EmptyView()
            }
            footer
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .onAppear { if drop == 0 { drop = initialDrop } }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(report.name)
                .font(.headline)
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            if protocolBadge != report.name {
                Text(protocolBadge)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.amber.opacity(0.16), in: Capsule())
                    .foregroundStyle(Theme.amber)
                    .accessibilityLabel(protocolBadge)
            }
        }
    }

    private var protocolBadge: String {
        if report.name.hasPrefix("Aave V4") { return report.name }
        if report.protocolName == "Spark" { return "Spark" }
        if report.protocolName == "Aave" { return "Aave V3" }
        return report.protocolName
    }

    private var displayedHealth: Decimal? {
        if drop > 0, report.state == .hasDebt {
            return report.healthAfterDrop(Decimal(drop))
        }
        return report.healthFactor
    }

    private var gaugeBlock: some View {
        let health = displayedHealth
        let band = HealthBand(healthFactor: health)
        return HStack(alignment: .center, spacing: 16) {
            HealthGauge(healthFactor: health, band: band)
                .frame(width: 118, height: 118)
            VStack(alignment: .leading, spacing: 6) {
                Text(drop > 0 ? "HEALTH IF PRICES FALL" : "HEALTH FACTOR")
                    .font(.rubric(10))
                    .tracking(0.6)
                    .foregroundStyle(Theme.inkSecondary)
                Text(LoanHealthText.healthNumber(health))
                    .font(.system(size: 40, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(band.color)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text(band.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(band.color)
                if report.state == .hasDebt {
                    Text(LoanHealthText.bufferBadge(
                        LoanHealthText.bufferAfterDrop(report.liquidationBuffer(), drop: Decimal(drop)),
                        beforeDrop: drop > 0))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(report.band.color.opacity(0.14), in: Capsule())
                        .foregroundStyle(report.band.color)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(gaugeAccessibility(health: health, band: band))
    }

    private func gaugeAccessibility(health: Decimal?, band: HealthBand) -> String {
        let prefix = drop > 0 ? "Health factor after a price drop" : "Health factor"
        return "\(prefix) \(LoanHealthText.healthNumber(health)), \(band.label)"
    }

    private var usageBar: some View {
        let collateral = report.collateralUSD ?? LoanMath.collateralValue(collateralLegs) ?? 0
        let debt = report.debtUSD ?? LoanMath.debtValue(debtLegs) ?? 0
        let capacity = max(collateral, debt, 1)
        let debtShare = min(max(debt / capacity, 0), 1)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                figureColumn(title: "COLLATERAL", value: collateral)
                Spacer()
                figureColumn(title: "DEBT", value: debt, alignment: .trailing)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.hairline)
                    Capsule()
                        .fill(report.band.color)
                        .frame(width: max(8, geo.size.width * CGFloat(NSDecimalNumber(decimal: debtShare).doubleValue)))
                }
            }
            .frame(height: 8)
            Text(usageCaption(debt: debt, collateral: collateral))
                .font(.caption)
                .foregroundStyle(Theme.inkSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(privacyHidden
            ? "Collateral and debt hidden"
            : "Collateral \(LoanHealthText.dollars(collateral)), debt \(LoanHealthText.dollars(debt))")
    }

    private func figureColumn(title: String, value: Decimal, alignment: HorizontalAlignment = .leading) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(title).font(.rubric(10)).tracking(0.5).foregroundStyle(Theme.inkSecondary)
            Text(LoanHealthText.dollars(value, privacyHidden: privacyHidden))
                .font(.system(size: 18, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Theme.ink)
        }
    }

    private func usageCaption(debt: Decimal, collateral: Decimal) -> String {
        if privacyHidden { return "Borrowing against collateral" }
        guard collateral > 0 else { return "Debt against collateral" }
        let pct = (debt / collateral) * 100
        let shown = pct.formatted(.number.precision(.fractionLength(0)).locale(Locale(identifier: "en_US_POSIX")))
        return "Borrowing \(shown)% of collateral value"
    }

    private var assetRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("POSITION").font(.rubric(10)).tracking(0.5).foregroundStyle(Theme.inkSecondary)
            ForEach(Array(collateralLegs.enumerated()), id: \.offset) { _, leg in
                assetRow(leg, role: "Collateral")
            }
            ForEach(Array(debtLegs.enumerated()), id: \.offset) { _, leg in
                assetRow(leg, role: "Debt")
            }
        }
    }

    private func assetRow(_ leg: HealthLeg, role: String) -> some View {
        let qty = leg.amount.formatted(.number.precision(.significantDigits(1...6)))
        let value = leg.priceUSD.map { $0 * leg.amount }
        return HStack(spacing: 10) {
            AssetBadge(symbol: leg.symbol, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(leg.symbol).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                Text(role).font(.caption).foregroundStyle(Theme.inkSecondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(privacyHidden ? PrivacyMode.redacted : "\(qty) \(leg.symbol)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Theme.ink)
                if let value {
                    Text(LoanHealthText.dollars(value, privacyHidden: privacyHidden))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.inkSecondary)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(privacyHidden
            ? "\(role) \(leg.symbol), amount hidden"
            : "\(role) \(qty) \(leg.symbol)")
    }

    private func rewardsLine(_ snap: WstETHRewardSnapshot) -> some View {
        Text(snap.line(privacyHidden: privacyHidden))
            .font(.subheadline)
            .foregroundStyle(Theme.ink)
            .accessibilityLabel(privacyHidden ? "wstETH rewards hidden" : snap.line())
    }

    private var rateSummary: LoanRateSummary? {
        let apr = wstethRewards?.aprPercent.map { $0 / 100 }
        return report.rateSummary(stakingAPR: apr)
    }

    private var rateStrip: some View {
        let summary = rateSummary
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                ratesExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    rateChip("Borrow", summary?.borrowAPY)
                    rateChip("Earn", summary?.earnAPY ?? summary?.supplyAPY)
                    rateChip("Net", summary?.netCarryAPY ?? summary?.netAPY, signed: true)
                    Image(systemName: ratesExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.inkSecondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(rateAccessibility(summary))
            if ratesExpanded, let summary {
                rateDetails(summary)
            }
        }
    }

    private func rateChip(_ title: String, _ rate: Decimal?, signed: Bool = false) -> some View {
        let text: String
        if let rate {
            text = signed ? LoanHealthText.signedRatePercent(rate) : LoanHealthText.ratePercent(rate)
        } else {
            text = "n/a"
        }
        return VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(.rubric(9))
                .tracking(0.4)
                .foregroundStyle(Theme.inkSecondary)
            Text(text)
                .font(.figure(13, .semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.paper.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func rateAccessibility(_ summary: LoanRateSummary?) -> String {
        guard let summary else { return "Loan rates unavailable" }
        let borrow = summary.borrowAPY.map(LoanHealthText.ratePercent) ?? "unknown"
        let earn = (summary.earnAPY ?? summary.supplyAPY).map(LoanHealthText.ratePercent) ?? "unknown"
        let net = (summary.netCarryAPY ?? summary.netAPY).map(LoanHealthText.signedRatePercent) ?? "unknown"
        return "Borrow \(borrow), earn \(earn), net \(net)"
    }

    private func rateDetails(_ summary: LoanRateSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(debtLegs.enumerated()), id: \.offset) { _, leg in
                if let apy = leg.borrowAPY {
                    Text(debtRateLine(leg, apy: apy))
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink)
                }
            }
            ForEach(Array(collateralLegs.enumerated()), id: \.offset) { _, leg in
                if let apy = leg.supplyAPY {
                    Text("\(leg.symbol) supply \(LoanHealthText.ratePercent(apy))")
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink)
                }
            }
            if summary.includesStaking, let staking = wstethRewards, let apr = staking.aprPercent {
                Text("wstETH staking \(LoanHealthText.ratePercent(apr / 100))")
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink)
            }
            if let cost = summary.annualDebtCostUSD {
                Text(privacyHidden
                     ? "Yearly debt cost hidden"
                     : "Yearly debt cost about \(LoanHealthText.dollars(cost))")
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink)
            }
            if summary.includesStaking {
                Text("Net carry adds wstETH staking to supply yield, then subtracts borrow cost.")
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSecondary)
            } else if let net = summary.netAPY {
                Text("Net APY \(LoanHealthText.signedRatePercent(net)) on equity, supply yield minus borrow cost.")
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSecondary)
            }
        }
    }

    private func debtRateLine(_ leg: HealthLeg, apy: Decimal) -> String {
        let rate = LoanHealthText.ratePercent(apy)
        var line = "\(leg.symbol) \(rate) APY"
        if let base = leg.baseBorrowAPY, abs(base - apy) > Decimal(string: "0.00005")! {
            line += ", base \(LoanHealthText.ratePercent(base))"
        }
        if let value = leg.priceUSD.map({ $0 * leg.amount }) {
            let yearly = value * apy
            if privacyHidden {
                line += ", yearly cost hidden"
            } else {
                line += ", about \(LoanHealthText.dollars(yearly)) a year"
            }
        }
        return line
    }

    private var liquidationRows: some View {
        let headline = LoanHealthText.combinedLiquidationLine(report.liquidationBuffer())
        return VStack(alignment: .leading, spacing: 8) {
            Text("LIQUIDATION").font(.rubric(10)).tracking(0.5).foregroundStyle(Theme.inkSecondary)
            Text(headline)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.ink)
            Button {
                liquidationExpanded.toggle()
            } label: {
                HStack {
                    Text(liquidationExpanded ? "Hide per-asset prices" : "Per-asset prices")
                        .font(.caption.weight(.semibold))
                    Image(systemName: liquidationExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(Theme.amber)
            }
            .buttonStyle(.plain)
            if liquidationExpanded {
                ForEach(Array(report.liquidationPrices.enumerated()), id: \.offset) { _, item in
                    let line = LoanHealthText.liquidationLine(
                        symbol: item.symbol, item.value, privacyHidden: privacyHidden)
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(report.band.color)
                            .frame(width: 7, height: 7)
                            .padding(.top, 6)
                        Text(line)
                            .font(.subheadline)
                            .foregroundStyle(Theme.ink)
                    }
                    .accessibilityLabel(privacyHidden && liquidationHasPrice(item.value)
                        ? "Liquidation price hidden" : line)
                }
                Text("Each per-asset price assumes the other collateral stays where it is. When either asset alone nearly covers the debt, those prices sit far below today's price. The headline is the drop that liquidates the loan if every collateral price falls together.")
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSecondary)
            }
        }
    }

    private var whatIf: some View {
        let target = Decimal(targetHF)
        return VStack(alignment: .leading, spacing: 10) {
            Text("WHAT IF").font(.rubric(10)).tracking(0.5).foregroundStyle(Theme.inkSecondary)
            Slider(value: $drop, in: 0...0.9) {
                Text("Price drop")
            }
            .tint(Theme.amber)
            .accessibilityValue("\(Int((drop * 100).rounded())) percent drop")
            let after = report.healthAfterDrop(Decimal(drop))
            HStack(spacing: 6) {
                Text("If prices fall \(Int((drop * 100).rounded()))%")
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text(LoanHealthText.healthNumber(after))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(HealthBand(healthFactor: after).color)
            }
            if !screenshotCompact {
                Text("Stablecoins hold their price in this estimate. The gauge follows this drop.")
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSecondary)
            }

            Stepper(value: $targetHF, in: 1.1...3.0, step: 0.1) {
                LabeledContent("Target health", value: LoanHealthText.healthNumber(target))
            }
            .font(.subheadline)

            let repay = report.repayToReach(target)
            let add = report.collateralToAdd(target)
            let withdraw = report.withdrawableUSD(target)
            if let met = LoanHealthText.targetSectionLine(
                repay: repay, add: add, withdraw: withdraw, target: target,
                privacyHidden: privacyHidden
            ) {
                privateLine(
                    met,
                    visible: LoanHealthText.targetSectionLine(
                        repay: repay, add: add, withdraw: withdraw, target: target
                    ) ?? met
                )
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            } else {
                privateLine(
                    LoanHealthText.repayLine(repay, target: target, privacyHidden: privacyHidden),
                    visible: LoanHealthText.repayLine(repay, target: target)
                )
                privateLine(
                    LoanHealthText.addCollateralLine(add, target: target, privacyHidden: privacyHidden),
                    visible: LoanHealthText.addCollateralLine(add, target: target)
                )
                privateLine(
                    LoanHealthText.withdrawLine(withdraw, target: target, privacyHidden: privacyHidden),
                    visible: LoanHealthText.withdrawLine(withdraw, target: target)
                )
            }
        }
        .padding(12)
        .background(Theme.paper.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .id("whatif")
    }

    private func privateLine(_ text: String, visible: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Theme.ink)
            .accessibilityLabel(privacyHidden ? "Loan amount hidden" : visible)
    }

    private func liquidationHasPrice(_ value: LiquidationPrice) -> Bool {
        if case .price = value { return true }
        return false
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "Updated \(report.updatedAt.formatted(.relative(presentation: .named)))")
            if report.fromAPI {
                Text("From Aave's public API because the chain read failed.")
            }
        }
        .font(.caption2)
        .foregroundStyle(Theme.inkSecondary)
    }

    private var collateralLegs: [HealthLeg] {
        if case let .read(_, collateral, _, _, _) = report.status {
            return collateral.filter { $0.amount > 0 }
        }
        return []
    }

    private var debtLegs: [HealthLeg] {
        if case let .read(_, _, debt, _, _) = report.status {
            return debt.filter { $0.amount > 0 }
        }
        return []
    }
}

/// Arc gauge for a health factor. The arc runs from 1.0 to 5.0, with ticks
/// at the 1.5 and 2.0 band edges and a cap mark at 5.
private struct HealthGauge: View {
    let healthFactor: Decimal?
    let band: HealthBand

    var body: some View {
        let progress = HealthGaugeScale.progress(healthFactor)
        ZStack {
            Circle()
                .trim(from: 0.12, to: 0.88)
                .stroke(Theme.hairline, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(90))
            Circle()
                .trim(from: 0.12, to: 0.12 + 0.76 * progress)
                .stroke(band.color, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(90))
                .animation(.easeInOut(duration: 0.35), value: progress)
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                ForEach([Decimal(string: "1.5")!, Decimal(2), Decimal(5)], id: \.self) { mark in
                    tick(at: HealthGaugeScale.tickProgress(mark), capped: mark == 5, side: side)
                }
            }
            VStack(spacing: 0) {
                Text("HF")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.inkSecondary)
                Text(healthFactor.map { $0 >= 5 ? "5+" : "" } ?? "")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.inkSecondary)
            }
        }
        .accessibilityHidden(true)
    }

    private func tick(at progress: Double, capped: Bool, side: CGFloat) -> some View {
        // Circle trim 0 sits at 3 o'clock and grows clockwise. The gauge then
        // rotates that arc 90 degrees, so trim 0.12 lands on the lower left.
        let trim = 0.12 + 0.76 * progress
        let angle = trim * 2 * Double.pi + Double.pi / 2
        let radius = side / 2
        let x = side / 2 + CGFloat(cos(angle)) * radius
        let y = side / 2 + CGFloat(sin(angle)) * radius
        return Capsule()
            .fill(capped ? Theme.amber : Theme.ink)
            .frame(width: capped ? 3.5 : 3, height: capped ? 14 : 11)
            .rotationEffect(.radians(angle + .pi / 2))
            .position(x: x, y: y)
    }
}

/// Supply-only position: collateral supplied, nothing borrowed. One quiet line,
/// no health number and no what-if tools.
struct LoanSupplyRow: View {
    let name: String
    let suppliedUSD: Decimal
    var privacyHidden: Bool = false

    var body: some View {
        let line = LoanHealthText.supplyOnlyLine(name: name, suppliedUSD: suppliedUSD)
        let shown = LoanHealthText.supplyOnlyLine(
            name: name, suppliedUSD: suppliedUSD, privacyHidden: privacyHidden)
        return HStack(spacing: 8) {
            Image(systemName: "tray.and.arrow.down")
                .foregroundStyle(Theme.inkSecondary)
                .accessibilityHidden(true)
            Text(shown)
                .font(.callout)
                .foregroundStyle(Theme.ink)
            Spacer()
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(privacyHidden ? "\(name), supplied amount hidden, no debt" : line)
    }
}

/// Compact portfolio row. The full health card opens from here.
struct LoanSummaryRow: View {
    let report: LoanHealthReport
    var privacyHidden: Bool = false
    var wstethRewards: WstETHRewardSnapshot? = nil
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(report.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                    Text(summaryLine)
                        .font(.caption)
                        .foregroundStyle(Theme.inkSecondary)
                        .lineLimit(1)
                }
                Spacer()
                if let health = report.healthFactor {
                    Text(LoanHealthText.healthNumber(health))
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(report.band.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(report.band.color.opacity(0.14), in: Capsule())
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.inkSecondary)
            }
            .padding(14)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $open) {
            ScrollView {
                LoanHealthCard(report: report, privacyHidden: privacyHidden, wstethRewards: wstethRewards)
                    .padding(16)
            }
            .background(Theme.paper)
            .presentationDetents([.large])
        }
        .accessibilityLabel("\(report.name), health \(LoanHealthText.healthNumber(report.healthFactor))")
    }

    private var summaryLine: String {
        let apr = wstethRewards?.aprPercent.map { $0 / 100 }
        guard let rates = report.rateSummary(stakingAPR: apr) else { return report.band.label }
        let net = (rates.netCarryAPY ?? rates.netAPY).map(LoanHealthText.signedRatePercent) ?? report.band.label
        return "\(report.band.label), net \(net)"
    }
}

/// One entry in the loan list, chosen by state.
struct LoanStateView: View {
    let report: LoanHealthReport
    var privacyHidden: Bool = false
    var initialDrop: Double = 0
    var wstethRewards: WstETHRewardSnapshot? = nil
    var screenshotCompact: Bool = false

    var body: some View {
        switch report.state {
        case .hasDebt, .unknown:
            LoanHealthCard(report: report, privacyHidden: privacyHidden,
                           initialDrop: initialDrop, wstethRewards: wstethRewards,
                           screenshotCompact: screenshotCompact)
        case .supplyOnly(let usd):
            LoanSupplyRow(name: report.name, suppliedUSD: usd, privacyHidden: privacyHidden)
        case .hidden:
            EmptyView()
        }
    }
}
