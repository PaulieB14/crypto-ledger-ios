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
    /// Price drop for the what-if slider, 0 to 0.9.
    @State private var drop: Double = 0

    var body: some View {
        Card(title: report.name, systemImage: "heart.text.square") {
            VStack(alignment: .leading, spacing: 10) {
                headline
                switch report.state {
                case .hasDebt:
                    liquidationLines
                    Hairline()
                    whatIf
                case .unknown(let reason):
                    Text(LoanHealthText.unknownLine(reason))
                        .font(.caption).foregroundStyle(Theme.inkSecondary)
                case .supplyOnly, .hidden:
                    // Shown by `LoanSupplyRow` or not at all, never as a health card.
                    EmptyView()
                }
                footer
            }
        }
        .accessibilityElement(children: .contain)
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

    private var liquidationLines: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(report.liquidationPrices.enumerated()), id: \.offset) { _, item in
                Text(LoanHealthText.liquidationLine(symbol: item.symbol, item.value))
                    .font(.callout)
                    .foregroundStyle(Theme.ink)
            }
            Text("Each price assumes the other assets stay where they are.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private var whatIf: some View {
        VStack(alignment: .leading, spacing: 6) {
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
            Text(LoanHealthText.repayLine(report.repayToReach(2)))
                .font(.callout).foregroundStyle(Theme.ink)
        }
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

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "tray.and.arrow.down")
                .foregroundStyle(Theme.inkSecondary)
                .accessibilityHidden(true)
            Text(LoanHealthText.supplyOnlyLine(name: name, suppliedUSD: suppliedUSD))
                .font(.callout)
                .foregroundStyle(Theme.ink)
            Spacer()
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LoanHealthText.supplyOnlyLine(name: name, suppliedUSD: suppliedUSD))
    }
}

/// One entry in the loan list, chosen by state.
struct LoanStateView: View {
    let report: LoanHealthReport

    var body: some View {
        switch report.state {
        case .hasDebt, .unknown:
            LoanHealthCard(report: report)
        case .supplyOnly(let usd):
            LoanSupplyRow(name: report.name, suppliedUSD: usd)
        case .hidden:
            EmptyView()
        }
    }
}
