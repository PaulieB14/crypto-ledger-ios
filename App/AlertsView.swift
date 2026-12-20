import SwiftUI

/// Alerts: loan health, liquidation proximity, and price targets.
///
/// Everything is off until the user turns it on, and notification permission is
/// requested only at that moment. Checks are local: no server, no push.
struct AlertsView: View {
    let alerts: AlertStore
    /// Assets the user holds, for choosing a price alert target.
    let heldAssets: [String]
    let spot: [String: Decimal]
    var loans: [LoanHealthReport] = []

    @State private var settings = LoanAlertStorage.loadSettings()
    @State private var addingFor: PickedAsset?

    private static let honestCopy = "Checked periodically when iOS allows, not instant. Open Argus for the latest."

    var body: some View {
        Form {
            Section {
                Toggle("Low health factor", isOn: healthBinding)
                if settings.healthEnabled {
                    Stepper(value: thresholdBinding, in: 1.1...3.0, step: 0.1) {
                        LabeledContent("Alert below", value: LoanHealthText.healthNumber(settings.healthThreshold))
                    }
                }
                Toggle("Near liquidation price", isOn: proximityBinding)
                if settings.proximityEnabled {
                    Stepper(value: proximityPercentBinding, in: 5...50, step: 5) {
                        LabeledContent("Within", value: "\(proximityPercent)%")
                    }
                }
                Toggle("Tell me if a loan can't be checked", isOn: unreachableBinding)
                if settings.healthEnabled {
                    ForEach(loans.filter(\.hasDebt)) { loan in
                        Stepper(value: loanThresholdBinding(loan.id), in: 1.1...3.0, step: 0.1) {
                            LabeledContent(loan.name, value: LoanHealthText.healthNumber(settings.threshold(for: loan.id)))
                        }
                    }
                }
                Toggle("Daily summary", isOn: dailySummaryBinding)
            } header: {
                Text("Loans")
            } footer: {
                Text("For loans with debt only. A per-loan floor overrides the shared health alert. If a loan can't be read, Argus never treats it as safe and never sends a low health alert from missing data. Daily summary posts net worth and the lowest health factor at most once a day, when a check runs. \(Self.honestCopy)")
            }

            Section {
                ForEach(alerts.alerts) { alert in
                    HStack {
                        Image(systemName: alert.direction.icon).foregroundStyle(Theme.amber)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(alert.assetID) \(alert.direction.conditionVerb) \(Notifier.money(alert.targetUSD))")
                            if alert.rearms == true {
                                Text("Alerts again after it recovers").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Toggle("Armed", isOn: Binding(
                            get: { alert.isActive },
                            set: { alerts.setActive(alert, $0) }))
                            .labelsHidden()
                    }
                }
                .onDelete { offsets in
                    for i in offsets { alerts.remove(alerts.alerts[i]) }
                }
                Menu {
                    ForEach(heldAssets, id: \.self) { asset in
                        Button(asset) { addingFor = PickedAsset(id: asset) }
                    }
                } label: {
                    Label("Add price alert", systemImage: "plus")
                }
                .disabled(heldAssets.isEmpty)
            } header: {
                Text("Price targets")
            } footer: {
                Text("For assets you hold or use as collateral. cbBTC and WBTC follow BTC, and WETH follows ETH. \(Self.honestCopy)")
            }

            if alerts.permission == .denied {
                Section {
                    Text("Notifications are off for Argus. Turn them on in iOS Settings to receive alerts.")
                        .font(.footnote)
                }
            }
        }
        .navigationTitle("Alerts")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await alerts.refreshPermission() }
        .sheet(item: $addingFor) { picked in
            AddAlertView(assetID: picked.id, currentPrice: AlertPriceLookup.price(for: picked.id, in: spot)) { alert in
                alerts.add(alert)
            }
        }
    }

    // MARK: Bindings

    private func update(_ change: (inout LoanAlertSettings) -> Void) {
        change(&settings)
        LoanAlertStorage.saveSettings(settings)
    }

    /// Permission is requested here, the first time something is switched on.
    private func turnedOn() { Task { await alerts.ensurePermission() } }

    private var healthBinding: Binding<Bool> {
        Binding(get: { settings.healthEnabled }, set: { on in
            update { $0.healthEnabled = on }
            if on { turnedOn() }
        })
    }
    private var proximityBinding: Binding<Bool> {
        Binding(get: { settings.proximityEnabled }, set: { on in
            update { $0.proximityEnabled = on }
            if on { turnedOn() }
        })
    }
    private var unreachableBinding: Binding<Bool> {
        Binding(get: { settings.unreachableEnabled }, set: { on in
            update { $0.unreachableEnabled = on }
            if on { turnedOn() }
        })
    }
    private var thresholdBinding: Binding<Double> {
        Binding(get: { (settings.healthThreshold as NSDecimalNumber).doubleValue },
                set: { v in update { $0.healthThreshold = (Decimal(v) * 10).roundedTo(0) / 10 } })
    }
    private var proximityPercent: Int { (((settings.proximityFraction * 100) as NSDecimalNumber).intValue) }
    private var proximityPercentBinding: Binding<Int> {
        Binding(get: { proximityPercent }, set: { v in update { $0.proximityFraction = Decimal(v) / 100 } })
    }
    private var dailySummaryBinding: Binding<Bool> {
        Binding(get: { settings.dailySummaryEnabled }, set: { on in
            update { $0.dailySummaryEnabled = on }
            if on { turnedOn() }
        })
    }
    private func loanThresholdBinding(_ id: String) -> Binding<Double> {
        Binding(
            get: { (settings.threshold(for: id) as NSDecimalNumber).doubleValue },
            set: { v in
                update { $0.perLoanThresholds[id] = (Decimal(v) * 10).roundedTo(0) / 10 }
            }
        )
    }
}

private struct PickedAsset: Identifiable { let id: String }

private extension Decimal {
    func roundedTo(_ places: Int) -> Decimal {
        var input = self
        var result = Decimal()
        NSDecimalRound(&result, &input, places, .plain)
        return result
    }
}
