import SwiftUI
import LedgerCore
#if os(iOS)
import StoreKit
#endif

struct NetWorthView: View {
    #if os(iOS)
    @Environment(\.requestReview) private var requestReview
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = PortfolioStore.live()
    @State private var catalog = CoinCatalog()
    @State private var refresher = RefreshCoordinator()
    @AppStorage(PrivacyMode.hiddenKey) private var privacyHidden = false
    @AppStorage(PrivacyMode.shakeKey) private var shakeToHide = false
    /// Light/dark override. `.system` is the default and stores nothing.
    @AppStorage("appearance") private var appearance: Appearance = .system
    /// Holdings-list cutoff. Off until the person picks one. The total is not filtered.
    @AppStorage(SmallBalancePolicy.presetKey) private var smallBalancePreset: SmallBalancePreset = .off
    @AppStorage(SmallBalancePolicy.customKey) private var smallBalanceCustom = ""
    @AppStorage(SmallBalancePolicy.showingAllKey) private var smallBalanceShowingAll = false
    @State private var alerts = AlertStore()
    @State private var showingBalance = false
    /// Coin tapped in the market list, pre-filled into the "add holding" sheet.
    @State private var pendingAsset: String?
    @State private var showingWallet = false
    @State private var showingAdd = false
    @State private var showingDebt = false
    @State private var showingImport = false
    @State private var showingHelp = false
    @State private var showingSettings = false
    /// Set when a wallet import added holdings. Consumed once the sheet is gone,
    /// so the review dialog is not asked from under the import sheet.
    @State private var askForReviewAfterImport = false
    #if DEBUG
    @State private var demoPosition: Position?
    #endif

    var body: some View {
        NavigationStack {
            Group {
                switch store.state {
                case .idle, .loading:
                    ProgressView("Loading your portfolio…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let message):
                    ContentUnavailableView(
                        "Couldn't load your accounts",
                        systemImage: "exclamationmark.triangle",
                        description: Text(message))
                case .loaded:
                    if let snapshot = store.snapshot {
                        loaded(snapshot)
                    } else {
                        emptyState
                    }
                }
            }
            .navigationTitle("Portfolio")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.paper, for: .navigationBar)
            .toolbarBackground(demoOpaqueHeader ? .visible : .automatic, for: .navigationBar)
            #endif
            #if DEBUG
            .navigationDestination(item: $demoPosition) { position in
                HoldingDetailView(
                    position: position,
                    name: position.assetID == "BTC" ? "Bitcoin" : catalog.name(for: position.assetID),
                    imageURL: catalog.imageURL(for: position.assetID),
                    coinID: position.assetID == "BTC" ? "bitcoin" : catalog.coinID(for: position.assetID),
                    alerts: alerts,
                    store: store,
                    privacyHidden: privacyHidden)
            }
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        privacyHidden.toggle()
                        store.publishWidgetSnapshot()
                    } label: {
                        Label(privacyHidden ? "Show balances" : "Hide balances",
                              systemImage: privacyHidden ? "eye.slash" : "eye")
                    }
                    .accessibilityLabel(privacyHidden ? "Show balances" : "Hide balances")
                }
                #endif
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Section("Add what you own") {
                            Button { showingBalance = true } label: {
                                Label("Add holding", systemImage: "chart.pie.fill")
                            }
                            Button { showingWallet = true } label: {
                                Label("Import from wallet", systemImage: "wallet.pass")
                            }
                            Button { showingAdd = true } label: {
                                Label("Add transaction", systemImage: "arrow.left.arrow.right")
                            }
                            Button { showingImport = true } label: {
                                Label("Import CSV…", systemImage: "square.and.arrow.down")
                            }
                        }
                        Section("Add what you owe") {
                            Button { showingDebt = true } label: {
                                Label("Add a loan", systemImage: "minus.circle")
                            }
                        }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button { showingHelp = true } label: {
                        Label("How it works", systemImage: "questionmark.circle")
                    }
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button { showingSettings = true } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
            }
            .sheet(isPresented: $showingBalance, onDismiss: { pendingAsset = nil }) {
                AddTransactionView(catalog: catalog, lockedKind: .balance,
                                   preselectedAsset: pendingAsset) { draft in
                    store.addTransaction(draft)
                    store.refreshPrices(from: catalog.spotMap)
                }
            }
            .sheet(isPresented: $showingWallet, onDismiss: considerReviewAfterImport) {
                WalletImportView(catalog: catalog, manualDebts: store.manualDebtSymbols) { drafts in
                    store.addTransactions(drafts)
                    store.refreshPrices(from: catalog.spotMap)
                    askForReviewAfterImport = !drafts.isEmpty
                }
            }
            .sheet(isPresented: $showingAdd) {
                AddTransactionView(catalog: catalog) { draft in
                    store.addTransaction(draft)
                    store.refreshPrices(from: catalog.spotMap)
                }
            }
            .sheet(isPresented: $showingDebt) {
                AddTransactionView(catalog: catalog, lockedKind: .liability) { draft in
                    store.addTransaction(draft)
                    store.refreshPrices(from: catalog.spotMap)
                }
            }
            .sheet(isPresented: $showingImport) {
                ImportView { drafts in
                    store.addTransactions(drafts)
                    store.refreshPrices(from: catalog.spotMap)
                }
            }
            .sheet(isPresented: $showingHelp) {
                HelpView()
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView(onClearAll: { store.clearAll() },
                             hasData: store.snapshot != nil,
                             ledgerEntries: { store.exportLedger() },
                             onRestoreLedger: { store.restoreLedger($0) },
                             alerts: alerts,
                             heldAssets: Array(Set((store.snapshot?.positions ?? []).filter { !$0.isLiability }.map(\.assetID))).sorted(),
                             spot: catalog.spotMap,
                             loans: store.loanHealth,
                             onPrivacyChange: { store.publishWidgetSnapshot() })
            }
            .task {
                alerts.load()
                await store.load()
                #if DEBUG
                if DemoSeed.isEnabled {
                    await openDemoScreen()
                    return
                }
                #endif
                await catalog.load()
                store.refreshPrices(from: catalog.spotMap)
                store.markPricesUpdated(at: catalog.lastUpdated ?? Date(), source: catalog.source)
                await refresher.refresh(trigger: .launch, catalog: catalog, store: store, alerts: alerts)
            }
            .onChange(of: scenePhase) { _, phase in
                #if DEBUG
                if DemoSeed.isEnabled { return }
                #endif
                if phase == .background || phase == .inactive {
                    refresher.noteBackgrounded()
                }
                if phase == .active {
                    Task {
                        await refresher.refresh(trigger: .foreground, catalog: catalog, store: store, alerts: alerts)
                    }
                }
            }
            #if os(iOS)
            .background {
                if shakeToHide {
                    ShakeDetector {
                        privacyHidden.toggle()
                        store.publishWidgetSnapshot()
                    }
                    .frame(width: 0, height: 0)
                }
            }
            #endif
        }
        .tint(Theme.amber)
        // Applied here rather than on the App scene so the MacPreview harness
        // exercises it. that harness does not compile CryptoLedgerApp.swift,
        // so anything put there is checked only by CI.
        .preferredColorScheme(appearance.colorScheme)
        .onChange(of: smallBalancePreset) { _, _ in smallBalanceShowingAll = false }
        .onChange(of: smallBalanceCustom) { _, _ in smallBalanceShowingAll = false }
    }

    /// Loan and what-if frames show the full card. The portfolio frame uses
    /// the compact summary row.
    private var demoOpaqueHeader: Bool {
        #if DEBUG
        DemoSeed.isEnabled
        #else
        false
        #endif
    }

    private var demoLoanFocus: Bool {
        #if DEBUG
        DemoSeed.isEnabled && (DemoSeed.screen == "loan" || DemoSeed.screen == "whatif")
        #else
        false
        #endif
    }

    private var demoStakingFocus: Bool {
        #if DEBUG
        DemoSeed.isEnabled && DemoSeed.screen == "staking"
        #else
        false
        #endif
    }

    private var demoFullLoanCard: Bool {
        #if DEBUG
        DemoSeed.isEnabled && (DemoSeed.screen == "loan" || DemoSeed.screen == "whatif")
        #else
        false
        #endif
    }

    private var demoShowsRewards: Bool {
        #if DEBUG
        DemoSeed.isEnabled && DemoSeed.screen == "staking"
        #else
        false
        #endif
    }

    private var demoWhatIfDrop: Double {
        #if DEBUG
        DemoSeed.isEnabled && DemoSeed.screen == "whatif" ? 0.25 : 0
        #else
        0
        #endif
    }

    /// App Store gains frame: hero Today/7d plus the Profit and loss card.
    private var demoGainsFocus: Bool {
        #if DEBUG
        DemoSeed.isEnabled && DemoSeed.screen == "gains"
        #else
        false
        #endif
    }

    /// App Store privacy frame: keep the loan card near the hero so hidden
    /// liquidation prices stay in the capture.
    private var demoPrivacyFocus: Bool {
        #if DEBUG
        DemoSeed.isEnabled && DemoSeed.screen == "privacy"
        #else
        false
        #endif
    }

    #if DEBUG
    /// Push the one screen this launch argument asked to photograph.
    /// Prices stay on the demo spots. A catalog refresh would move the dust
    /// rows across the $10 line.
    private func openDemoScreen() async {
        switch DemoSeed.screen {
        case "btc", "gains":
            if DemoSeed.screen == "btc",
               let btc = store.snapshot?.positions.first(where: { $0.assetID == "BTC" && !$0.isLiability }) {
                demoPosition = btc
            }
        case "import":
            showingWallet = true
        case "cycle":
            #if os(iOS)
            try? await Task.sleep(for: .milliseconds(700))
            InAppSafari.present(MarketCycle.page)
            #endif
        default:
            break
        }
    }
    #endif

    /// After the import sheet is gone and the new holdings are on screen.
    /// At most once per marketing version. Cancel and empty imports do not ask.
    /// The system may still decline to show a dialog. We record the version
    /// first so a second import in this version does not ask again.
    private func considerReviewAfterImport() {
        let succeeded = askForReviewAfterImport
        askForReviewAfterImport = false
        #if os(iOS)
        let version = ReviewPrompt.currentVersion()
        guard ReviewPrompt.shouldAsk(
            currentVersion: version,
            askedVersion: ReviewPrompt.askedVersion(),
            succeeded: succeeded
        ) else { return }
        ReviewPrompt.markAsked(version)
        requestReview()
        #else
        _ = succeeded
        #endif
    }

    // MARK: - Loaded

    private func loaded(_ s: PortfolioSnapshot) -> some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(spacing: 16) {
                // Prices that failed to load are called out here rather than
                // quietly valuing the portfolio at a stale or missing quote.
                PriceStatusBanner(catalog: catalog)

                if !refresher.holdingNotice.isEmpty {
                    HoldingUpdateBanner(lines: refresher.holdingNotice) {
                        refresher.clearHoldingNotice()
                    }
                }

                if !demoLoanFocus && !demoStakingFocus {
                    HeroCard(snapshot: s, points: store.historyPoints,
                             isRefreshing: refresher.isRefreshing,
                             lastUpdatedAt: store.lastUpdatedAt ?? catalog.lastUpdated,
                             usingCachedPrices: catalog.source == .cache,
                             todayPnL: store.todayPnL,
                             weekPnL: store.weekPnL,
                             privacyHidden: privacyHidden)
                }

                // Gains screenshots keep Today/7d and Profit and loss in one
                // viewport. Other screens keep the usual cards under the hero.
                if !demoGainsFocus {
                    // Under the total, not inside it. A reference the person opens
                    // on purpose. It does not read the portfolio.
                    if !demoPrivacyFocus && !demoLoanFocus && !demoStakingFocus {
                        MarketCycleCard()
                    }

                    if !demoStakingFocus {
                        ForEach(store.loanHealth) { report in
                            if demoFullLoanCard {
                                LoanStateView(report: report, privacyHidden: privacyHidden,
                                              initialDrop: demoWhatIfDrop,
                                              wstethRewards: store.wstethReward(for: report),
                                              screenshotCompact: demoWhatIfDrop > 0)
                                    .id(report.id == store.loanHealth.first?.id ? "loan" : report.id)
                            } else if report.state == .hasDebt || report.unknownReason != nil {
                                LoanSummaryRow(report: report, privacyHidden: privacyHidden,
                                               wstethRewards: store.wstethReward(for: report))
                            } else {
                                LoanStateView(report: report, privacyHidden: privacyHidden,
                                              wstethRewards: store.wstethReward(for: report))
                            }
                        }
                    }

                    if let rewards = store.wstethRewardTotal, demoShowsRewards {
                        wstethRewardsCard(rewards)
                            .id("rewards")
                    }

                    if !store.newLoans.isEmpty && !demoLoanFocus && !demoStakingFocus {
                        newLoansCard
                    }

                    if s.hasOpenQuestions && !demoLoanFocus && !demoStakingFocus {
                        reviewCard(s)
                    }

                    if !demoLoanFocus {
                        holdingsCard(s)
                            .id("holdings")
                    }
                }
                if !demoLoanFocus && !demoStakingFocus {
                    realizedCard(s)
                        .id("gains")
                }
            }
            .padding(16)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .refreshable {
            #if DEBUG
            if DemoSeed.isEnabled { return }
            #endif
            await refresher.refresh(trigger: .pullToRefresh, catalog: catalog, store: store, alerts: alerts)
        }
        .background(backdrop)
        #if DEBUG
        .onAppear { scrollDemoIfNeeded(proxy) }
        #endif
        }
    }

    #if DEBUG
    private func scrollDemoIfNeeded(_ proxy: ScrollViewProxy) {
        guard DemoSeed.isEnabled else { return }
        let target: (String, UnitPoint)? = switch DemoSeed.screen {
        case "dust": ("holdings", .top)
        case "shown": ("holdings-note", .bottom)
        case "staking": ("rewards", .top)
        case "loan", "whatif": ("loan", .top)
        default: nil
        }
        guard let target else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(target.0, anchor: target.1)
        }
    }
    #endif

    private func wstethRewardsCard(_ rewards: WstETHRewardSnapshot) -> some View {
        Card(title: "Staking rewards", systemImage: "leaf") {
            VStack(alignment: .leading, spacing: 8) {
                Text(privacyHidden ? PrivacyMode.redacted : rewards.earnedETH.formatted(.number.precision(.fractionLength(2...4))) + " ETH")
                    .font(.system(size: 28, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Theme.ink)
                if let usd = rewards.earnedUSD {
                    Text(LoanHealthText.dollars(usd, privacyHidden: privacyHidden))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(Theme.gain)
                }
                if let apr = rewards.aprPercent {
                    Text("\(apr.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US_POSIX"))))% APR")
                        .font(.subheadline)
                        .foregroundStyle(Theme.inkSecondary)
                }
            }
        }
    }

    /// Loans found on a wallet you imported, since the last import. Asked,
    /// not added: a loan you entered by hand may be the same one.
    private var newLoansCard: some View {
        Card(title: store.newLoans.count == 1 ? "New loan found" : "New loans found",
             systemImage: "minus.circle") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(store.newLoans) { p in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(p.displayName).fontWeight(.semibold)
                            Spacer()
                            PrivateFigure(text: p.netUSD.formatted(.currency(code: "USD")), hidden: privacyHidden)
                        }
                        Text(newLoanCaption(p)).font(.caption).foregroundStyle(.secondary)
                        let dup = Lending.overlap(p, manualDebts: store.manualDebtSymbols)
                        if !dup.isEmpty {
                            Text("You already added a \(dup.joined(separator: ", ")) debt by hand. If it's this loan, remove that one after adding so it isn't counted twice.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        HStack {
                            Button("Add") { store.acceptNewLoan(p) }
                                .buttonStyle(.borderedProminent)
                            Button("Not mine") { store.dismissNewLoan(p) }
                                .buttonStyle(.bordered)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private func newLoanCaption(_ p: Lending.Position) -> String {
        func side(_ legs: [Lending.Leg], _ word: String) -> String? {
            guard !legs.isEmpty else { return nil }
            return legs.map { $0.amount.formatted(.number.precision(.significantDigits(1...6))) + " " + $0.symbol }
                .joined(separator: ", ") + " " + word
        }
        return [side(p.debt, "borrowed"), side(p.collateral, "collateral")].compactMap { $0 }.joined(separator: " · ")
    }

    private var smallBalancePolicy: SmallBalancePolicy {
        SmallBalancePolicy(
            preset: smallBalancePreset,
            customUSD: UserNumber.decimal(smallBalanceCustom) ?? 0,
            showingAll: smallBalanceShowingAll
        )
    }

    private func holdingsCard(_ s: PortfolioSnapshot) -> some View {
        let positions = SmallBalanceFilter.split(s.positions, policy: smallBalancePolicy) { $0.marketValueUSD }
        let cashIsSmall = s.cashUSD > 0 && smallBalancePolicy.isUnderThreshold(s.cashUSD)
        let showCash = s.cashUSD > 0 && (!cashIsSmall || !smallBalancePolicy.hidesRows)
        let hiddenCount = positions.hiddenCount + (cashIsSmall ? 1 : 0)
        let listed = positions.visible
        return Card(title: "Holdings", systemImage: "circle.grid.2x2", trailing: {
            holdingsFilterMenu
        }) {
            VStack(alignment: .leading, spacing: 8) {
                if smallBalancePreset == .custom {
                    customCutoffField
                }
                if listed.isEmpty && !showCash {
                    if hiddenCount == 0 {
                        Text("No open positions yet. Tap ")
                            + Text(Image(systemName: "plus.circle.fill")).foregroundColor(Theme.amber)
                            + Text(" to add one.")
                    } else {
                        Text("Every holding is under the cutoff.")
                            .font(.editorial())
                            .foregroundStyle(Theme.inkSecondary)
                    }
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(listed.enumerated()), id: \.element.id) { i, p in
                            if i > 0 { Hairline() }
                            NavigationLink {
                                HoldingDetailView(position: p,
                                                  name: catalog.name(for: p.assetID),
                                                  imageURL: catalog.imageURL(for: p.assetID),
                                                  coinID: catalog.coinID(for: p.assetID),
                                                  alerts: alerts,
                                                  store: store,
                                                  privacyHidden: privacyHidden)
                            } label: {
                                HoldingRow(position: p, imageURL: catalog.imageURL(for: p.assetID),
                                           stakedWith: StakedDelegates.delegates(symbol: p.assetID, accounts: store.heldAccounts(assetID: p.assetID)),
                                           privacyHidden: privacyHidden)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    store.removeAsset(p.assetID, liability: p.isLiability)
                                } label: {
                                    Label("Remove \(p.assetID)", systemImage: "trash")
                                }
                            }
                        }
                        if showCash {
                            if !listed.isEmpty { Hairline() }
                            cashRow(s.cashUSD)
                        }
                    }
                }
                if let cutoff = smallBalancePolicy.configuredThresholdUSD {
                    hiddenBalancesRow(count: hiddenCount, threshold: cutoff)
                }
            }
        }
    }

    /// Presets live on the card. The same keys drive Settings, so either place sticks.
    private var holdingsFilterMenu: some View {
        Menu {
            Picker("Small balances", selection: $smallBalancePreset) {
                ForEach(SmallBalancePreset.allCases) { preset in
                    Text(preset.menuTitle).tag(preset)
                }
            }
        } label: {
            Image(systemName: smallBalancePolicy.hidesRows
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease.circle")
                .font(.body)
                .foregroundStyle(smallBalancePolicy.configuredThresholdUSD == nil ? Theme.inkSecondary : Theme.amber)
        }
        .accessibilityLabel(smallBalancePreset == .off ? "Small balances, off" : smallBalancePreset.menuTitle)
    }

    private var customCutoffField: some View {
        HStack(spacing: 8) {
            Text("Hide under")
                .font(.caption)
                .foregroundStyle(Theme.inkSecondary)
            TextField("Amount", text: $smallBalanceCustom)
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
                .font(.figure(15, .medium))
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 120)
            Text("USD")
                .font(.caption)
                .foregroundStyle(Theme.inkSecondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Custom cutoff in US dollars")
    }

    private func hiddenBalancesRow(count: Int, threshold: Decimal) -> some View {
        let title = SmallBalancePolicy.statusLine(
            hiddenCount: count,
            threshold: threshold,
            showingAll: smallBalanceShowingAll
        )
        return Button {
            guard count > 0 else { return }
            smallBalanceShowingAll.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: smallBalanceShowingAll ? "eye" : "eye.slash")
                    .font(.caption)
                    .foregroundStyle(Theme.amber)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(Theme.inkSecondary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if count > 0 {
                    Text(smallBalanceShowingAll ? "Hide" : "Show all")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.amber)
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
        .id("holdings-note")
        .accessibilityLabel(count > 0
            ? "\(title). \(smallBalanceShowingAll ? "Hide them again" : "Show all")"
            : title)
    }

    private func cashRow(_ cash: Decimal) -> some View {
        HStack(spacing: 12) {
            AssetBadge(symbol: "USD")
            Text("Cash").fontWeight(.medium)
            Spacer()
            PrivateFigure(text: USDFormat.display(cash), hidden: privacyHidden,
                          font: .figure(16, .medium), color: Theme.ink)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cash, \(PrivacyMode.accessibilityMoney(USDFormat.exact(cash), hidden: privacyHidden))")
    }

    private func realizedCard(_ s: PortfolioSnapshot) -> some View {
        let unrealized = UnrealizedPnLMath.aggregate(s.positions.map {
            UnrealizedHolding(costBasisUSD: $0.costBasisUSD, marketValueUSD: $0.marketValueUSD, isLiability: $0.isLiability)
        })
        return Card(title: "Profit & loss", systemImage: "chart.line.uptrend.xyaxis") {
            unrealizedBlock(unrealized)
            Hairline()
            Text("REALIZED")
                .font(.rubric(10)).tracking(0.5).foregroundStyle(Theme.inkSecondary)
            stat("Short term", s.realizedShortTermUSD)
            Hairline()
            stat("Long term", s.realizedLongTermUSD)
            Hairline()
            Picker("Cost basis", selection: $store.method) {
                ForEach(CostBasisMethod.allCases, id: \.self) { m in
                    Text(m.displayName).tag(m)
                }
            }
            .padding(.top, 2)
            Text("Changing the method moves gains between realized and unrealized. It never changes what you own.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func unrealizedBlock(_ pnl: UnrealizedPnL) -> some View {
        let up = pnl.amountUSD >= 0
        let pct = pnl.fraction.map { abs(($0 as NSDecimalNumber).doubleValue) * 100 }
        return VStack(alignment: .leading, spacing: 4) {
            Text("TOTAL UNREALIZED")
                .font(.rubric(10)).tracking(0.5).foregroundStyle(Theme.inkSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                PrivateFigure(
                    text: (up ? "+" : "-") + USDFormat.exact(abs(pnl.amountUSD)),
                    hidden: privacyHidden,
                    font: .figure(22, .medium),
                    color: up ? Theme.gain : Theme.loss
                )
                if let pct {
                    Text(privacyHidden ? PrivacyMode.redacted : "\(up ? "+" : "-")\(pct.formatted(.number.precision(.fractionLength(2))))%")
                        .font(.figure(15, .medium))
                        .monospacedDigit()
                        .foregroundStyle(up ? Theme.gain : Theme.loss)
                }
                Spacer(minLength: 0)
            }
            if let caption = pnl.missingPriceCaption {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSecondary)
            } else if pnl.pricedHoldings == 0 {
                Text("Enter a purchase price to see unrealized gain or loss.")
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSecondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(privacyHidden
            ? "Total unrealized hidden"
            : "Total unrealized \(pnl.amountUSD.formatted(.currency(code: "USD")))")
    }

    private func stat(_ label: String, _ value: Decimal) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            PrivateFigure(text: HoldingRow.signedCurrency(value), hidden: privacyHidden,
                          color: value > 0 ? Theme.gain : value < 0 ? Theme.loss : Theme.ink)
        }
        .padding(.vertical, 4)
    }

    private func reviewCard(_ s: PortfolioSnapshot) -> some View {
        let count = s.transfersNeedingReview.count + s.unpairedTransfers.count
            + s.uncoveredDisposals.count + s.unpricedAcquisitions.count
            + s.assetsMissingPrice.count
        return NavigationLink {
            ReviewQueueView(snapshot: s) { id, price in
                store.setUnitPrice(entryID: id, unitPriceUSD: price)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "questionmark.circle.fill")
                    .font(.title2).foregroundStyle(Theme.amber)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(count) item\(count == 1 ? "" : "s") \(count == 1 ? "needs" : "need") review")
                        .fontWeight(.semibold).foregroundStyle(.primary)
                    Text("Totals stay incomplete until you resolve them.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }
            .padding(16)
            .background(Theme.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Empty / onboarding

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 8) {
                    Image(systemName: "chart.pie.fill")
                        .font(.system(size: 42))
                        .foregroundStyle(Theme.amber)
                        .padding(.top, 8)
                    Text("Track your crypto net worth")
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                    Text("Start with what you have. Pick the way that is easiest. You can add more later.")
                        .font(.editorial(16))
                        .foregroundStyle(Theme.inkSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 8)

                VStack(spacing: 12) {
                    onRamp(1, "Add what you hold",
                           "Just enter how much of each coin you own. Simplest.") {
                        showingBalance = true
                    }
                    onRamp(2, "Log your buys & sells",
                           "Enter transactions to track cost basis and real gains.") {
                        showingAdd = true
                    }
                    onRamp(3, "Import a CSV",
                           "Bring your full history from an exchange. Most complete.") {
                        showingImport = true
                    }
                }

                walletImportButton

                // Live market prices, with no input required. A fresh install is
                // a working app from the first second. no sample data, nothing
                // fabricated, just the real market.
                MarketsCard(catalog: catalog) { coin in
                    pendingAsset = coin.symbol
                    showingBalance = true
                }

                MarketCycleCard()

                Text("Everything stays on your device.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }
            .padding(20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(backdrop)
    }

    /// The effortless version of step 1: paste an address, auto-fill holdings.
    private var walletImportButton: some View {
        Button {
            showingWallet = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(Theme.amber.opacity(0.14)).frame(width: 40, height: 40)
                    Image(systemName: "wallet.pass").font(.headline).foregroundStyle(Theme.amber)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Import from a wallet").font(.headline).foregroundStyle(.primary)
                    Text("Paste an address. Argus fills in step 1 for you, across chains.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.amber.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18)
                .stroke(Theme.amber.opacity(0.18), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    /// A single tap-to-start onboarding row. The number encodes a real
    /// progression. easiest first, most complete last.
    private func onRamp(_ number: Int, _ title: String, _ subtitle: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(Theme.amber.opacity(0.14))
                        .frame(width: 40, height: 40)
                    Text("\(number)")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(Theme.amber)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote).foregroundStyle(.tertiary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18)
                .stroke(Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var backdrop: some View {
        Theme.paper.ignoresSafeArea()
    }
}

// MARK: - Hero balance card

private struct HeroCard: View {
    let snapshot: PortfolioSnapshot
    let points: [NetWorthPoint]
    var isRefreshing: Bool = false
    var lastUpdatedAt: Date?
    var usingCachedPrices: Bool = false
    var todayPnL: MarketPnL?
    var weekPnL: MarketPnL?
    var privacyHidden: Bool = false

    @State private var scrubbed: NetWorthPoint?
    /// Grows with Dynamic Type, then the line shrinks rather than wrapping the total.
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 40
    @ScaledMetric(relativeTo: .body) private var deltaSize: CGFloat = 15

    private var currentValue: Double {
        scrubbed?.value ?? (snapshot.netWorthUSD as NSDecimalNumber).doubleValue
    }
    private var dateline: Date { scrubbed?.date ?? lastUpdatedAt ?? snapshot.asOf }
    private var unpricedCount: Int {
        snapshot.assetsMissingPrice.count + snapshot.unpricedAcquisitions.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 6) {
                    Circle().fill(Theme.amber).frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text("NET WORTH")
                        .font(.rubric(10))
                        .tracking(0.6)
                        .foregroundStyle(Theme.inkSecondary)
                }
                if isRefreshing {
                    UpdatingPill()
                }
                Spacer()
                Text("Updated \(dateline, format: .dateTime.hour().minute())")
                    .font(.editorial(12)).foregroundStyle(Theme.inkSecondary)
            }

            if usingCachedPrices {
                Text("Showing cached prices from the last successful update.")
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSecondary)
            }

            HStack(alignment: .top, spacing: 1) {
                Text(privacyHidden ? PrivacyMode.redacted : currentValue.formatted(.currency(code: "USD")))
                    .font(.system(size: heroSize, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(Theme.ink)
                    .minimumScaleFactor(0.5).lineLimit(1)
                    .dynamicTypeSize(.xSmall ... .accessibility2)
                    .accessibilityLabel(PrivacyMode.accessibilityMoney(
                        currentValue.formatted(.currency(code: "USD")), hidden: privacyHidden))
                if unpricedCount > 0 {
                    Text("†")
                        .font(.figure(18))
                        .foregroundStyle(Theme.amber)
                        .accessibilityLabel("Excludes unpriced assets")
                }
            }

            // Market PnL, with deposits taken out. Today and 7d sit side by
            // side so a new holding cannot masquerade as a gain.
            if todayPnL != nil || weekPnL != nil {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 12) {
                        if let todayPnL { pnlColumn("Today", todayPnL) }
                        if let weekPnL { pnlColumn("7d", weekPnL) }
                    }
                    Text("Market move, deposits excluded")
                        .font(.caption2)
                        .foregroundStyle(Theme.inkSecondary)
                }
            }

            NetWorthChart(points: points, privacyHidden: privacyHidden) { p in scrubbed = p }
                .frame(height: 148)

            allocationBar

            if unpricedCount > 0 {
                Text("† excludes \(unpricedCount) unpriced asset\(unpricedCount == 1 ? "" : "s")")
                    .font(.system(size: 11)).foregroundStyle(Theme.inkSecondary)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .animation(.snappy, value: snapshot.netWorthUSD)
    }

    private func pnlColumn(_ title: String, _ pnl: MarketPnL) -> some View {
        let up = pnl.amountUSD >= 0
        let pct = pnl.fraction.map { abs(($0 as NSDecimalNumber).doubleValue) * 100 }
        let shown = USDFormat.display(abs(pnl.amountUSD), compactAbove: 1_000)
        let amount = privacyHidden ? PrivacyMode.redacted : ((up ? "+" : "-") + shown)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.rubric(10)).tracking(0.5).foregroundStyle(Theme.inkSecondary)
            HStack(spacing: 4) {
                Image(systemName: up ? "chevron.up" : "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .accessibilityHidden(true)
                Text(amount)
                    .font(.figure(deltaSize, .medium))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .foregroundStyle(up ? Theme.gain : Theme.loss)
            if let pct {
                Text("\(up ? "+" : "-")\(pct, format: .number.precision(.fractionLength(2)))%")
                    .font(.figure(12, .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background((up ? Theme.gain : Theme.loss).opacity(0.14), in: Capsule())
                    .foregroundStyle(up ? Theme.gain : Theme.loss)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(privacyHidden
            ? "\(title) market change hidden"
            : "\(title) \(up ? "up" : "down") \(abs(pnl.amountUSD).formatted(.currency(code: "USD")))")
    }

    // 100%-stacked hairline allocation bar. Cash vs crypto.
    private var allocationBar: some View {
        let cash = max(0, (snapshot.cashUSD as NSDecimalNumber).doubleValue)
        let crypto = max(0, (snapshot.cryptoValueUSD as NSDecimalNumber).doubleValue)
        let total = cash + crypto
        return VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let gap: CGFloat = (cash > 0 && crypto > 0) ? 3 : 0
                let usable = max(0, geo.size.width - gap)
                HStack(spacing: gap) {
                    if total > 0 {
                        if crypto > 0 {
                            Capsule().fill(Theme.amber)
                                .frame(width: usable * crypto / total)
                        }
                        if cash > 0 {
                            Capsule().fill(Theme.inkSecondary)
                                .frame(width: usable * cash / total)
                        }
                    } else {
                        Capsule().fill(Theme.hairline)
                    }
                }
            }
            .frame(height: 8)

            HStack(spacing: 18) {
                legend(Theme.amber, "CRYPTO", crypto)
                legend(Theme.inkSecondary, "CASH", cash)
                Spacer()
            }
        }
    }

    private func legend(_ color: Color, _ label: String, _ value: Double) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(label).font(.rubric(10)).tracking(0.5).foregroundStyle(Theme.inkSecondary)
            Text(privacyHidden ? PrivacyMode.redacted : USDFormat.display(value, fractionDigits: 0...0))
                .font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit().foregroundStyle(Theme.ink)
                .accessibilityLabel(PrivacyMode.accessibilityMoney(value.formatted(.currency(code: "USD")), hidden: privacyHidden))
        }
    }
}

// MARK: - Holding row

private struct HoldingRow: View {
    let position: Position
    var imageURL: URL?
    /// Orchestrators / indexers this asset is delegated to (one per account).
    var stakedWith: [StakedDelegate] = []
    var privacyHidden: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            AssetBadge(symbol: position.assetID, imageURL: imageURL)
            VStack(alignment: .leading, spacing: 2) {
                Text(position.assetID).fontWeight(.semibold)
                Text(PrivacyMode.quantity(position.qty.formatted(.number.precision(.significantDigits(1...8))), hidden: privacyHidden))
                    .font(.caption).monospacedDigit().foregroundStyle(Theme.inkSecondary)
                // One row per asset, so staked ETH and wallet ETH share one
                // row. Without this line the merged total looks like a single
                // wallet balance, which is the wrong story.
                if position.isLiability {
                    Text("Debt")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if let hf = position.healthFactor {
                    Text("Health " + hf.formatted(.number.precision(.fractionLength(2))))
                        .font(.caption2)
                        .foregroundStyle(hf < 1.1 ? Theme.loss : .secondary)
                }
                // Combined on the front: one row per asset, one short line per
                // fact. The per-delegate / per-account breakdown is on the
                // detail screen this row opens.
                if stakedWith.isEmpty {
                    if !position.byAccount.isEmpty {
                        Text(position.byAccount.map(Self.accountLine).joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(Theme.inkSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    if let line = StakedDelegates.summary(stakedWith.map { (kind: $0.kind, name: $0.displayName) }) {
                        Text(line)
                            .font(.caption)
                            .foregroundStyle(Theme.inkSecondary)
                            .lineLimit(2)
                    }
                    let split = StakedDelegates.split(position.byAccount.map { (account: $0.accountID, qty: $0.qty) },
                                                      stakedAccounts: Set(stakedWith.map(\.account)))
                    if split.liquid > 0 {
                        Text("Staked " + Self.compact(split.staked) + " · Liquid " + Self.compact(split.liquid))
                            .font(.caption).monospacedDigit().foregroundStyle(Theme.inkSecondary).lineLimit(2)
                    }
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if let value = position.marketValueUSD {
                    Text(PrivacyMode.money(USDFormat.holding(position.isLiability ? -value : value), hidden: privacyHidden))
                        .font(.system(size: 16, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(Theme.ink)
                } else {
                    Text("No price").foregroundStyle(.secondary)
                }
                if let unrealized = position.unrealizedUSD {
                    Text(PrivacyMode.money(USDFormat.signedHolding(unrealized), hidden: privacyHidden))
                        .font(.caption).monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(unrealized >= 0 ? Theme.gain : Theme.loss)
                }
            }
            Image(systemName: "chevron.right")
                .font(.caption2).foregroundStyle(.tertiary).padding(.leading, 1)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(position.isLiability ? "Debt. Opens details." : "Opens details.")
    }

    private var accessibilityLabel: String {
        var parts = [position.assetID, PrivacyMode.accessibilityMoney(
            position.qty.formatted(.number.precision(.significantDigits(1...8))), hidden: privacyHidden)]
        if position.isLiability { parts.append("debt") }
        if let value = position.marketValueUSD {
            parts.append(PrivacyMode.accessibilityMoney(
                USDFormat.exact(position.isLiability ? -value : value), hidden: privacyHidden))
        } else {
            parts.append("no price")
        }
        if let unrealized = position.unrealizedUSD {
            let word = unrealized >= 0 ? "unrealized gain" : "unrealized loss"
            parts.append("\(word) \(PrivacyMode.accessibilityMoney(USDFormat.exact(abs(unrealized)), hidden: privacyHidden))")
        }
        if let hf = position.healthFactor {
            parts.append("health \(hf.formatted(.number.precision(.fractionLength(2))))")
        }
        return parts.joined(separator: ", ")
    }
    static func compact(_ q: Decimal) -> String {
        q.formatted(.number.notation(.compactName).precision(.significantDigits(1...4)))
    }

    static func accountLine(_ part: AccountQty) -> String {
        let qty = part.qty.formatted(.number.precision(.fractionLength(0...4)))
        return "\(qty) \(readableAccount(part.accountID))"
    }

    static func readableAccount(_ account: String) -> String {
        if account.hasPrefix("Wallet ") { return String(account.dropFirst(7)) }
        if let parsed = LendingAccountKey.parse(account) {
            if parsed.protocolName == "Aave V4" {
                let parts = parsed.chainLabel.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count >= 2 { return "Aave V4, \(parts[1])" }
            }
            return "\(parsed.protocolName) \(LendingAccountKey.chainName(fromChainLabel: parsed.chainLabel))"
        }
        return account
    }

    static func signedCurrency(_ value: Decimal) -> String {
        let body = value.formatted(.currency(code: "USD"))
        if value > 0 { return "+" + body }
        return body
    }
}

/// Short note when a refresh rewrote staking or wallet balances.
private struct HoldingUpdateBanner: View {
    let lines: [String]
    var onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(Theme.amber)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(lines.count == 1 ? "A balance updated" : "\(lines.count) balances updated")
                    .font(.footnote.weight(.semibold))
                ForEach(lines.prefix(3), id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button("OK", action: onDismiss)
                .font(.footnote.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(Theme.amber)
        }
        .padding(14)
        .background(Theme.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
        .task {
            try? await Task.sleep(for: .seconds(8))
            onDismiss()
        }
    }
}

/// Quiet refresh indicator next to the hero header.
private struct UpdatingPill: View {
    var body: some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
            Text("Updating...")
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Theme.amber.opacity(0.12), in: Capsule())
        .foregroundStyle(Theme.inkSecondary)
        .accessibilityLabel("Updating portfolio")
    }
}

// MARK: - Card container

struct Card<Content: View>: View {
    let title: String
    var systemImage: String?
    private let trailing: AnyView?
    private let content: Content

    init(title: String, systemImage: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.trailing = nil
        self.content = content()
    }

    init<Trailing: View>(title: String, systemImage: String? = nil, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.trailing = AnyView(trailing())
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(Theme.amber)
                        .accessibilityHidden(true)
                }
                Text(title).font(.headline).foregroundStyle(Theme.ink)
                if let trailing {
                    Spacer(minLength: 8)
                    trailing
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 20))
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Theme.hairline, lineWidth: 1))
    }
}

// MARK: - Review queue

private struct ReviewQueueView: View {
    let snapshot: PortfolioSnapshot
    /// Saves a purchase price onto an existing entry; false if it couldn't.
    let onSetPrice: (String, Decimal) -> Bool
    @State private var pricing: LedgerEntry?

    var body: some View {
        List {
            if !snapshot.assetsMissingPrice.isEmpty {
                Section {
                    ForEach(snapshot.assetsMissingPrice, id: \.self) { symbol in
                        HStack(spacing: 12) {
                            AssetBadge(symbol: symbol, size: 28)
                            Text(symbol).font(.body.weight(.medium))
                            Spacer()
                            Text("No price").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("No live price")
                } footer: {
                    Text("We couldn't fetch a current price for these, so their value isn't counted yet. Check the symbol is right, or try again when you're back online.")
                }
            }

            if !snapshot.unpricedAcquisitions.isEmpty {
                Section {
                    ForEach(snapshot.unpricedAcquisitions) { entry in
                        Button { pricing = entry } label: {
                            HStack {
                                reviewRow(entry.assetID, entry.timestamp, detail: entry.accountID)
                                Spacer()
                                Text("Add price").font(.caption.weight(.semibold))
                                    .foregroundStyle(Theme.amber)
                                Image(systemName: "chevron.right")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Missing purchase price")
                } footer: {
                    Text("These were added without a price, so they have no cost basis and are left out of realized gains. Tap one to enter what you paid; it stays put when balances refresh.")
                }
            }

            if !snapshot.uncoveredDisposals.isEmpty {
                Section {
                    ForEach(snapshot.uncoveredDisposals) { entry in
                        reviewRow(entry.assetID, entry.timestamp, detail: entry.accountID)
                    }
                } header: {
                    Text("Sold more than we have on record")
                } footer: {
                    Text("We have no earlier purchase to draw a cost basis from for these sales, so they are left out of realized gains. To fix one, tap + on the portfolio screen, choose Add transaction, and record the buy that came before it (with its price).")
                }
            }

            if !snapshot.transfersNeedingReview.isEmpty {
                Section("Possible transfers") {
                    ForEach(snapshot.transfersNeedingReview, id: \.self) { candidate in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(candidate.outbound.accountID) → \(candidate.inbound.accountID)")
                                .font(.body.weight(.medium))
                            Text("\(candidate.outbound.assetID) · \(Int(candidate.confidence * 100))% confident")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if !snapshot.unpairedTransfers.isEmpty {
                Section {
                    ForEach(snapshot.unpairedTransfers) { entry in
                        reviewRow(entry.assetID, entry.timestamp, detail: entry.accountID)
                    }
                } header: {
                    Text("No matching account")
                } footer: {
                    Text("These moved in or out without a matching entry on the other side, so Argus can't tell a transfer from a trade. To fix one, tap + on the portfolio screen, choose Add transaction, and record the other side as a buy or a sell.")
                }
            }
        }
        .navigationTitle("Review")
        .sheet(item: $pricing) { entry in
            SetPurchasePriceView(entry: entry) { price in
                onSetPrice(entry.id, price)
            }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func reviewRow(_ assetID: String, _ date: Date, detail: String) -> some View {
        HStack(spacing: 12) {
            AssetBadge(symbol: assetID, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(assetID) · \(detail)").font(.body.weight(.medium))
                Text(date, format: .dateTime.year().month().day())
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Add a purchase price to an existing entry

private struct SetPurchasePriceView: View {
    let entry: LedgerEntry
    let onSave: (Decimal) -> Bool
    @Environment(\.dismiss) private var dismiss

    enum Mode: String, CaseIterable, Identifiable {
        case perUnit = "Price per unit", total = "Total cost"
        var id: String { rawValue }
    }
    @State private var mode: Mode = .perUnit
    @State private var text = ""
    @State private var failed = false

    private var quantity: Decimal { abs(entry.qtyDelta) }

    /// USD per unit, derived from whichever field the user filled.
    private var unitPrice: Decimal? {
        guard let v = UserNumber.decimal(text), v > 0 else { return nil }
        switch mode {
        case .perUnit: return v
        case .total: return quantity > 0 ? v / quantity : nil
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Asset", value: entry.assetID)
                    LabeledContent("Account", value: entry.accountID)
                    LabeledContent("Quantity",
                                   value: quantity.formatted(.number.precision(.fractionLength(0...6))))
                    LabeledContent("Date") {
                        Text(entry.timestamp, format: .dateTime.year().month().day())
                    }
                }
                Section {
                    Picker("Enter", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TextField(mode == .perUnit ? "USD per \(entry.assetID)" : "Total USD paid",
                              text: $text)
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                    if mode == .total, let unitPrice {
                        LabeledContent("Per unit") {
                            Text(unitPrice, format: .currency(code: "USD"))
                        }
                    }
                } footer: {
                    Text(failed
                         ? "Couldn't save this one. It may come from a source Argus can't edit."
                         : "This becomes the cost basis for this lot. Later refreshes adjust the quantity but keep the total you paid.")
                }
            }
            .navigationTitle("Purchase price")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let unitPrice else { return }
                        if onSave(unitPrice) { dismiss() } else { failed = true }
                    }
                    .disabled(unitPrice == nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

#if os(iOS)
#Preview {
    NetWorthView()
}
#endif
