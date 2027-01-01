import SwiftUI
import WidgetKit

// Lowest Aave or Spark health factor across the user's loans, plus net worth
// on the medium family. Both come from the snapshot the app writes after each
// refresh (LoanHealthSnapshot in App/LoanHealth.swift, compiled into both
// targets).
//
// The widget never reads the chain itself. When there is no snapshot, or
// every loan's read failed, it says "unknown" rather than showing a number.
// Privacy mode redacts dollar amounts.

struct HealthEntry: TimelineEntry {
    let date: Date
    let snapshot: LoanHealthSnapshot?
}

struct HealthProvider: TimelineProvider {
    func placeholder(in context: Context) -> HealthEntry {
        HealthEntry(date: Date(), snapshot: LoanHealthSnapshot(
            loans: [.init(name: "Aave Ethereum", healthFactor: Decimal(string: "2.1"), known: true)],
            updatedAt: Date(),
            netWorthUSD: 12400,
            privacyHidden: false))
    }

    func getSnapshot(in context: Context, completion: @escaping (HealthEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : HealthEntry(date: Date(), snapshot: LoanHealthSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HealthEntry>) -> Void) {
        // The app reloads timelines after each refresh. This is a fallback so
        // the "updated" age keeps moving when the app has not run.
        let entry = HealthEntry(date: Date(), snapshot: LoanHealthSnapshot.load())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(30 * 60))))
    }
}

private extension HealthBand {
    var widgetColor: Color {
        switch self {
        case .safe: .green
        case .caution: .yellow
        case .danger: .red
        case .unknown: .secondary
        }
    }
}

private struct Summary {
    let number: String
    let band: HealthBand
    let caption: String
    let updated: String
    let netWorth: String
    let hidden: Bool

    init(_ snapshot: LoanHealthSnapshot?) {
        hidden = snapshot?.privacyHidden == true
        if hidden {
            netWorth = PrivacyMode.redacted
        } else if let worth = snapshot?.netWorthUSD {
            netWorth = LoanHealthText.dollars(worth)
        } else {
            netWorth = "unknown"
        }
        guard let snapshot else {
            number = "unknown"; band = .unknown
            caption = "Open Argus to load your loans"; updated = ""
            return
        }
        updated = "Updated " + snapshot.updatedAt.formatted(date: .omitted, time: .shortened)
        if snapshot.loans.isEmpty {
            number = "No debt"; band = .unknown
            caption = (snapshot.supplyOnly ?? 0) > 0 ? "Supply only, nothing borrowed" : "No loans tracked"
            return
        }
        let lowest = snapshot.lowest
        number = LoanHealthText.healthNumber(lowest)
        band = HealthBand(healthFactor: lowest)
        if lowest == nil {
            caption = "Read failed"
        } else if snapshot.unknownCount > 0 {
            caption = "\(snapshot.unknownCount) loan unknown"
        } else {
            caption = snapshot.loans.count == 1 ? (snapshot.loans.first?.name ?? "") : "Lowest of \(snapshot.loans.count) loans"
        }
    }
}

struct HealthWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: HealthEntry

    var body: some View {
        let s = Summary(entry.snapshot)
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Text("HF").font(.system(size: 9, weight: .semibold))
                    Text(s.number == "No debt" ? "none" : (s.band == .unknown ? "?" : s.number))
                        .font(.system(size: 15, weight: .bold)).monospacedDigit()
                        .minimumScaleFactor(0.6)
                }
            }
            .widgetAccentable()
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text("Loan health").font(.headline).widgetAccentable()
                Text(s.number).font(.system(size: 20, weight: .bold)).monospacedDigit()
                Text(s.updated.isEmpty ? s.caption : s.updated).font(.caption2)
            }
        case .systemMedium:
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("NET WORTH").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    Text(s.netWorth)
                        .font(.system(size: 28, weight: .bold)).monospacedDigit()
                        .minimumScaleFactor(0.5)
                        .blur(radius: s.hidden ? 8 : 0)
                    Text(s.hidden ? "Balances hidden" : s.updated)
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                VStack(alignment: .leading, spacing: 4) {
                    Text("HEALTH").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    Text(s.number)
                        .font(.system(size: 28, weight: .bold)).monospacedDigit()
                        .foregroundStyle(s.band.widgetColor)
                        .minimumScaleFactor(0.5)
                    Text(s.caption).font(.caption).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: 4) {
                Text("LOAN HEALTH").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Text(s.number)
                    .font(.system(size: 40, weight: .bold)).monospacedDigit()
                    .foregroundStyle(s.band.widgetColor)
                    .minimumScaleFactor(0.5)
                Text(s.caption).font(.caption).lineLimit(2)
                Spacer(minLength: 0)
                Text(s.updated).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ArgusHealthWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ArgusHealthWidget", provider: HealthProvider()) { entry in
            HealthWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Loan health")
        .description("Net worth and the lowest health factor across your Aave V3, Aave V4, and Spark loans.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular])
    }
}

@main
struct ArgusWidgets: WidgetBundle {
    var body: some Widget {
        ArgusHealthWidget()
    }
}
