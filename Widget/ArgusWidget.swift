import SwiftUI
import WidgetKit

// Lowest Aave or Spark health factor across the user's loans, from the
// snapshot the app writes to the shared App Group after each refresh
// (LoanHealthSnapshot in App/LoanHealth.swift, compiled into both targets).
//
// The widget never reads the chain itself. When there is no snapshot, or
// every loan's read failed, it says "unknown" rather than showing a number.

struct HealthEntry: TimelineEntry {
    let date: Date
    let snapshot: LoanHealthSnapshot?
}

struct HealthProvider: TimelineProvider {
    func placeholder(in context: Context) -> HealthEntry {
        HealthEntry(date: Date(), snapshot: LoanHealthSnapshot(
            loans: [.init(name: "Aave Ethereum", healthFactor: Decimal(string: "2.1"), known: true)],
            updatedAt: Date()))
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

    init(_ snapshot: LoanHealthSnapshot?) {
        guard let snapshot else {
            number = "unknown"; band = .unknown
            caption = "Open Argus to load your loans"; updated = ""
            return
        }
        updated = "Updated " + snapshot.updatedAt.formatted(date: .omitted, time: .shortened)
        // No loan with debt and nothing unknown: a plain statement, not a
        // health number. Supply-only positions never reach `loans`.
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
        .description("The lowest health factor across your Aave and Spark loans.")
        .supportedFamilies([.systemSmall, .accessoryRectangular, .accessoryCircular])
    }
}

@main
struct ArgusWidgets: WidgetBundle {
    var body: some Widget {
        ArgusHealthWidget()
    }
}
