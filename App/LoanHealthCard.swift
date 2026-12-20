import SwiftUI

extension HealthBand {
    /// Green above 2, yellow from 1.5 to 2, red below 1.5.
    var color: Color {
        switch self {
        case .safe: Theme.gain
        case .caution: Color(light: 0xA77B00, dark: 0xF2C94C)
        case .danger: Theme.loss
        case .unknown: Theme.inkSecondary
        }
    }

    var label: String {
        switch self {
        case .safe: "Comfortable"
        case .caution: "Getting close"
        case .danger: "At risk"
        case .unknown: "Unknown"
        }
    }
}

/// Health factor, liquidation prices and what-if tools for one Aave or Spark loan.
struct LoanHealthCard: View {
    let report: LoanHealthReport
    var privacyHidden: Bool = false
    /// Starting what-if drop, used by the App Store demo screen.
    var initialDrop: Double = 0
    /// Price drop for the what-if slider, 0 to 0.9.
    @State private var drop: Double = 0
    /// Target health factor for repay, add collateral, and withdraw.
    @State private var targetHF: Double = 2.0

    var body: some View {
        Card(title: report.name, systemImage: "heart.text.square") {
            VStack(alignment: .leading, spacing: 10) {
                headline
                switch report.state {
                case .hasDebt:
                    bufferBadge
                    liquidationLines
                    Hairline()
                    whatIf
                case .unknown(let reason):
                    Text(LoanHealthText.unknownLine(reason))
                        .font(.caption).foregroundStyle(Theme.inkSecondary)
                case .supplyOnly, .hidden:
                    EmptyView()
                }
                footer
            }
        }
        .accessibilityElement(children: .contain)
        .onAppear { if drop == 0 { drop = initialDrop } }
    }

    private var headline: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(LoanHealthText.healthNumber(report.healthFactor))
                .font(.figure(40, .medium))
                .monospacedDigit()
                .foregroundStyle(report.band.color)
            VStack(alignment: .leading, spacing: 2) {
                Text("HEALTH FACTOR").font(.rubric(10)).tracking(0.5).foregroundStyle(Theme.inkSecondary)
                Text(report.band.label).font(.caption).foregroundStyle(report.band.color)
            }
            Spacer()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Health factor \(LoanHealthText.healthNumber(report.healthFactor)), \(report.band.label)")
    }

    private var bufferBadge: some View {
        let buffer = report.liquidationBuffer()
        let band = HealthBand(healthFactor: report.healthFactor)
        return Text(LoanHealthText.bufferBadge(buffer))
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(band.color.opacity(0.14), in: Capsule())
            .foregroundStyle(band.color)
            .accessibilityLabel("Liquidation buffer \(LoanHealthText.bufferBadge(buffer))")
    }

    private var liquidationLines: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(report.liquidationPrices.enumerated()), id: \.offset) { _, item in
                let line = LoanHealthText.liquidationLine(
                    symbol: item.symbol, item.value, privacyHidden: privacyHidden)
                Text(line)
                    .font(.callout)
                    .foregroundStyle(Theme.ink)
                    .blur(radius: privacyHidden && liquidationHasPrice(item.value) ? 6 : 0)
                    .accessibilityLabel(privacyHidden && liquidationHasPrice(item.value)
                        ? "Liquidation price hidden"
                        : line)
            }
            Text("Each price assumes the other assets stay where they are.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private var whatIf: some View {
        let target = Decimal(targetHF)
        return VStack(alignment: .leading, spacing: 6) {
            Text("WHAT IF").font(.rubric(10)).tracking(0.5).foregroundStyle(Theme.inkSecondary)
            Slider(value: $drop, in: 0...0.9, step: 0.05) {
                Text("Price drop")
            }
            .tint(Theme.amber)
            .accessibilityValue("\(Int((drop * 100).rounded())) percent drop")
            let after = report.healthAfterDrop(Decimal(drop))
            HStack(spacing: 4) {
                Text(verbatim: "If prices fall \(Int((drop * 100).rounded()))%, health would be")
                    .font(.callout).foregroundStyle(Theme.ink)
                Text(LoanHealthText.healthNumber(after))
                    .font(.callout.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(HealthBand(healthFactor: after).color)
            }
            Text("Stablecoins hold their price in this estimate.")
                .font(.caption2).foregroundStyle(.tertiary)

            Stepper(value: $targetHF, in: 1.1...3.0, step: 0.1) {
                LabeledContent("Target health", value: LoanHealthText.healthNumber(target))
            }
            .font(.callout)

            privateLine(
                LoanHealthText.repayLine(report.repayToReach(target), target: target, privacyHidden: privacyHidden),
                visible: LoanHealthText.repayLine(report.repayToReach(target), target: target)
            )
            privateLine(
                LoanHealthText.addCollateralLine(report.collateralToAdd(target), target: target, privacyHidden: privacyHidden),
                visible: LoanHealthText.addCollateralLine(report.collateralToAdd(target), target: target)
            )
            privateLine(
                LoanHealthText.withdrawLine(report.withdrawableUSD(target), target: target, privacyHidden: privacyHidden),
                visible: LoanHealthText.withdrawLine(report.withdrawableUSD(target), target: target)
            )
        }
    }

    private func privateLine(_ text: String, visible: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(Theme.ink)
            .blur(radius: privacyHidden ? 6 : 0)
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
        .font(.caption2).foregroundStyle(.tertiary)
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
                .blur(radius: privacyHidden ? 6 : 0)
            Spacer()
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(privacyHidden ? "\(name), supplied amount hidden, no debt" : line)
    }
}

/// One entry in the loan list, chosen by state.
struct LoanStateView: View {
    let report: LoanHealthReport
    var privacyHidden: Bool = false
    var initialDrop: Double = 0

    var body: some View {
        switch report.state {
        case .hasDebt, .unknown:
            LoanHealthCard(report: report, privacyHidden: privacyHidden, initialDrop: initialDrop)
        case .supplyOnly(let usd):
            LoanSupplyRow(name: report.name, suppliedUSD: usd, privacyHidden: privacyHidden)
        case .hidden:
            EmptyView()
        }
    }
}
