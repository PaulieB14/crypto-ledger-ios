import Foundation

/// Hide dollar and token amounts on screen and in the widget snapshot.
/// Off until the person turns it on. Stored on device only.
enum PrivacyMode {
    static let hiddenKey = "privacy.hidden"
    static let shakeKey = "privacy.shakeToHide"
    /// Shown in place of a sensitive figure.
    static let redacted = "••••"

    static var isHidden: Bool {
        UserDefaults.standard.bool(forKey: hiddenKey)
    }

    static func setHidden(_ hidden: Bool) {
        UserDefaults.standard.set(hidden, forKey: hiddenKey)
    }

    /// Dollar amount, or the redacted mark.
    static func money(_ text: String, hidden: Bool) -> String {
        hidden ? redacted : text
    }

    /// Token quantity, or the redacted mark.
    static func quantity(_ text: String, hidden: Bool) -> String {
        hidden ? redacted : text
    }

    /// VoiceOver still needs to know a figure is hidden, without reading it.
    static func accessibilityMoney(_ text: String, hidden: Bool) -> String {
        hidden ? "hidden" : text
    }
}
