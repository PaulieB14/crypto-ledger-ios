import Foundation
import Observation

/// Shared owner of launch, foreground, and pull-to-refresh work.
///
/// Cold launch and a return to the foreground used to start two independent
/// tasks. A quick switch then stacked a second catalog fetch on the first.
/// This type serializes those paths, keeps cached values on screen, and
/// records when the app was backgrounded so a short switch does not refetch.
@Observable
@MainActor
final class RefreshCoordinator {
    private(set) var isRefreshing = false
    private(set) var lastCompletedAt: Date?
    private(set) var backgroundedAt: Date?
    /// Holdings the last refresh moved, shown as a short banner.
    private(set) var holdingNotice: [String] = []

    private var inFlight: Task<Void, Never>?

    func noteBackgrounded(at date: Date = Date()) {
        backgroundedAt = date
    }

    func clearHoldingNotice() {
        holdingNotice = []
    }

    /// Run a refresh if the gate allows it. Pull to refresh waits for any
    /// in-flight work, then forces a wallet scan.
    func refresh(
        trigger: RefreshTrigger,
        catalog: CoinCatalog,
        store: PortfolioStore,
        alerts: AlertStore,
        now: Date = Date()
    ) async {
        if trigger == .pullToRefresh, let inFlight {
            await inFlight.value
        }

        let decision = RefreshGate.decide(
            trigger: trigger,
            isRunning: isRefreshing,
            lastCompletedAt: lastCompletedAt,
            backgroundedAt: backgroundedAt,
            now: now
        )
        switch decision {
        case .skipOverlap, .skipCooldown:
            return
        case .run(let forceWallet):
            let task = Task { @MainActor in
                await self.perform(
                    trigger: trigger,
                    forceWallet: forceWallet,
                    catalog: catalog,
                    store: store,
                    alerts: alerts
                )
            }
            inFlight = task
            await task.value
            inFlight = nil
        }
    }

    private func perform(
        trigger: RefreshTrigger,
        forceWallet: Bool,
        catalog: CoinCatalog,
        store: PortfolioStore,
        alerts: AlertStore
    ) async {
        isRefreshing = true
        defer {
            isRefreshing = false
            lastCompletedAt = Date()
            backgroundedAt = nil
        }

        // Cached coins first so a relaunch is never a blank market.
        if catalog.coins.isEmpty {
            await catalog.load()
        }

        let reloadMarket = RefreshGate.shouldReloadCatalog(
            trigger: trigger, loadedOnce: catalog.loadedOnce)
        async let holdings: Void = store.refreshHoldings(forceWallet: forceWallet)
        if reloadMarket {
            async let prices: Void = catalog.reload()
            _ = await (prices, holdings)
        } else {
            await holdings
        }

        store.refreshPrices(from: catalog.spotMap)
        store.markPricesUpdated(at: catalog.lastUpdated ?? Date(), source: catalog.source)
        alerts.evaluate(spot: catalog.spotMap)

        await catalog.extendCoverage()
        store.refreshPrices(from: catalog.spotMap)
        store.markPricesUpdated(at: catalog.lastUpdated ?? Date(), source: catalog.source)

        await store.reconstructHistory(coinIDBySymbol: catalog.coinIDMap())
        store.recomputeMarketPnL()

        if !store.holdingUpdates.isEmpty {
            holdingNotice = store.holdingUpdates
        }
        store.publishWidgetSnapshot()
        DailySummary.consider(
            netWorth: store.snapshot?.netWorthUSD,
            lowestHealth: store.loanHealth.compactMap(\.healthFactor).min(),
            privacyHidden: PrivacyMode.isHidden
        )
    }
}
