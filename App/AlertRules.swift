import Foundation

// Alert rules: when to notify, when to stay quiet, when to re-arm.
//
// Pure Foundation so the rules are unit tested without UIKit or the network
// (Tests/LoanHealth compiles this file). Notifications are local only: no
// server, no push. Checks run on launch, on return to the foreground, and in a
// background refresh when iOS allows it, so nothing here is instant.

// MARK: - Price alerts

/// A user-set price target. Fires once per crossing. With `rearms`, it re-arms
/// after the price recovers by `PriceAlertRules.rearmMargin`; without it, it
/// switches itself off after firing, as in earlier versions.
struct PriceAlert: Identifiable, Codable, Hashable {
    enum Direction: String, Codable, CaseIterable, Identifiable {
        case above, below
        var id: String { rawValue }
        var label: String { self == .above ? "Rises above" : "Falls below" }
        var icon: String { self == .above ? "arrow.up.right" : "arrow.down.right" }
        /// Past tense, for the notification announcing that it happened:
        /// "BTC rose above $85,911".
        var verb: String { self == .above ? "rose above" : "fell below" }
        /// Present tense, for the setup screen describing what will happen.
        var conditionVerb: String { self == .above ? "rises above" : "falls below" }
    }

    var id: UUID = UUID()
    var assetID: String
    var targetUSD: Decimal
    var direction: Direction
    var isActive: Bool = true
    var createdAt: Date = Date()
    var lastTriggeredAt: Date?
    /// Optional so alerts saved by older versions still decode. Nil means the
    /// old one-shot behavior.
    var rearms: Bool? = nil
    /// True between a firing and the recovery that re-arms it.
    var triggered: Bool? = nil

    func isCrossed(by price: Decimal) -> Bool {
        switch direction {
        case .above: price >= targetUSD
        case .below: price <= targetUSD
        }
    }
}

enum PriceAlertRules {
    /// A fired alert re-arms once the price is this far back on the safe side
    /// of its target (2%).
    static let rearmMargin = Decimal(string: "0.02")!

    /// Whether the price has moved back far enough to re-arm.
    static func hasRecovered(_ alert: PriceAlert, price: Decimal) -> Bool {
        switch alert.direction {
        case .above: price <= alert.targetUSD * (1 - rearmMargin)
        case .below: price >= alert.targetUSD * (1 + rearmMargin)
        }
    }

    /// One evaluation. Returns the updated alert and whether to notify.
    /// A nil or non-positive price (a failed or missing quote) changes nothing.
    static func step(_ alert: PriceAlert, price: Decimal?, now: Date = Date()) -> (alert: PriceAlert, fire: Bool) {
        guard let price, price > 0 else { return (alert, false) }
        var a = alert
        guard a.isActive else { return (a, false) }

        if a.triggered == true {
            // Already notified for this crossing. Stay quiet until it recovers.
            if hasRecovered(a, price: price) { a.triggered = nil }
            return (a, false)
        }
        guard a.isCrossed(by: price) else { return (a, false) }
        a.lastTriggeredAt = now
        if a.rearms == true {
            a.triggered = true
        } else {
            a.isActive = false
        }
        return (a, true)
    }
}

/// Finds a price by symbol, treating wrapped copies as the same asset for
/// alerts (cbBTC and WBTC follow BTC, WETH follows ETH).
enum AlertPriceLookup {
    static let equivalents: [String: String] = [
        "CBBTC": "BTC", "WBTC": "BTC", "TBTC": "BTC", "WETH": "ETH",
    ]

    static func price(for symbol: String, in spot: [String: Decimal]) -> Decimal? {
        let s = symbol.uppercased()
        if let p = spot[symbol] ?? spot[s], p > 0 { return p }
        if let base = equivalents[s], let p = spot[base], p > 0 { return p }
        return nil
    }
}

// MARK: - Loan alerts

/// What the user asked for on loans. Off until they turn it on.
struct LoanAlertSettings: Codable, Equatable, Sendable {
    var healthEnabled = false
    /// Alert when health falls below this.
    var healthThreshold: Decimal = Decimal(string: "1.5")!
    var proximityEnabled = false
    /// Alert when an asset is within this fraction of its liquidation price.
    var proximityFraction: Decimal = Decimal(string: "0.2")!
    /// Quiet by default: tell the user only after several failed checks in a row.
    var unreachableEnabled = false
    var unreachableAfter = 3
    /// Per-loan health floors, keyed by loan id. Missing keys use `healthThreshold`.
    var perLoanThresholds: [String: Decimal] = [:]
    /// Optional morning summary of net worth and the lowest health factor.
    var dailySummaryEnabled = false

    static let suggestedThreshold = Decimal(string: "1.5")!
    var anyEnabled: Bool { healthEnabled || proximityEnabled || unreachableEnabled || dailySummaryEnabled }

    func threshold(for loanID: String) -> Decimal {
        perLoanThresholds[loanID] ?? healthThreshold
    }

    init(healthEnabled: Bool = false,
         healthThreshold: Decimal = Decimal(string: "1.5")!,
         proximityEnabled: Bool = false,
         proximityFraction: Decimal = Decimal(string: "0.2")!,
         unreachableEnabled: Bool = false,
         unreachableAfter: Int = 3,
         perLoanThresholds: [String: Decimal] = [:],
         dailySummaryEnabled: Bool = false) {
        self.healthEnabled = healthEnabled
        self.healthThreshold = healthThreshold
        self.proximityEnabled = proximityEnabled
        self.proximityFraction = proximityFraction
        self.unreachableEnabled = unreachableEnabled
        self.unreachableAfter = unreachableAfter
        self.perLoanThresholds = perLoanThresholds
        self.dailySummaryEnabled = dailySummaryEnabled
    }

    enum CodingKeys: String, CodingKey {
        case healthEnabled, healthThreshold, proximityEnabled, proximityFraction
        case unreachableEnabled, unreachableAfter, perLoanThresholds, dailySummaryEnabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        healthEnabled = try c.decodeIfPresent(Bool.self, forKey: .healthEnabled) ?? false
        healthThreshold = try c.decodeIfPresent(Decimal.self, forKey: .healthThreshold) ?? Decimal(string: "1.5")!
        proximityEnabled = try c.decodeIfPresent(Bool.self, forKey: .proximityEnabled) ?? false
        proximityFraction = try c.decodeIfPresent(Decimal.self, forKey: .proximityFraction) ?? Decimal(string: "0.2")!
        unreachableEnabled = try c.decodeIfPresent(Bool.self, forKey: .unreachableEnabled) ?? false
        unreachableAfter = try c.decodeIfPresent(Int.self, forKey: .unreachableAfter) ?? 3
        perLoanThresholds = try c.decodeIfPresent([String: Decimal].self, forKey: .perLoanThresholds) ?? [:]
        dailySummaryEnabled = try c.decodeIfPresent(Bool.self, forKey: .dailySummaryEnabled) ?? false
    }
}

/// One loan as the alert engine sees it. Built from a `LoanHealthReport`, so it
/// follows the same state rules as the screen.
struct LoanObservation: Equatable, Sendable {
    struct Proximity: Equatable, Sendable {
        var symbol: String
        var price: Decimal
        var liquidationPrice: Decimal
        /// Fall to liquidation as a fraction (0.15 is 15%). At or below 0 means
        /// already liquidatable.
        var dropFraction: Decimal
    }
    enum Kind: Equatable, Sendable {
        /// A read position with debt and a health factor.
        case debt(health: Decimal, proximity: [Proximity])
        /// Failed, partial, or untrustworthy. Never treated as safe or as low.
        case unknown
        /// No debt, hidden, or closed. Nothing to watch, so arms reset.
        case none
    }
    var id: String
    var name: String
    var kind: Kind
}

extension LoanHealthReport {
    var observation: LoanObservation {
        switch state {
        case .hasDebt:
            guard let hf = healthFactor else { return .init(id: id, name: name, kind: .unknown) }
            let near = liquidationPrices.compactMap { item -> LoanObservation.Proximity? in
                guard case let .price(price, current, drop) = item.value else { return nil }
                return .init(symbol: item.symbol, price: current, liquidationPrice: price, dropFraction: drop)
            }
            return .init(id: id, name: name, kind: .debt(health: hf, proximity: near))
        case .unknown:
            return .init(id: id, name: name, kind: .unknown)
        case .supplyOnly, .hidden:
            return .init(id: id, name: name, kind: .none)
        }
    }
}

/// What has already been announced, so each crossing is announced once.
struct LoanAlertState: Codable, Equatable, Sendable {
    struct Loan: Codable, Equatable, Sendable {
        var healthFired = false
        var proximityFired: Set<String> = []
        var failures = 0
        var unreachableSent = false
    }
    var loans: [String: Loan] = [:]
}

struct AlertMessage: Equatable, Sendable {
    /// Stable per crossing kind, so a repeated notification replaces itself.
    var id: String
    var title: String
    var body: String
}

enum LoanAlertRules {
    /// Health must climb this far above the threshold to re-arm.
    static let healthHysteresis = Decimal(string: "0.1")!
    /// Liquidation proximity re-arms two percentage points past its limit.
    static let proximityHysteresis = Decimal(string: "0.02")!

    /// Evaluate one round of observations. Pure: returns the new state and the
    /// messages to post.
    ///
    /// - A debt read can fire a health or proximity alert, once per crossing.
    /// - An unknown read changes no arm and fires no health alert. It only
    ///   counts toward the optional "couldn't check" notice.
    /// - A loan with no debt resets, so a later new loan can alert again.
    /// - Loans not in `observations` (not asked this round) are left alone.
    static func evaluate(_ observations: [LoanObservation], settings: LoanAlertSettings,
                         state: LoanAlertState, closed: Set<String> = []) -> (state: LoanAlertState, messages: [AlertMessage]) {
        var next = state
        var messages: [AlertMessage] = []

        for id in closed { next.loans[id] = nil }

        for obs in observations {
            var loan = next.loans[obs.id] ?? .init()
            switch obs.kind {
            case .none:
                next.loans[obs.id] = nil
                continue

            case .unknown:
                loan.failures += 1
                if settings.unreachableEnabled, !loan.unreachableSent, loan.failures >= max(1, settings.unreachableAfter) {
                    loan.unreachableSent = true
                    messages.append(AlertMessage(
                        id: "unreachable:\(obs.id)",
                        title: "Couldn't check \(obs.name)",
                        body: "Argus could not read this loan for a while, so its health is unknown. Open Argus to check it."))
                }

            case let .debt(health, proximity):
                loan.failures = 0
                loan.unreachableSent = false

                // Health factor. A per-loan floor wins over the global one.
                if settings.healthEnabled {
                    let floor = settings.threshold(for: obs.id)
                    if !loan.healthFired, health < floor {
                        loan.healthFired = true
                        messages.append(AlertMessage(
                            id: "health:\(obs.id)",
                            title: "\(obs.name) health is low",
                            body: "Health factor is \(LoanHealthText.healthNumber(health)), below your \(LoanHealthText.healthNumber(floor)) alert."))
                    } else if loan.healthFired, health >= floor + healthHysteresis {
                        loan.healthFired = false
                    }
                } else {
                    loan.healthFired = false
                }

                // Liquidation proximity, per collateral asset.
                if settings.proximityEnabled {
                    var fired = loan.proximityFired
                    let present = Set(proximity.map(\.symbol))
                    fired = fired.intersection(present)
                    for p in proximity {
                        if !fired.contains(p.symbol), p.dropFraction <= settings.proximityFraction {
                            fired.insert(p.symbol)
                            messages.append(AlertMessage(
                                id: "proximity:\(obs.id):\(p.symbol)",
                                title: "\(p.symbol) is near liquidation",
                                body: proximityBody(obs.name, p)))
                        } else if fired.contains(p.symbol), p.dropFraction >= settings.proximityFraction + proximityHysteresis {
                            fired.remove(p.symbol)
                        }
                    }
                    loan.proximityFired = fired
                } else {
                    loan.proximityFired = []
                }
            }
            next.loans[obs.id] = loan
        }
        return (next, messages)
    }

    static func proximityBody(_ loanName: String, _ p: LoanObservation.Proximity) -> String {
        if p.dropFraction <= 0 {
            return "\(loanName): \(p.symbol) is at or below its liquidation price of \(LoanHealthText.dollars(p.liquidationPrice))."
        }
        let pct = LoanHealthText.percent(p.dropFraction)
        return "\(loanName): \(p.symbol) is \(LoanHealthText.dollars(p.price)), \(pct) above its liquidation price of \(LoanHealthText.dollars(p.liquidationPrice))."
    }
}

// MARK: - Persistence (UserDefaults, local only)

enum LoanAlertStorage {
    static let settingsKey = "argus.alerts.loan.settings.v1"
    static let stateKey = "argus.alerts.loan.state.v1"

    static func loadSettings(_ defaults: UserDefaults = .standard) -> LoanAlertSettings {
        guard let data = defaults.data(forKey: settingsKey),
              let s = try? JSONDecoder().decode(LoanAlertSettings.self, from: data) else { return LoanAlertSettings() }
        return s
    }

    static func saveSettings(_ s: LoanAlertSettings, _ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: settingsKey) }
    }

    static func loadState(_ defaults: UserDefaults = .standard) -> LoanAlertState {
        guard let data = defaults.data(forKey: stateKey),
              let s = try? JSONDecoder().decode(LoanAlertState.self, from: data) else { return LoanAlertState() }
        return s
    }

    static func saveState(_ s: LoanAlertState, _ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: stateKey) }
    }

    /// Load, evaluate, save. The one entry point for foreground and background.
    /// Returns the messages to post. Saving happens before the caller posts, so
    /// a crash between the two loses a notification rather than repeating it.
    static func process(_ observations: [LoanObservation], closed: Set<String> = [],
                        defaults: UserDefaults = .standard) -> [AlertMessage] {
        let settings = loadSettings(defaults)
        guard settings.anyEnabled else { return [] }
        let result = LoanAlertRules.evaluate(observations, settings: settings,
                                             state: loadState(defaults), closed: closed)
        saveState(result.state, defaults)
        return result.messages
    }
}
