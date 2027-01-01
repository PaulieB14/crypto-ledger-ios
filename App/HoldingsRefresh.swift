import Foundation
import LedgerCore

/// Keeps imported positions current. staked and held alike.
///
/// THE PROBLEM THIS SOLVES
/// A vault deposit imports as an ordinary balance entry, and ledger entries are
/// immutable. so the number freezes at the moment you added it while the vault
/// keeps earning. A week later the app quietly understates the position, and
/// re-importing to catch up does not fix it, it doubles it. That is the worst
/// shape a bug can have: silent, growing, and made worse by the obvious remedy.
///
/// WHAT IT DOES INSTEAD
/// On launch, re-ask StakeWise for the addresses you imported from and rewrite
/// each vault's entry to the current amount. Not append. rewrite, keyed on the
/// account label the import wrote ("StakeWise Data Nexus"), which is the same
/// key the portfolio uses to tell staked ETH from wallet ETH.
///
/// Total cost basis is carried across unchanged, so growth arrives at zero cost
/// (the conservative reading: rewards you did not pay for) and any basis you
/// edited by hand survives the refresh. No sale is ever synthesised. a vault
/// shrinking means you withdrew, and the ETH shows up in your wallet instead, so
/// booking a disposal here would invent a taxable event that did not happen.
///
/// It only ever updates positions already in the ledger. Deleting a staking
/// holding is a decision, and a background refresh must not overturn it by
/// silently putting the row back.
enum HoldingsRefresh {

    /// A full token scan crosses twelve explorers, so it is throttled. Staking is
    /// two GraphQL calls and runs every launch. Twelve minutes keeps a return
    /// to the app honest without scanning on every glance.
    static let walletScanInterval: TimeInterval = 12 * 60
    private static let lastScanKey = "argus.wallet.lastScan"


    /// Addresses whose staking positions are worth re-checking. Written at
    /// import; read on every launch.
    private static let addressesKey = "argus.staking.addresses"

    static func remember(address: String) {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard a.hasPrefix("0x"), a.count == 42 else { return }
        var all = UserDefaults.standard.stringArray(forKey: addressesKey) ?? []
        guard !all.contains(a) else { return }
        all.append(a)
        UserDefaults.standard.set(all, forKey: addressesKey)
        // A newly watched address has never been scanned, so clear the throttle
        // and let the next refresh run immediately. This also covers the upgrade
        // path: someone who imported before the watchlist existed has to import
        // again to be registered, which double-counts their holdings. and the
        // refresh rewrites them to the on-chain balance, undoing it. Leaving the
        // throttle in place would leave them looking twice as rich for an hour.
        UserDefaults.standard.removeObject(forKey: lastScanKey)
    }

    static var watchedAddresses: [String] {
        UserDefaults.standard.stringArray(forKey: addressesKey) ?? []
    }

    static func forget(address: String) {
        let a = address.lowercased()
        UserDefaults.standard.set(watchedAddresses.filter { $0 != a }, forKey: addressesKey)
    }

    /// What a refresh changed, so the caller can decide whether to persist and
    /// whether to say anything to the user.
    struct Result: Sendable {
        var entries: [LedgerEntry]
        var changed: [(account: String, from: Decimal, to: Decimal)] = []
        /// False when a tracked source failed or answered only in part.
        var complete: Bool = true
        var isEmpty: Bool { changed.isEmpty }
    }

    /// Rewrite staking entries in `entries` to match the vaults' current
    /// amounts. Pure: hands back a new array and a description of what moved.
    ///
    /// Returns the input untouched when no address is watched, when StakeWise
    /// cannot be reached, or when nothing has drifted. all three are "leave the
    /// ledger alone", and none of them are errors worth interrupting a launch for.
    static func reconcile(entries: [LedgerEntry]) async -> Result {
        let addresses = watchedAddresses
        guard !addresses.isEmpty else { return Result(entries: entries) }

        var live: [String: StakingPosition] = [:]   // accountID -> position
        var complete = true
        for address in addresses {
            // nil means unreachable. Treating that as "you hold nothing" would
            // zero out real positions on a flaky connection, so it is skipped.
            guard let positions = await Staking.positions(address: address) else {
                complete = false
                continue
            }
            for p in positions { live["\(p.protocolName) \(p.vaultName)"] = p }
        }
        guard !live.isEmpty else { return Result(entries: entries, complete: complete) }

        var out = entries
        var changed: [(String, Decimal, Decimal)] = []

        for (account, position) in live {
            let mine = out.enumerated().filter {
                $0.element.accountID == account && $0.element.assetID == position.symbol.uppercased()
            }
            // Never create. An absent position was never imported, or was
            // deliberately deleted; both mean "not mine to add".
            guard !mine.isEmpty else { continue }

            let current = mine.reduce(Decimal(0)) { $0 + $1.element.qtyDelta }
            guard current > 0 else { continue }
            // Vault amounts move every block. Only rewrite on a difference big
            // enough to matter, or every launch rewrites the ledger for dust.
            let drift = position.amount > current ? position.amount - current : current - position.amount
            guard drift > Decimal(string: "0.0000001")! else { continue }

            // Carry total basis across, so growth lands at zero cost and a
            // hand-edited basis is not overwritten by a background task.
            let basis = mine.reduce(Decimal(0)) { sum, e in
                sum + (e.element.unitPriceUSD.map { $0 * e.element.qtyDelta } ?? 0)
            }
            let unitCost = position.amount > 0 ? basis / position.amount : 0
            let template = mine[0].element

            let indices = Set(mine.map(\.offset))
            out = out.enumerated().filter { !indices.contains($0.offset) }.map(\.element)
            out.append(LedgerEntry(
                id: template.id,
                sourceID: template.sourceID,
                externalRef: "\(position.protocolName.lowercased().replacingOccurrences(of: " ", with: "-"))-\(position.chain)-\(position.vaultAddress)",
                timestamp: template.timestamp,
                accountID: account,
                assetID: position.symbol.uppercased(),
                qtyDelta: position.amount,
                kind: template.kind,
                unitPriceUSD: unitCost > 0 ? unitCost : template.unitPriceUSD))

            changed.append((account, current, position.amount))
        }

        return Result(entries: out.sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) },
                      changed: changed.map { (account: $0.0, from: $0.1, to: $0.2) },
                      complete: complete)
    }
}

extension HoldingsRefresh {

    /// Rewrite wallet holdings to their current on-chain balances.
    ///
    /// The same freeze that hits vaults hits rebasing tokens: stake.link's stLINK
    /// pays its yield by increasing your balance, so an imported number goes
    /// stale exactly like a StakeWise deposit does. Ordinary ERC-20s drift too,
    /// just for the ordinary reason that you moved some.
    ///
    /// Only entries the wallet import wrote are touched. matched on the
    /// "Wallet 0x…" account label. Anything you typed yourself, or edited (which
    /// rewrites the account to "Manual"), is left exactly as you left it. As with
    /// staking, positions are never created: a token you removed stays removed.
    ///
    /// Throttled, and skipped entirely when no chain could be reached, because
    /// "the network is down" and "you sold everything" produce identical empty
    /// scans and only one of them should rewrite a ledger.
    static func reconcileWallet(entries: [LedgerEntry], force: Bool = false) async -> Result {
        let addresses = watchedAddresses
        guard !addresses.isEmpty else { return Result(entries: entries) }

        if !force {
            let last = UserDefaults.standard.double(forKey: lastScanKey)
            guard Date().timeIntervalSince1970 - last > walletScanInterval else {
                return Result(entries: entries)
            }
        }

        var live: [String: [String: Decimal]] = [:]   // account -> symbol -> qty
        var contracts: [String: (chain: String, contract: String)] = [:]
        var reachedAny = false
        var complete = true
        for address in addresses {
            let account = walletAccount(for: address)
            let scan = await WalletImporter.fetch(address: address, chains: Array(WalletChain.allCases))
            if !scan.reachedEveryChain { complete = false }
            guard scan.reachedAnyChain else { continue }
            reachedAny = true

            // Only count what the import would have counted. A scan returns every
            // token ever airdropped at an address, including deliberate fakes. 
            // and summing raw symbols would let a worthless contract calling
            // itself "ETH" quietly inflate a real ETH balance. Having a
            // confident price is the same bar the import applies, and a
            // counterfeit cannot clear it.
            let priced = await LlamaPrices.prices(for: scan.holdings)
            for h in scan.holdings {
                // Natives are the chain's own coin, not a contract, so nothing
                // can impersonate them and they need no price to be trusted. 
                // which is just as well, since the explorer supplies no rate for
                // them and DefiLlama is only asked about contracts.
                guard h.contract == "native" || priced[h.id] != nil || h.priceUSD != nil
                else { continue }
                let symbol = h.symbol.uppercased()
                live[account, default: [:]][symbol, default: 0] += h.quantity
                if contracts[symbol] == nil, h.contract != "native" {
                    contracts[symbol] = (h.chain, h.contract)
                }
            }
        }
        guard reachedAny else { return Result(entries: entries, complete: false) }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastScanKey)

        var out = entries
        var changed: [(String, Decimal, Decimal)] = []

        // Only assets already in the ledger under a wallet account are eligible.
        let walletEntries = entries.filter { $0.accountID.hasPrefix("Wallet 0x") }
        let eligible = Set(walletEntries.map { "\($0.accountID)\u{1}\($0.assetID)" })

        // Remember contracts for held symbols only. Registering all 177 tokens a
        // scan returns would grow without bound and reprice things nobody owns.
        for asset in Set(walletEntries.map(\.assetID)) {
            if let c = contracts[asset] {
                TokenRegistry.remember(symbol: asset, chain: c.chain, contract: c.contract)
            }
        }

        for key in eligible {
            let parts = key.split(separator: "\u{1}", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let (account, asset) = (parts[0], parts[1])
            // A symbol absent from a scan that DID reach its chains is a genuine
            // zero. the tokens are gone. Rewriting to zero would drop the row,
            // which is right, but it is also what a partial scan looks like, so
            // the safer read is to leave it and let the user remove it.
            guard let fresh = live[account]?[asset] else { continue }

            let mine = out.enumerated().filter {
                $0.element.accountID == account && $0.element.assetID == asset
            }
            guard !mine.isEmpty else { continue }
            let current = mine.reduce(Decimal(0)) { $0 + $1.element.qtyDelta }
            guard current > 0 else { continue }

            let drift = fresh > current ? fresh - current : current - fresh
            // Relative threshold: dust on a million-token balance is not dust on
            // a fractional one.
            guard drift * 10_000 > current else { continue }

            let basis = mine.reduce(Decimal(0)) { sum, e in
                sum + (e.element.unitPriceUSD.map { $0 * e.element.qtyDelta } ?? 0)
            }
            let unitCost = fresh > 0 ? basis / fresh : 0
            let template = mine[0].element
            let indices = Set(mine.map(\.offset))
            out = out.enumerated().filter { !indices.contains($0.offset) }.map(\.element)
            out.append(LedgerEntry(
                id: template.id,
                sourceID: template.sourceID,
                externalRef: template.externalRef,
                timestamp: template.timestamp,
                accountID: account,
                assetID: asset,
                qtyDelta: fresh,
                kind: template.kind,
                unitPriceUSD: unitCost > 0 ? unitCost : template.unitPriceUSD))
            changed.append((("\(account) \(asset)"), current, fresh))
        }

        return Result(entries: out.sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) },
                      changed: changed.map { (account: $0.0, from: $0.1, to: $0.2) },
                      complete: complete)
    }

    /// The one place a wallet account label is built.
    ///
    /// Lowercased deliberately. The import sees the address as the user typed it
    /// and the refresh sees it as stored, so any case-sensitive derivation would
    /// produce two different labels for one wallet. "Wallet 0xAbCd…" on import,
    /// "Wallet 0xabcd…" on refresh. and the reconcile would silently match
    /// nothing at all. Checksummed addresses are the normal case, so this would
    /// be the normal outcome.
    static func walletAccount(for address: String) -> String {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard a.count >= 10 else { return "Wallet" }
        return "Wallet \(a.prefix(6))…\(a.suffix(4))"
    }
}

extension HoldingsRefresh {

    /// Rewrite loan entries to the protocol's current collateral and debt.
    ///
    /// Debt is not a vault. StakeWise growth keeps total basis constant so the
    /// new units arrive at zero cost. that would turn interest you owe into a
    /// gain. A liability keeps its unit price (whatever you edited it to) and
    /// only the quantity changes, so owing more reduces net worth and opens no lot.
    ///
    /// Collateral does use the vault rule: supply yield is units you did not
    /// pay for. Receipt tokens are not rewritten here; they were never imported.
    ///
    /// Each address is its own account: `Aave Ethereum ·` plus the full
    /// address. Rows imported before that, labeled only `Aave Ethereum`, still
    /// match when just one wallet claims the label, and the rewrite stores
    /// the wallet key.
    static func reconcileLending(entries: [LedgerEntry]) async -> LendingRefresh {
        let addresses = watchedAddresses
        guard !addresses.isEmpty else { return LendingRefresh(result: Result(entries: entries)) }

        // Loans already in the ledger, as `protocol:chain` per wallet. These
        // are re-read on every launch: debt and health factor must be current.
        var known: [String: Set<String>] = [:]
        for id in Set(entries.map(\.accountID)) {
            guard let (proto, chain, wallet) = LendingAccountKey.parse(id),
                  let c = Self.walletChain(fromAccountLabel: chain) else { continue }
            known[wallet, default: []].insert(Self.knownScope(proto: proto, chain: c))
        }
        let accounts = Set(entries.map(\.accountID))
        let dismissed = dismissedLoans

        // Every protocol on every chain is a lot of calls; finding a loan
        // opened since the last import can wait. Monthly, plus every manual
        // import (which always sweeps).
        let sweep = (lastLoanSweep.map { Date().timeIntervalSince($0) > loanSweepInterval }) ?? true
        var swept = false

        // Rows imported before wrapped natives were booked as the chain's
        // coin still say "WETH". Rename them so the symbol-keyed reconcile
        // below can update the same row instead of zeroing it.
        let originalEntries = entries
        let entries = retargetWrappedNativeLoanSymbols(originalEntries)
        let symbolRewrites: [(account: String, from: Decimal, to: Decimal)] = zip(originalEntries, entries).compactMap { before, after in
            guard before.assetID != after.assetID else { return nil }
            return (account: "\(before.accountID) \(before.assetID) → \(after.assetID)",
                    from: abs(before.qtyDelta), to: abs(after.qtyDelta))
        }

        var updates: [LendingRefreshUpdate] = []
        var found: [Lending.Position] = []
        var health: [LoanHealthReport] = []
        var closed = Set<String>()
        var complete = true
        let now = Date()
        for address in addresses {
            let wallet = LendingAccountKey.normalizedWallet(address)
            let mine = known[wallet] ?? []
            guard sweep || !mine.isEmpty else { continue }
            let scan = await Lending.scan(address: address, chains: Array(WalletChain.allCases),
                                         only: sweep ? nil : mine)
            if sweep && !scan.answered.isEmpty { swept = true }
            if !mine.isEmpty && mine.contains(where: { scan.failed.contains($0) }) { complete = false }
            var seen = Set<String>()
            for position in scan.positions {
                if !position.fullyRead { complete = false }
                seen.insert(Self.seenScope(position))
                if accounts.contains(position.accountLabel) || accounts.contains(position.legacyAccountLabel) {
                    // Loans already in the ledger: make sure each leg is repriced by contract.
                    Lending.rememberContracts(for: position)
                    let debt = Dictionary(position.debt.map { ($0.symbol.uppercased(), $0.amount) }, uniquingKeysWith: +)
                    let collateral = Dictionary(position.collateral.map { ($0.symbol.uppercased(), $0.amount) }, uniquingKeysWith: +)
                    var prices: [String: Decimal] = [:]
                    for leg in position.collateral + position.debt {
                        if let p = leg.unitPriceUSD, p > 0 { prices[leg.symbol.uppercased()] = p }
                    }
                    updates.append(LendingRefreshUpdate(
                        accountID: position.accountLabel,
                        legacyAccountID: position.legacyAccountLabel,
                        debt: debt,
                        collateral: collateral,
                        fullyRead: position.fullyRead,
                        healthFactor: position.healthFactor,
                        prices: prices,
                        newLegs: Self.allowedNewLegs(position, entries: entries)))
                    if let report = Self.healthReport(position, at: now) { health.append(report) }
                } else if !dismissed.contains(position.id) {
                    found.append(position)
                }
            }
            // A market that answered with no position for a loan we hold is a
            // repaid loan. Without this, a loan closed to zero was never
            // cleared: there was no position to build an update from.
            // A loan we hold whose read failed (and the API had nothing): the
            // health card says "unknown" rather than leaving the loan out.
            for key in mine where scan.failed.contains(key) {
                Self.appendUnknownHealth(key: key, wallet: wallet, accounts: accounts, entries: entries,
                                         into: &health, at: now, seen: seen,
                                         seenAccounts: Set(scan.positions.map(\.accountLabel)))
            }
            for key in mine where scan.answered.contains(key) {
                Self.closeAnswered(key: key, wallet: wallet, accounts: accounts, entries: entries,
                                   closed: &closed, updates: &updates, seenAccounts: Set(scan.positions.map(\.accountLabel)))
            }
        }
        if swept { lastLoanSweep = Date() }

        guard !updates.isEmpty else {
            return LendingRefresh(result: Result(entries: entries, changed: symbolRewrites, complete: complete), newLoans: found,
                                  health: health, readAny: !addresses.isEmpty, closed: closed, complete: complete)
        }
        let reconciled = LendingReconciler.reconcile(entries: entries, updates: updates)
        Self.recordSeenLegs(accounts: updates.map(\.accountID), entries: reconciled.entries)
        return LendingRefresh(result: Result(entries: reconciled.entries, changed: symbolRewrites + reconciled.changed, complete: complete),
                              newLoans: found, health: health, readAny: true, closed: closed, complete: complete)
    }

    /// What a read-only health check found.
    struct LoanHealthRead: Sendable {
        var reports: [LoanHealthReport] = []
        /// Loans whose market answered with no position (repaid).
        var closed: Set<String> = []
        /// False when there was nothing to ask.
        var asked = false
    }

    /// Read the health of loans already in the ledger, for the background alert
    /// check. Unlike `reconcileLending` it never sweeps for new loans, never
    /// rewrites the ledger and never records seen legs, so a background run
    /// cannot hide anything from the foreground refresh.
    static func readLoanHealth(entries: [LedgerEntry]) async -> LoanHealthRead {
        let addresses = watchedAddresses
        guard !addresses.isEmpty else { return LoanHealthRead() }
        var known: [String: Set<String>] = [:]
        for id in Set(entries.map(\.accountID)) {
            guard let (proto, chain, wallet) = LendingAccountKey.parse(id),
                  let c = Self.walletChain(fromAccountLabel: chain) else { continue }
            known[wallet, default: []].insert(Self.knownScope(proto: proto, chain: c))
        }
        let accounts = Set(entries.map(\.accountID))
        var out = LoanHealthRead()
        let now = Date()
        for address in addresses {
            let wallet = LendingAccountKey.normalizedWallet(address)
            let mine = known[wallet] ?? []
            guard !mine.isEmpty else { continue }
            out.asked = true
            let scan = await Lending.scan(address: address, chains: Array(WalletChain.allCases), only: mine)
            var seen = Set<String>()
            for position in scan.positions {
                seen.insert(Self.seenScope(position))
                guard accounts.contains(position.accountLabel) || accounts.contains(position.legacyAccountLabel),
                      let report = healthReport(position, at: now) else { continue }
                out.reports.append(report)
            }
            for key in mine {
                if scan.failed.contains(key) {
                    Self.appendUnknownHealth(key: key, wallet: wallet, accounts: accounts, entries: entries,
                                             into: &out.reports, at: now, seen: seen,
                                             seenAccounts: Set(scan.positions.map(\.accountLabel)))
                } else if scan.answered.contains(key) {
                    var closed = Set<String>()
                    var updates: [LendingRefreshUpdate] = []
                    Self.closeAnswered(key: key, wallet: wallet, accounts: accounts, entries: entries,
                                       closed: &closed, updates: &updates,
                                       seenAccounts: Set(scan.positions.map(\.accountLabel)))
                    out.closed.formUnion(closed)
                }
            }
        }
        return out
    }

    struct LendingRefresh: Sendable {
        var result: Result
        /// Positions on a watched wallet that are not in the ledger and were
        /// not dismissed. Never added silently; the user is asked.
        var newLoans: [Lending.Position] = []
        /// One per Aave or Spark loan in the ledger that this refresh asked about.
        var health: [LoanHealthReport] = []
        /// False when no wallet is watched, so the caller keeps the last card.
        var readAny: Bool = false
        /// Loans in the ledger whose market answered with nothing: repaid.
        var closed: Set<String> = []
        /// False when a watched loan market failed or a position was only partly read.
        var complete: Bool = true
    }

    // MARK: - Legs added after import

    private static let seenLegsKey = "argus.loans.seenLegs"

    private static var seenLegs: [String: [String]] {
        get { UserDefaults.standard.dictionary(forKey: seenLegsKey) as? [String: [String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: seenLegsKey) }
    }

    private static func ledgerLegs(account: String, legacy: String?, entries: [LedgerEntry]) -> Set<String> {
        Set(entries.filter { $0.accountID == account || (legacy != nil && $0.accountID == legacy) }
            .map { LendingRefreshUpdate.legKey(debt: $0.kind == .liability, symbol: $0.assetID) })
    }

    /// Legs on an imported loan that appeared after import: a new borrow, or
    /// a new collateral asset. A leg that was ever in the ledger and is gone
    /// now was removed by the user, so it is not offered again. The first
    /// refresh after this version only records what exists, so a leg someone
    /// deleted earlier does not come back either.
    static func allowedNewLegs(_ p: Lending.Position, entries: [LedgerEntry]) -> Set<String> {
        guard p.fullyRead, p.source == .onchain else { return [] }
        let fresh = Set(p.debt.map { LendingRefreshUpdate.legKey(debt: true, symbol: $0.symbol) }
            + p.collateral.map { LendingRefreshUpdate.legKey(debt: false, symbol: $0.symbol) })
        let inLedger = ledgerLegs(account: p.accountLabel, legacy: p.legacyAccountLabel, entries: entries)
        var all = seenLegs
        guard let seen = all[p.accountLabel] else {
            all[p.accountLabel] = Array(fresh.union(inLedger)).sorted()
            seenLegs = all
            return []
        }
        return fresh.subtracting(seen).subtracting(inLedger)
    }

    /// Remember every leg now in the ledger for these accounts. A new leg too
    /// small to book stays unseen and is booked once it is worth a dollar.
    static func recordSeenLegs(accounts: [String], entries: [LedgerEntry]) {
        var all = seenLegs
        for account in Set(accounts) where all[account] != nil {
            let now = ledgerLegs(account: account, legacy: nil, entries: entries)
            all[account] = Array(Set(all[account] ?? []).union(now)).sorted()
        }
        seenLegs = all
    }

    /// Health card input for one lending position. Nil for protocols without a
    /// health card yet (see `LoanProtocolSupport`).
    static func healthReport(_ p: Lending.Position, at date: Date) -> LoanHealthReport? {
        guard LoanProtocolSupport.supportsHealthCard(p.protocolName) else { return nil }
        let collateral = p.collateral.map {
            HealthLeg(symbol: $0.symbol, amount: $0.amount, priceUSD: $0.unitPriceUSD,
                      liquidationThreshold: $0.liquidationThreshold, usedAsCollateral: $0.usedAsCollateral,
                      supplyAPY: $0.supplyAPY, borrowAPY: $0.borrowAPY, baseBorrowAPY: $0.baseBorrowAPY)
        }
        let debt = p.debt.map {
            HealthLeg(symbol: $0.symbol, amount: $0.amount, priceUSD: $0.unitPriceUSD,
                      supplyAPY: $0.supplyAPY, borrowAPY: $0.borrowAPY, baseBorrowAPY: $0.baseBorrowAPY)
        }
        // The state (debt, supply only, hidden, unknown) is decided from these
        // facts by `LoanClassifier`, the same way for every protocol.
        let chainRead = p.source == .onchain && p.fullyRead
        return LoanHealthReport(
            id: p.accountLabel, name: p.displayName,
            status: .read(reported: p.healthFactor, collateral: collateral, debt: debt,
                          legsComplete: p.source == .aaveAPI || p.fullyRead, fromAPI: p.source == .aaveAPI),
            updatedAt: date, protocolName: p.protocolName,
            collateralUSD: p.collateralUSD, debtUSD: p.debtUSD, fullyRead: chainRead)
    }

    static func walletChain(fromAccountLabel label: String) -> WalletChain? {
        let name = LendingAccountKey.chainName(fromChainLabel: label)
        return WalletChain.allCases.first { $0.label == name }
    }

    static func knownScope(proto: String, chain: WalletChain) -> String {
        proto == "Aave V4" ? Lending.v4ScopeKey(chain) : Lending.scopeKey(proto, chain)
    }

    static func seenScope(_ position: Lending.Position) -> String {
        let chain = WalletChain(rawValue: position.chain) ?? .ethereum
        if position.protocolName == "Aave V4" {
            return Lending.v4ScopeKey(chain, spoke: position.spokeAddress)
        }
        return Lending.scopeKey(position.protocolName, chain)
    }

    /// A V4 refresh asks at chain level (`Aave V4:ethereum`). A failed or
    /// empty answer has to land on the spoke accounts already in the ledger.
    private static func v4Accounts(wallet: String, chain: WalletChain, entries: [LedgerEntry],
                                   accounts: Set<String>) -> [String] {
        accounts.filter { id in
            guard let parsed = LendingAccountKey.parse(id),
                  parsed.protocolName == "Aave V4",
                  parsed.wallet == wallet,
                  walletChain(fromAccountLabel: parsed.chainLabel) == chain else { return false }
            return entries.contains { $0.accountID == id }
        }.sorted()
    }

    private static func appendUnknownHealth(
        key: String, wallet: String, accounts: Set<String>, entries: [LedgerEntry],
        into health: inout [LoanHealthReport], at now: Date, seen: Set<String>,
        seenAccounts: Set<String>
    ) {
        if seen.contains(key) { return }
        let parts = key.split(separator: ":")
        if parts.count == 2, let chain = WalletChain(rawValue: String(parts[1])),
           ["Aave", "Spark"].contains(String(parts[0])) {
            let proto = String(parts[0])
            health.append(LoanHealthReport(
                id: LendingAccountKey.accountID(protocolName: proto, chainLabel: chain.label, wallet: wallet),
                name: "\(proto) \(chain.label)", status: .unknown, updatedAt: now, protocolName: proto))
            return
        }
        guard parts.count >= 2, String(parts[0]) == "Aave V4",
              let chain = WalletChain(rawValue: String(parts[1])) else { return }
        let spokeFilter = parts.count >= 3 ? String(parts[2]).lowercased() : nil
        for id in v4Accounts(wallet: wallet, chain: chain, entries: entries, accounts: accounts) {
            if seenAccounts.contains(id) { continue }
            if let spokeFilter, !id.lowercased().contains(spokeFilter) { continue }
            if health.contains(where: { $0.id == id }) { continue }
            health.append(LoanHealthReport(id: id, name: v4DisplayName(id), status: .unknown,
                                           updatedAt: now, protocolName: "Aave V4"))
        }
    }

    private static func v4DisplayName(_ accountID: String) -> String {
        guard let parsed = LendingAccountKey.parse(accountID) else { return "Aave V4" }
        let bits = parsed.chainLabel.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if bits.count >= 2, !bits[1].isEmpty { return "Aave V4, \(bits[1])" }
        return "Aave V4"
    }

    private static func closeAnswered(
        key: String, wallet: String, accounts: Set<String>, entries: [LedgerEntry],
        closed: inout Set<String>, updates: inout [LendingRefreshUpdate],
        seenAccounts: Set<String>
    ) {
        let parts = key.split(separator: ":")
        if parts.count == 2, let chain = WalletChain(rawValue: String(parts[1])) {
            let proto = String(parts[0])
            guard proto != "Aave V4" else {
                for id in v4Accounts(wallet: wallet, chain: chain, entries: entries, accounts: accounts)
                where !seenAccounts.contains(id) {
                    closed.insert(id)
                    updates.append(LendingRefreshUpdate(
                        accountID: id,
                        legacyAccountID: LendingAccountKey.parse(id).map {
                            LendingAccountKey.legacyAccountID(protocolName: $0.protocolName, chainLabel: $0.chainLabel)
                        } ?? id,
                        debt: [:], collateral: [:], fullyRead: true, healthFactor: nil))
                }
                return
            }
            let v3id = LendingAccountKey.accountID(protocolName: proto, chainLabel: chain.label, wallet: wallet)
            if seenAccounts.contains(v3id) { return }
            let id = LendingAccountKey.accountID(protocolName: proto, chainLabel: chain.label, wallet: wallet)
            closed.insert(id)
            updates.append(LendingRefreshUpdate(
                accountID: id,
                legacyAccountID: LendingAccountKey.legacyAccountID(protocolName: proto, chainLabel: chain.label),
                debt: [:], collateral: [:], fullyRead: true, healthFactor: nil))
            return
        }
        guard parts.count >= 3, String(parts[0]) == "Aave V4",
              let chain = WalletChain(rawValue: String(parts[1])) else { return }
        let spoke = String(parts[2]).lowercased()
        for id in v4Accounts(wallet: wallet, chain: chain, entries: entries, accounts: accounts)
        where id.lowercased().contains(spoke) {
            closed.insert(id)
            updates.append(LendingRefreshUpdate(
                accountID: id,
                legacyAccountID: LendingAccountKey.parse(id).map {
                    LendingAccountKey.legacyAccountID(protocolName: $0.protocolName, chainLabel: $0.chainLabel)
                } ?? id,
                debt: [:], collateral: [:], fullyRead: true, healthFactor: nil))
        }
    }

    static let loanSweepInterval: TimeInterval = 30 * 24 * 3600
    private static let sweepKey = "argus.loans.lastSweep"
    private static let dismissedKey = "argus.loans.dismissed"

    static var lastLoanSweep: Date? {
        get { UserDefaults.standard.object(forKey: sweepKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: sweepKey) }
    }

    /// `Position.id`s the user said no to. Not offered again.
    static var dismissedLoans: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: dismissedKey) ?? [])
    }

    static func dismissLoan(_ id: String) {
        var all = dismissedLoans
        all.insert(id)
        UserDefaults.standard.set(Array(all), forKey: dismissedKey)
    }

    /// Rewrite WETH (and other wrapped-native symbols) to the native coin on
    /// imported loan accounts only. Wallet WETH, if the user actually holds it,
    /// is left alone.
    static func retargetWrappedNativeLoanSymbols(_ entries: [LedgerEntry]) -> [LedgerEntry] {
        entries.map { entry in
            let isLoan = LendingAccountKey.protocols.contains { entry.accountID.hasPrefix($0 + " ") }
            guard isLoan,
                  let native = Lending.wrappedNativeAliases[entry.assetID.uppercased()],
                  native != entry.assetID.uppercased() else { return entry }
            return LedgerEntry(
                id: entry.id,
                sourceID: entry.sourceID,
                externalRef: entry.externalRef,
                timestamp: entry.timestamp,
                accountID: entry.accountID,
                assetID: native,
                qtyDelta: entry.qtyDelta,
                kind: entry.kind,
                unitPriceUSD: entry.unitPriceUSD,
                groupID: entry.groupID,
                transferGroupID: entry.transferGroupID,
                healthFactor: entry.healthFactor)
        }
    }
}
