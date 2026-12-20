import Foundation
import Observation
import LedgerCore
#if os(iOS)
import UserNotifications
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Local JSON persistence for alerts, alongside `LedgerStore`.
enum AlertPersistence {
    private static var fileURL: URL? {
        let fm = FileManager.default
        guard let base = try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                     appropriateFor: nil, create: true) else { return nil }
        let dir = base.appendingPathComponent("CryptoLedger", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("alerts.json")
    }

    static func load() -> [PriceAlert] {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([PriceAlert].self, from: data)) ?? []
    }

    static func save(_ alerts: [PriceAlert]) {
        guard let url = fileURL, let data = try? JSONEncoder().encode(alerts) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Observable owner of the user's price alerts. Handles CRUD, notification
/// permission, and foreground evaluation. Background evaluation runs through the
/// standalone `PriceAlertChecker` so it doesn't need the main actor.
@Observable
@MainActor
final class AlertStore {

    enum Permission { case unknown, granted, denied }

    private(set) var alerts: [PriceAlert] = []
    private(set) var permission: Permission = .unknown

    func load() {
        alerts = AlertPersistence.load()
        Task { await refreshPermission() }
    }

    func alerts(for assetID: String) -> [PriceAlert] {
        alerts.filter { $0.assetID == assetID }
              .sorted { ($0.isActive ? 0 : 1, $0.targetUSD) < ($1.isActive ? 0 : 1, $1.targetUSD) }
    }

    var activeCount: Int { alerts.filter(\.isActive).count }

    func add(_ alert: PriceAlert) {
        alerts.append(alert)
        AlertPersistence.save(alerts)
        Task { await requestPermission() }
    }

    func remove(_ alert: PriceAlert) {
        alerts.removeAll { $0.id == alert.id }
        AlertPersistence.save(alerts)
    }

    func setActive(_ alert: PriceAlert, _ active: Bool) {
        guard let i = alerts.firstIndex(where: { $0.id == alert.id }) else { return }
        alerts[i].isActive = active
        if active { alerts[i].lastTriggeredAt = nil; alerts[i].triggered = nil }
        AlertPersistence.save(alerts)
        if active { Task { await requestPermission() } }
    }

    /// Compare live prices to every armed alert and fire the ones that crossed.
    /// One-shot alerts switch off; re-arming alerts wait for a 2% recovery.
    /// Called after each foreground price refresh.
    func evaluate(spot: [String: Decimal]) {
        guard !alerts.isEmpty else { return }
        var changed = false
        for i in alerts.indices where alerts[i].isActive {
            let price = AlertPriceLookup.price(for: alerts[i].assetID, in: spot)
            let result = PriceAlertRules.step(alerts[i], price: price)
            if result.alert != alerts[i] { alerts[i] = result.alert; changed = true }
            if result.fire, let price { Notifier.fire(alerts[i], price: price) }
        }
        if changed { AlertPersistence.save(alerts) }
    }

    /// Ask for notification permission. Called only when the user first turns
    /// an alert on, never at launch.
    func ensurePermission() async { await requestPermission() }

    func refreshPermission() async {
        #if os(iOS)
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .denied: permission = .denied
        case .notDetermined: permission = .unknown
        default: permission = .granted
        }
        #else
        permission = .granted
        #endif
    }

    private func requestPermission() async {
        #if os(iOS)
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else {
            await refreshPermission(); return
        }
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        permission = granted ? .granted : .denied
        #endif
    }
}

/// Posts the actual local notification. Kept free of the main actor so both the
/// foreground store and the background checker can call it.
enum Notifier {
    static func fire(_ alert: PriceAlert, price: Decimal) {
        #if os(iOS)
        let content = UNMutableNotificationContent()
        content.title = "\(alert.assetID) \(alert.direction == .above ? "is up 📈" : "is down 📉")"
        content.body = "\(alert.assetID) \(alert.direction.verb) "
            + money(alert.targetUSD) + ", now " + money(price) + "."
        content.sound = .default
        let req = UNNotificationRequest(identifier: alert.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
        #endif
    }

    /// Posts a loan alert. The identifier is stable per kind, so a repeat
    /// replaces the earlier notification instead of stacking.
    static func fire(_ message: AlertMessage) {
        #if os(iOS)
        let content = UNMutableNotificationContent()
        content.title = message.title
        content.body = message.body
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: message.id, content: content, trigger: nil))
        #endif
    }

    static func money(_ v: Decimal) -> String {
        v.formatted(.currency(code: "USD"))
    }
}

/// Standalone, main-actor-free alert evaluation for background refresh: fetch
/// current prices, fire any crossed alerts, and persist the updated state.
/// Returns the number of alerts that fired.
enum PriceAlertChecker {
    @discardableResult
    static func runOnce() async -> Int {
        var alerts = AlertPersistence.load()
        guard alerts.contains(where: \.isActive) else { return 0 }

        // A background refresh that can't reach a price source does nothing.
        // iOS will hand us another opportunity later. Only the larger coins are
        // covered here; others are checked when the app is open.
        var markets = (try? await CoinGecko.topMarkets()) ?? []
        if markets.isEmpty { markets = (try? await Coinpaprika.topMarkets()) ?? [] }
        guard !markets.isEmpty else { return 0 }
        var spot: [String: Decimal] = [:]
        for m in markets where spot[m.symbol] == nil { spot[m.symbol] = m.priceUSD }

        var fired = 0
        var changed = false
        for i in alerts.indices where alerts[i].isActive {
            let price = AlertPriceLookup.price(for: alerts[i].assetID, in: spot)
            let result = PriceAlertRules.step(alerts[i], price: price)
            if result.alert != alerts[i] { alerts[i] = result.alert; changed = true }
            if result.fire, let price {
                Notifier.fire(alerts[i], price: price)
                fired += 1
            }
        }
        if changed { AlertPersistence.save(alerts) }
        return fired
    }
}

/// Loan alerts: health factor, liquidation proximity and the optional
/// "couldn't check" notice. Uses the same loan states as the screen, so a
/// failed read is unknown, never safe and never low.
enum LoanAlertChecker {

    /// Foreground: evaluate the reports a refresh just produced.
    static func process(reports: [LoanHealthReport], closed: Set<String> = []) {
        let messages = LoanAlertStorage.process(reports.map(\.observation), closed: closed)
        messages.forEach(Notifier.fire)
    }

    /// Background: read the loans already in the ledger (read only, no
    /// discovery sweep, nothing written to the ledger), then evaluate.
    @discardableResult
    static func runOnce() async -> Int {
        let entries = LedgerStore.load()
        guard !entries.isEmpty else { return 0 }
        let read = await HoldingsRefresh.readLoanHealth(entries: entries)
        let worth: Decimal?
        if read.asked {
            worth = WidgetSnapshotRefresh.publish(reports: read.reports, entries: entries)
        } else {
            worth = WidgetSnapshotRefresh.publishKeepingLoans(entries: entries)
        }
        DailySummary.consider(
            netWorth: worth,
            lowestHealth: read.reports.compactMap(\.healthFactor).min(),
            privacyHidden: PrivacyMode.isHidden
        )
        guard LoanAlertStorage.loadSettings().anyEnabled else { return 0 }
        guard read.asked else { return 0 }
        let messages = LoanAlertStorage.process(read.reports.map(\.observation), closed: read.closed)
        messages.forEach(Notifier.fire)
        return messages.count
    }
}

extension DailySummary {
    static func consider(
        netWorth: Decimal?,
        lowestHealth: Decimal?,
        privacyHidden: Bool,
        defaults: UserDefaults = .standard,
        now: Date = Date()
    ) {
        let settings = LoanAlertStorage.loadSettings(defaults)
        let last = defaults.object(forKey: lastSentKey) as? Date
        guard shouldSend(enabled: settings.dailySummaryEnabled, lastSent: last, now: now) else { return }
        let note = message(netWorth: netWorth, lowestHealth: lowestHealth, privacyHidden: privacyHidden)
        Notifier.fire(note)
        defaults.set(now, forKey: lastSentKey)
    }
}

/// Read-only widget update from a background check. Does not rewrite the ledger.
enum WidgetSnapshotRefresh {
    @discardableResult
    static func publish(reports: [LoanHealthReport], entries: [LedgerEntry] = []) -> Decimal? {
        let previous = LoanHealthSnapshot.load()
        var worth = previous?.netWorthUSD
        if !entries.isEmpty, let cached = CoinCache.load() {
            var spot: [String: Decimal] = [:]
            for coin in cached.coins where spot[coin.symbol] == nil { spot[coin.symbol] = coin.priceUSD }
            worth = PortfolioEngine().snapshot(entries: entries, spot: spot).netWorthUSD
        }
        LoanHealthSnapshot(
            loans: reports.compactMap(\.snapshotLoan),
            updatedAt: Date(),
            supplyOnly: reports.filter { $0.suppliedUSD != nil }.count,
            netWorthUSD: worth,
            privacyHidden: PrivacyMode.isHidden
        ).save()
        reloadTimelines()
        return worth
    }

    @discardableResult
    static func publishKeepingLoans(entries: [LedgerEntry]) -> Decimal? {
        let previous = LoanHealthSnapshot.load()
        var worth = previous?.netWorthUSD
        if !entries.isEmpty, let cached = CoinCache.load() {
            var spot: [String: Decimal] = [:]
            for coin in cached.coins where spot[coin.symbol] == nil { spot[coin.symbol] = coin.priceUSD }
            worth = PortfolioEngine().snapshot(entries: entries, spot: spot).netWorthUSD
        }
        LoanHealthSnapshot(
            loans: previous?.loans ?? [],
            updatedAt: Date(),
            supplyOnly: previous?.supplyOnly,
            netWorthUSD: worth,
            privacyHidden: PrivacyMode.isHidden
        ).save()
        reloadTimelines()
        return worth
    }

    static func reloadTimelines() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}
