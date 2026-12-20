import Foundation

/// Why a refresh was asked for. Launch and a return to the foreground share
/// one coordinator so two refreshes never overlap. Pull to refresh is the
/// only path that ignores the cooldown and forces a wallet scan.
enum RefreshTrigger: String, Equatable, Sendable {
    case launch
    case foreground
    case pullToRefresh
}

/// What the coordinator should do with a request.
enum RefreshDecision: Equatable, Sendable {
    /// Start a refresh. `forceWallet` is true only for pull to refresh.
    case run(forceWallet: Bool)
    /// A refresh is already running. Do not start another.
    case skipOverlap
    /// The last refresh is still fresh, or the app was only backgrounded briefly.
    case skipCooldown
}

/// Pure overlap and cooldown rules. The coordinator owns the clock and the
/// in-flight flag; this type only decides.
enum RefreshGate {
    /// Quick app switches reuse the numbers already on screen.
    static let cooldown: TimeInterval = 60

    static func decide(
        trigger: RefreshTrigger,
        isRunning: Bool,
        lastCompletedAt: Date?,
        backgroundedAt: Date?,
        now: Date = Date(),
        cooldown: TimeInterval = RefreshGate.cooldown
    ) -> RefreshDecision {
        if isRunning { return .skipOverlap }

        switch trigger {
        case .launch:
            return .run(forceWallet: false)
        case .pullToRefresh:
            return .run(forceWallet: true)
        case .foreground:
            if let backgroundedAt, now.timeIntervalSince(backgroundedAt) < cooldown {
                return .skipCooldown
            }
            if let lastCompletedAt, now.timeIntervalSince(lastCompletedAt) < cooldown {
                return .skipCooldown
            }
            return .run(forceWallet: false)
        }
    }

    /// Launch already fetched the market page through `catalog.load()`.
    /// Reloading immediately would spend a second request on the same quotes.
    static func shouldReloadCatalog(trigger: RefreshTrigger, loadedOnce: Bool) -> Bool {
        if trigger == .launch && loadedOnce { return false }
        return true
    }
}
