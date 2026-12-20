import Foundation

/// Optional daily summary. Local only. Fires at most once per calendar day,
/// when a refresh runs and the person has turned the setting on.
enum DailySummary {
    static let lastSentKey = "argus.alerts.dailySummary.lastSent"

    static func shouldSend(
        enabled: Bool,
        lastSent: Date?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        guard enabled else { return false }
        guard let lastSent else { return true }
        return !calendar.isDate(lastSent, inSameDayAs: now)
    }

    static func message(
        netWorth: Decimal?,
        lowestHealth: Decimal?,
        privacyHidden: Bool
    ) -> AlertMessage {
        let worth: String
        if privacyHidden {
            worth = "Net worth is hidden"
        } else if let netWorth {
            worth = "Net worth \(LoanHealthText.dollars(netWorth))"
        } else {
            worth = "Net worth is not available yet"
        }
        let health: String
        if let lowestHealth {
            health = "Lowest loan health \(LoanHealthText.healthNumber(lowestHealth))"
        } else {
            health = "No loan health to report"
        }
        return AlertMessage(
            id: "daily-summary",
            title: "Argus daily summary",
            body: "\(worth). \(health)."
        )
    }
}
