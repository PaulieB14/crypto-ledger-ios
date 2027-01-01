import Foundation
import Observation
import LedgerCore
#if canImport(WidgetKit)
import WidgetKit
#endif

@Observable
@MainActor
final class PortfolioStore {

    enum LoadState {
        case idle, loading, loaded, failed(String)
    }

    private(set) var state: LoadState = .idle
    private(set) var snapshot: PortfolioSnapshot?

    /// Recorded daily net-worth history. the honest source for the hero chart.
    private(set) var history: [NetWorthSnapshot] = []

    /// Backfilled history reconstructed from the ledger × real price history
    /// (session-only, never persisted; recorded snapshots override it).
    private(set) var reconstructed: [NetWorthPoint] = []

    /// Merged chart series. reconstruction fills the past, recorded snapshots
    /// are authoritative for the days they cover.
    var historyPoints: [NetWorthPoint] {
        var byDay: [Date: NetWorthPoint] = [:]
        for p in reconstructed { byDay[p.date] = p }
        for s in history { byDay[s.date] = NetWorthPoint(date: s.date, value: s.netWorthUSD) }
        let merged = byDay.values.sorted { $0.date < $1.date }
        let cleaned = NetWorthHistoryMath.cleaned(merged.map { ($0.date, $0.value) })
        return cleaned.map { NetWorthPoint(date: $0.date, value: $0.value) }
    }

    /// Symbol→id map from the last reconstruction, kept so the chart can be
    /// rebuilt when the ledger changes without waiting for the catalog again.
    private var lastCoinIDBySymbol: [String: String] = [:]

    /// Backfill the chart from the ledger × per-coin price history. Runs after
    /// the catalog loads (it needs symbol→id); safe to call again.
    func reconstructHistory(coinIDBySymbol: [String: String]) async {
        guard !coinIDBySymbol.isEmpty else { return }
        lastCoinIDBySymbol = coinIDBySymbol
        reconstructed = await NetWorthReconstruction.series(
            entries: allEntries, coinIDBySymbol: coinIDBySymbol)
    }

    /// Rebuild the chart after the ledger changes.
    ///
    /// Without this the only reconstruction happened in NetWorthView's `.task`,
    /// which fires once on appear. BEFORE the user has entered anything. A
    /// first-session user (or an App Reviewer) would add a holding and get the
    /// "Tracking since today" one-liner instead of a chart, and only see the
    /// real series after force-quitting and relaunching. The chart is the
    /// feature the App Store description leads with, so an empty one on first
    /// run reads as broken.
    private func rebuildHistoryAfterLedgerChange() {
        guard !lastCoinIDBySymbol.isEmpty else { return }
        let map = lastCoinIDBySymbol
        Task { await reconstructHistory(coinIDBySymbol: map) }
    }

    /// Count of transactions the user has entered this session (for the UI).
    private(set) var manualCount: Int = 0

    var method: CostBasisMethod = .fifo {
        didSet { recompute() }
    }

    private var sourceEntries: [LedgerEntry] = []
    private var manualEntries: [LedgerEntry] = []

    /// Working spot prices. seeded from the source in `load()`, then extended
    /// as the user adds assets. A plain `[:]` default means the `nonisolated`
    /// init never touches this main-actor-isolated property.
    private var spot: [String: Decimal] = [:]
    /// Positions the launch refresh moved, for a one-line note in the UI.
    private(set) var holdingUpdates: [String] = []
    /// When prices or holdings last landed. The hero "as of" line reads this.
    private(set) var lastUpdatedAt: Date?
    /// Where the prices behind `lastUpdatedAt` came from.
    private(set) var priceSource: PriceSource?
    private(set) var todayPnL: MarketPnL?
    private(set) var weekPnL: MarketPnL?
    /// Loans found on a watched wallet that are not in the ledger yet.
    /// Offered, never added on their own.
    private(set) var newLoans: [Lending.Position] = []
    /// One health card per Aave or Spark loan, from the latest refresh.
    private(set) var loanHealth: [LoanHealthReport] = []
    /// wstETH staking rewards, one row per account that holds wstETH.
    private(set) var wstethRewards: [WstETHRewardSnapshot] = []
    /// False until a refresh has read every tracked source in full. Snapshots
    /// are not recorded while this is false, so a partial read cannot write a
    /// cliff into the chart.
    private var readsComplete = false
    /// Lending quantity changes booked as transfers for market PnL.
    private var lendingTransfers: [PnLFlow] = LendingTransferStore.load()

    private let initialSpot: [String: Decimal]
    private let aggregator: SourceAggregator
    private let initialError: String?

    /// `nonisolated` so SwiftUI can build one in a `@State` property
    /// initializer, which runs outside the main actor's isolation even though
    /// the view body is on it.
    nonisolated init(
        sources: [any PortfolioSource],
        spot: [String: Decimal] = [:],
        initialError: String? = nil
    ) {
        self.aggregator = SourceAggregator(sources: sources)
        self.initialSpot = spot
        self.initialError = initialError
    }

    /// A fresh, empty portfolio. the real app entry point. No demo data: a
    /// brand-new install opens at $0 and restores only the transactions the user
    /// entered themselves.
    nonisolated static func live() -> PortfolioStore {
        PortfolioStore(sources: [])
    }

    // PortfolioStore.fixtures() was deleted 2026-08-18. It built a store from
    // LedgerCore's fixtures.json. invented holdings. and had ZERO call sites,
    // but it was the last thing in the app target that could construct a
    // fabricated portfolio. The App Review Board reinstated this app on a
    // written statement that every path to fabricated data was gone; leaving a
    // dormant constructor around made that statement narrowly untrue.
    //
    // fixtures.json itself stays in LedgerCore: KnownAnswerTests loads it, and
    // it is inert data with no remaining code path in the shipped app.

    func load() async {
        if let initialError {
            state = .failed(initialError)
            return
        }
        #if DEBUG
        // In memory only. prepareLaunchState already required the launch argument,
        // and the saves below refuse to touch the on-device files.
        if DemoSeed.isEnabled {
            state = .loading
            spot = DemoSeed.spots
            manualEntries = DemoSeed.entries()
            manualCount = manualEntries.count
            sourceEntries = []
            history = DemoSeed.history(endingAt: DemoSeed.illustrativeNetWorth)
            loanHealth = DemoSeed.loanReports()
            wstethRewards = DemoSeed.wstethRewards()
            lastUpdatedAt = Date()
            priceSource = .coinGecko
            recompute()
            state = .loaded
            return
        }
        #endif
        spot = initialSpot
        history = Self.cleanedHistory(SnapshotStore.load())
        SnapshotStore.save(history)
        // Restore transactions the user entered in previous sessions, and seed
        // a fallback price from each so restored holdings show a value before
        // the live price refresh lands. Cached holdings stay on screen while
        // the live refresh runs.
        manualEntries = LedgerStore.load()
        manualCount = manualEntries.count
        for e in manualEntries where e.assetID != "USD" {
            if let p = e.unitPriceUSD, p > 0, spot[e.assetID] == nil { spot[e.assetID] = p }
        }
        if !manualEntries.isEmpty {
            recompute()
            state = .loaded
            lastUpdatedAt = history.last?.date
        } else {
            state = .loading
        }
        do {
            sourceEntries = try await aggregator.loadAll()
            recompute()
            state = .loaded
        } catch {
            // Even if the demo source fails, the user's own persisted entries stand.
            recompute()
            state = manualEntries.isEmpty ? .failed(error.localizedDescription) : .loaded
        }
    }

    /// Append a user-entered transaction and re-derive everything. Additive and
    /// immutable-friendly: nothing is edited, the portfolio is just re-folded.
    func addTransaction(_ draft: TransactionDraft) {
        let new = draft.makeEntries()
        guard !new.isEmpty else { return }
        manualEntries.append(contentsOf: new)
        manualCount += 1
        if let seed = draft.spotSeed, spot[seed.asset] == nil {
            spot[seed.asset] = seed.price
        }
        recompute()
        state = .loaded
        LedgerStore.save(manualEntries)
        rebuildHistoryAfterLedgerChange()
    }

    /// Give an existing acquisition a purchase price (from the Review queue).
    /// Only the price changes; id, account, quantity and provenance stay, so
    /// refresh reconcile still matches it and carries the basis forward.
    /// Returns false if the entry isn't a user/imported ledger entry.
    @discardableResult
    func setUnitPrice(entryID: String, unitPriceUSD: Decimal) -> Bool {
        guard unitPriceUSD > 0,
              let updated = manualEntries.settingUnitPrice(unitPriceUSD, forEntry: entryID)
        else { return false }
        manualEntries = updated
        recompute()
        state = .loaded
        LedgerStore.save(manualEntries)
        rebuildHistoryAfterLedgerChange()
        return true
    }

    /// Bulk-append transactions (e.g. a CSV import) and re-derive once.
    /// Add a loan the launch refresh found.
    func acceptNewLoan(_ p: Lending.Position) {
        newLoans.removeAll { $0.id == p.id }
        Lending.rememberContracts(for: p)
        addTransactions(Lending.drafts(for: p) { [spot] in spot[$0.uppercased()] })
    }

    func dismissNewLoan(_ p: Lending.Position) {
        newLoans.removeAll { $0.id == p.id }
        HoldingsRefresh.dismissLoan(p.id)
    }

    /// Debt symbols entered by hand, for the "counted twice?" warning.
    var manualDebtSymbols: Set<String> {
        Set(manualEntries.filter { $0.kind == .liability && !LendingAccountKey.isImported($0.accountID) }.map(\.assetID))
    }

    func addTransactions(_ drafts: [TransactionDraft]) {
        guard !drafts.isEmpty else { return }
        for d in drafts {
            manualEntries.append(contentsOf: d.makeEntries())
            if let seed = d.spotSeed, spot[seed.asset] == nil { spot[seed.asset] = seed.price }
        }
        manualCount += drafts.count
        recompute()
        state = .loaded
        LedgerStore.save(manualEntries)
        rebuildHistoryAfterLedgerChange()
    }

    /// Bring imported positions up to date: staked amounts, wallet balances, and
    /// prices for tokens the CoinGecko catalog cannot see.
    ///
    /// Deliberately runs after `load()` has already rendered. A vault query is
    /// quick but a token scan crosses twelve explorers, and none of it should sit
    /// between the user and their portfolio. Everything here degrades to "leave
    /// the stored numbers alone" rather than to zero.
    func refreshHoldings(forceWallet: Bool = false) async {
        var updates: [String] = []
        let start = manualEntries

        // Staking, loans, and the wallet scan do not share accounts, so the
        // reads run together. Results are applied in a fixed order afterward.
        async let stakedTask = HoldingsRefresh.reconcile(entries: start)
        async let lendingTask = HoldingsRefresh.reconcileLending(entries: start)
        async let walletTask = HoldingsRefresh.reconcileWallet(entries: start, force: forceWallet)
        async let pricesTask = TokenRegistry.spotMap()
        let staked = await stakedTask
        let lending = await lendingTask
        let wallet = await walletTask
        let contractPrices = await pricesTask

        if !staked.isEmpty {
            // Staking rewrite is keyed by vault account. Take those accounts
            // from the staking result and leave every other account as it is.
            manualEntries = Self.replaceAccounts(in: manualEntries, with: staked.entries, where: { account in
                staked.changed.contains { $0.account == account }
            })
            updates += staked.changed.map(Self.describe)
        }

        let loans = lending.result
        newLoans = lending.newLoans
        if lending.readAny {
            // Unknown first (it needs a look), then riskiest, then loans with no debt.
            func rank(_ r: LoanHealthReport) -> Decimal {
                switch r.state {
                case .unknown: return -1
                case .hasDebt: return r.healthFactor ?? 0
                case .supplyOnly: return Decimal(Int.max)
                case .hidden: return Decimal(Int.max)
                }
            }
            loanHealth = lending.health.sorted { rank($0) < rank($1) }
            // Local alerts, if the user turned any on. Same states as the screen.
            LoanAlertChecker.process(reports: lending.health, closed: lending.closed)
        }
        if !loans.isEmpty {
            let protocols = LendingAccountKey.protocols
            manualEntries = Self.replaceAccounts(in: manualEntries, with: loans.entries, where: { account in
                protocols.contains { account.hasPrefix($0 + " ") }
            })
            updates += loans.changed.map(Self.describe)
        }

        if !wallet.isEmpty {
            manualEntries = Self.replaceAccounts(in: manualEntries, with: wallet.entries, where: { $0.hasPrefix("Wallet 0x") })
            updates += wallet.changed.map(Self.describe)
        }

        // Prices for the long tail. Merged on top of the catalog rather than
        // under it, because a contract-addressed quote beats a symbol match.
        for (symbol, price) in contractPrices where price > 0 { spot[symbol] = price }

        recordLendingTransfers(before: start, after: manualEntries)

        holdingUpdates = updates
        if !updates.isEmpty {
            manualCount = manualEntries.count
            LedgerStore.save(manualEntries)
            rebuildHistoryAfterLedgerChange()
        }
        if !updates.isEmpty || !contractPrices.isEmpty {
            recompute()
            state = .loaded
            lastUpdatedAt = Date()
        } else {
            recompute()
        }
        let pricesReady = snapshot?.assetsMissingPrice.isEmpty ?? false
        readsComplete = staked.complete && lending.complete && wallet.complete && pricesReady
        if readsComplete { recordSnapshot() }
        let lots = WstETHRewards.amounts(in: manualEntries.map {
            (account: $0.accountID, asset: $0.assetID, quantity: $0.qtyDelta,
             liability: $0.kind == .liability, date: $0.timestamp)
        })
        wstethRewards = await WstETHRewards.refresh(lots: lots, ethPriceUSD: spot["ETH"])
        publishWidgetSnapshot()
    }

    func wstethReward(for report: LoanHealthReport) -> WstETHRewardSnapshot? {
        wstethRewards.first { $0.account == report.id }
    }

    var wstethRewardTotal: WstETHRewardSnapshot? {
        WstETHRewards.total(wstethRewards)
    }

    /// Keep `base` except for accounts the refresh rewrote.
    private static func replaceAccounts(
        in base: [LedgerEntry],
        with updated: [LedgerEntry],
        where matches: (String) -> Bool
    ) -> [LedgerEntry] {
        let kept = base.filter { !matches($0.accountID) }
        let rewritten = updated.filter { matches($0.accountID) }
        return (kept + rewritten).sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
    }

    /// Hand net worth and the lowest health factor to the widget.
    func publishWidgetSnapshot() {
        LoanHealthSnapshot(
            loans: loanHealth.compactMap(\.snapshotLoan),
            updatedAt: lastUpdatedAt ?? Date(),
            supplyOnly: loanHealth.filter { $0.suppliedUSD != nil }.count,
            netWorthUSD: snapshot?.netWorthUSD,
            privacyHidden: PrivacyMode.isHidden
        ).save()
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    func markPricesUpdated(at date: Date, source: PriceSource?) {
        lastUpdatedAt = date
        priceSource = source
        // Cached catalog prices mean the live price read failed. Do not
        // record that book as today's net worth.
        if source == .cache { readsComplete = false }
        recomputeMarketPnL()
    }

    func recomputeMarketPnL() {
        guard let snap = snapshot else {
            todayPnL = nil
            weekPnL = nil
            return
        }
        let points = historyPoints.map { (date: $0.date, value: Decimal($0.value)) }
        let flows = allEntries.map {
            PnLFlow(timestamp: $0.timestamp, assetID: $0.assetID, qtyDelta: $0.qtyDelta,
                    isLiability: $0.kind == .liability, unitPriceUSD: $0.unitPriceUSD)
        } + lendingTransfers
        todayPnL = MarketPnLMath.today(
            currentNetWorth: snap.netWorthUSD, points: points, flows: flows, spot: spot)
        weekPnL = MarketPnLMath.week(
            currentNetWorth: snap.netWorthUSD, points: points, flows: flows, spot: spot)
    }

    private static func describe(_ c: (account: String, from: Decimal, to: Decimal)) -> String {
        let f = { (d: Decimal) in d.formatted(.number.precision(.fractionLength(0...6))) }
        return "\(c.account): \(f(c.from)) → \(f(c.to))"
    }

    /// Merge live spot prices (e.g. from CoinGecko) and re-derive valuations.
    func refreshPrices(from map: [String: Decimal]) {
        guard !map.isEmpty else { return }
        for (symbol, price) in map where price > 0 { spot[symbol] = price }
        recompute()
    }

    /// Remove a holding entirely: every manual entry for the asset plus the
    /// paired cash legs of its trades (matched by `groupID`). Immutable-friendly
    ///. nothing is edited, the deleted facts are simply dropped and the
    /// portfolio re-folded. Demo/source entries aren't touched.
    func removeAsset(_ assetID: String, liability: Bool = false) {
        let groups = Set(manualEntries.filter {
            $0.assetID == assetID && ($0.kind == .liability) == liability
        }.compactMap(\.groupID))
        let before = manualEntries.count
        manualEntries.removeAll { e in
            let sameKind = (e.kind == .liability) == liability
            return sameKind && (e.assetID == assetID || (e.groupID.map(groups.contains) ?? false))
        }
        guard manualEntries.count != before else { return }
        manualCount = manualEntries.count
        recompute()
        state = .loaded
        LedgerStore.save(manualEntries)
        rebuildHistoryAfterLedgerChange()
    }

    /// Edit a debt row. Only the part the user entered is replaced; legs
    /// imported from a lending protocol keep their amount, because the next
    /// refresh would put the on-chain amount back anyway, and merging the
    /// two under one account would either drop the manual debt or stop the
    /// loan refreshing. The price applies to both.
    func setDebt(assetID: String, manualQuantity: Decimal, unitPriceUSD: Decimal) {
        let sym = assetID.uppercased()
        let isMine: (LedgerEntry) -> Bool = { $0.kind == .liability && $0.assetID == sym }
        let manual = manualEntries.filter { isMine($0) && !LendingAccountKey.isImported($0.accountID) }
        let account = manual.first?.accountID ?? "Manual"
        manualEntries = manualEntries.compactMap { e in
            guard isMine(e) else { return e }
            guard LendingAccountKey.isImported(e.accountID) else { return nil }
            return LedgerEntry(
                id: e.id, sourceID: e.sourceID, externalRef: e.externalRef,
                timestamp: e.timestamp, accountID: e.accountID, assetID: e.assetID,
                qtyDelta: e.qtyDelta, kind: e.kind, unitPriceUSD: unitPriceUSD,
                groupID: e.groupID, transferGroupID: e.transferGroupID,
                healthFactor: e.healthFactor)
        }
        if manualQuantity > 0 {
            var d = TransactionDraft()
            d.kind = .liability
            d.asset = sym
            d.account = account
            d.date = manual.map(\.timestamp).min() ?? .now
            d.quantityText = UserNumber.text(manualQuantity)
            d.priceText = UserNumber.text(unitPriceUSD)
            manualEntries.append(contentsOf: d.makeEntries())
        }
        manualCount = manualEntries.count
        recompute()
        state = .loaded
        LedgerStore.save(manualEntries)
        rebuildHistoryAfterLedgerChange()
    }

    /// Replace a holding outright. set its quantity and cost basis to new
    /// values. Implemented by dropping the asset's manual entries (and paired
    /// cash legs) and recording one balance fact, so editing is clean for the
    /// common single-holding case. A holding built from many transactions is
    /// consolidated into this one.
    func setHolding(assetID: String, quantity: Decimal, unitCostUSD: Decimal, liability: Bool = false) {
        let sym = assetID.uppercased()
        let existing = manualEntries.filter { $0.assetID == sym && ($0.kind == .liability) == liability }
        let account = existing.first?.accountID ?? "Manual"
        let health = existing.compactMap(\.healthFactor).first
        let groups = Set(existing.compactMap(\.groupID))
        manualEntries.removeAll { e in
            let sameKind = (e.kind == .liability) == liability
            return sameKind && (e.assetID == sym || (e.groupID.map(groups.contains) ?? false))
        }
        if quantity > 0 {
            var d = TransactionDraft()
            // Editing a loan must not turn the debt into a holding.
            d.kind = liability ? .liability : .balance
            d.asset = sym
            d.account = account
            d.healthFactor = liability ? health : nil
            d.quantityText = UserNumber.text(quantity)
            d.priceText = UserNumber.text(unitCostUSD)
            manualEntries.append(contentsOf: d.makeEntries())
        }
        manualCount = manualEntries.count
        recompute()
        state = .loaded
        LedgerStore.save(manualEntries)
        rebuildHistoryAfterLedgerChange()
    }

    /// Wipe every transaction the user entered (and any loaded sample data),
    /// back to a clean $0 slate.
    func clearAll() {
        manualEntries = []
        sourceEntries = []
        manualCount = 0
        reconstructed = []
        // Recorded snapshots too, and the file behind them.
        //
        // Clearing used to reset the ledger and the reconstruction but leave
        // networth_history.json untouched. and because snapshots are
        // AUTHORITATIVE over reconstruction in historyPoints, the old chart
        // survived a wipe and could never be got rid of from inside the app.
        //
        // The correctness half is minor. The privacy half is not: a
        // net-worth-per-day series is the most revealing thing this app
        // derives. it says what you were worth and when. and the button
        // promises to remove every holding and transaction from the device.
        // Leaving the shape of someone's money behind after they asked for a
        // wipe is not a defensible reading of that promise.
        history = []
        SnapshotStore.clear()
        lendingTransfers = []
        LendingTransferStore.clear()
        readsComplete = false
        loanHealth = []
        wstethRewards = []
        todayPnL = nil
        weekPnL = nil
        publishWidgetSnapshot()
        recompute()
        state = .loaded
        LedgerStore.save(manualEntries)
    }

    /// The entries file, for the user to keep a copy. Not the CSV trade format.
    func exportLedger() -> [LedgerEntry] { manualEntries }

    /// Replace the on-device ledger with a file this app previously exported.
    /// Recorded net-worth snapshots are cleared: they described the old ledger,
    /// and a restore that left them in place would draw someone else's chart.
    /// Accounts that currently hold a positive quantity of `assetID` in the
    /// ledger. used to show only delegates that are still held.
    func heldAccounts(assetID: String) -> Set<String> {
        var qty: [String: Decimal] = [:]
        for e in manualEntries where e.assetID == assetID.uppercased() { qty[e.accountID, default: 0] += e.qtyDelta }
        return Set(qty.filter { $0.value > 0 }.keys)
    }

    func restoreLedger(_ entries: [LedgerEntry]) {
        manualEntries = entries
        sourceEntries = []
        manualCount = entries.count
        reconstructed = []
        history = []
        SnapshotStore.clear()
        lendingTransfers = []
        LendingTransferStore.clear()
        readsComplete = false
        for e in entries where e.assetID != "USD" {
            if let p = e.unitPriceUSD, p > 0 { spot[e.assetID] = p }
        }
        recompute()
        state = .loaded
        LedgerStore.save(manualEntries)
        rebuildHistoryAfterLedgerChange()
    }

    private var allEntries: [LedgerEntry] {
        (sourceEntries + manualEntries).sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
    }

    private func recompute() {
        let entries = allEntries
        guard !entries.isEmpty else { snapshot = nil; return }
        snapshot = PortfolioEngine(method: method).snapshot(entries: entries, spot: spot)
        recordSnapshot()
        recomputeMarketPnL()
    }

    /// Record (or update) today's net-worth snapshot. one honest point per
    /// calendar day, kept current with the latest value seen that day.
    private static func cleanedHistory(_ snaps: [NetWorthSnapshot]) -> [NetWorthSnapshot] {
        let kept = Set(NetWorthHistoryMath.cleaned(snaps.map { ($0.date, $0.netWorthUSD) }).map(\.date))
        return snaps.filter { kept.contains($0.date) }
    }

    /// Book loan quantity changes as transfers. The reconciler keeps the
    /// original entry timestamp, so a V3 close or a V4 open would otherwise
    /// look like a market move.
    private func recordLendingTransfers(before: [LedgerEntry], after: [LedgerEntry]) {
        func balances(_ entries: [LedgerEntry]) -> [MarketPnLMath.LendingBalance] {
            var qty: [String: MarketPnLMath.LendingBalance] = [:]
            for entry in entries where LendingAccountKey.isImported(entry.accountID) {
                let key = "\(entry.accountID)\u{1}\(entry.assetID)\u{1}\(entry.kind == .liability)"
                let signed = entry.qtyDelta
                if var row = qty[key] {
                    row.qty += signed
                    qty[key] = row
                } else {
                    qty[key] = MarketPnLMath.LendingBalance(
                        account: entry.accountID, assetID: entry.assetID,
                        qty: signed, isLiability: entry.kind == .liability)
                }
            }
            return Array(qty.values)
        }
        var prices = spot
        for entry in after {
            if let price = entry.unitPriceUSD, price > 0 { prices[entry.assetID] = price }
        }
        let flows = MarketPnLMath.lendingTransferFlows(
            before: balances(before), after: balances(after), at: Date(), prices: prices)
        guard !flows.isEmpty else { return }
        lendingTransfers.append(contentsOf: flows)
        LendingTransferStore.save(lendingTransfers)
    }

    private func recordSnapshot() {
        guard readsComplete, let snap = snapshot, snap.assetsMissingPrice.isEmpty else { return }
        let nw = (snap.netWorthUSD as NSDecimalNumber).doubleValue
        let cash = (snap.cashUSD as NSDecimalNumber).doubleValue
        let crypto = (snap.cryptoValueUSD as NSDecimalNumber).doubleValue
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let today = cal.startOfDay(for: Date())
        let point = NetWorthSnapshot(date: today, netWorthUSD: nw, cashUSD: cash, cryptoUSD: crypto)
        if let last = history.last, cal.isDate(last.date, inSameDayAs: today) {
            history[history.count - 1] = point
        } else {
            history.append(point)
        }
        SnapshotStore.save(history)
    }
}
