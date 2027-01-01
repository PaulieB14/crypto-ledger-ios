import Foundation

/// One ledger movement used to separate deposits from market PnL.
/// Kept free of LedgerCore so the same math runs in the SwiftPM checks.
struct PnLFlow: Equatable, Sendable {
    var timestamp: Date
    var assetID: String
    /// Signed change in units held. A liability uses a negative delta when
    /// debt grows, matching the ledger.
    var qtyDelta: Decimal
    var isLiability: Bool
    var unitPriceUSD: Decimal?
}

/// Market profit and loss over a window, with deposits taken out.
struct MarketPnL: Equatable, Sendable {
    /// Current net worth minus start net worth minus net deposits.
    var amountUSD: Decimal
    /// `amountUSD / startNetWorth`, when the start value is not zero.
    var fraction: Decimal?
    var startNetWorthUSD: Decimal
    var currentNetWorthUSD: Decimal
    /// Net USD that entered or left the portfolio in the window.
    var netDepositsUSD: Decimal
}

/// Honest period PnL: price moves only. Holdings added in the window are
/// deposits, not performance.
enum MarketPnLMath {

    /// Last series point strictly before `start`. Nil when history begins on
    /// or after that instant.
    static func startValue(points: [(date: Date, value: Decimal)], before start: Date) -> Decimal? {
        points.filter { $0.date < start }.sorted { $0.date < $1.date }.last?.value
    }

    /// First point on the local calendar day of `start`, used only when a
    /// rolling window has no earlier sample.
    static func firstValue(
        onDayOf start: Date,
        points: [(date: Date, value: Decimal)],
        calendar: Calendar = .current
    ) -> Decimal? {
        points.filter { calendar.isDate($0.date, inSameDayAs: start) }
            .sorted { $0.date < $1.date }
            .first?.value
    }

    /// USD that entered the portfolio in `(start, end]`. An acquisition is a
    /// deposit. A disposal is a withdrawal. Growing debt is a withdrawal of
    /// net worth. Transfers between the user's own accounts net to zero when
    /// both legs are present.
    static func netDeposits(
        flows: [PnLFlow],
        from start: Date,
        to end: Date,
        spot: [String: Decimal]
    ) -> Decimal {
        var total: Decimal = 0
        for flow in flows where flow.timestamp > start && flow.timestamp <= end {
            let price: Decimal
            if flow.assetID == "USD" {
                price = 1
            } else if let p = flow.unitPriceUSD, p > 0 {
                price = p
            } else if let p = spot[flow.assetID] ?? spot[flow.assetID.uppercased()], p > 0 {
                price = p
            } else {
                continue
            }
            if flow.isLiability {
                // qtyDelta is negative when debt grows, which lowers net worth.
                total += flow.qtyDelta * price
            } else {
                total += flow.qtyDelta * price
            }
        }
        return total
    }

    static func compute(
        currentNetWorth: Decimal,
        startNetWorth: Decimal,
        netDeposits: Decimal
    ) -> MarketPnL {
        let amount = currentNetWorth - startNetWorth - netDeposits
        return MarketPnL(
            amountUSD: amount,
            fraction: displayFraction(amount: amount, startNetWorth: startNetWorth, currentNetWorth: currentNetWorth),
            startNetWorthUSD: startNetWorth,
            currentNetWorthUSD: currentNetWorth,
            netDepositsUSD: netDeposits
        )
    }

    /// Percent to show beside the dollar move. Nil when the baseline is tiny
    /// or the move is large enough to be a bad snapshot or a migration, not
    /// a market day. The dollar amount can still be shown.
    static func displayFraction(
        amount: Decimal,
        startNetWorth: Decimal,
        currentNetWorth: Decimal
    ) -> Decimal? {
        guard startNetWorth > 0 else { return nil }
        let floor = max(Decimal(50), abs(currentNetWorth) * Decimal(string: "0.05")!)
        if startNetWorth < floor { return nil }
        let fraction = amount / startNetWorth
        // A one-day or one-week crypto book can move, but a double or a wipe
        // against a baseline that does not match today's book is an artifact.
        if abs(fraction) >= 1 { return nil }
        return fraction
    }

    /// One lending balance used to turn a refresh rewrite into a transfer.
    struct LendingBalance: Equatable, Sendable {
        var account: String
        var assetID: String
        /// Signed quantity. Debt is negative, matching the ledger.
        var qty: Decimal
        var isLiability: Bool
    }

    /// Quantity changes on imported loan accounts. A V3 account closing and a
    /// V4 account opening are transfers of the same loan, not a gain or a loss.
    /// The reconciler rewrites rows in place and keeps the original timestamp,
    /// so these deltas have to be booked separately or PnL never sees them.
    static func lendingTransferFlows(
        before: [LendingBalance],
        after: [LendingBalance],
        at date: Date,
        prices: [String: Decimal]
    ) -> [PnLFlow] {
        func key(_ row: LendingBalance) -> String {
            "\(row.account)\u{1}\(row.assetID)\u{1}\(row.isLiability)"
        }
        var start: [String: LendingBalance] = [:]
        for row in before { start[key(row)] = row }
        var end: [String: LendingBalance] = [:]
        for row in after { end[key(row)] = row }
        let keys = Set(start.keys).union(end.keys)
        var flows: [PnLFlow] = []
        for key in keys.sorted() {
            let old = start[key]
            let new = end[key]
            let sample = new ?? old
            guard let sample else { continue }
            let delta = (new?.qty ?? 0) - (old?.qty ?? 0)
            guard delta != 0 else { continue }
            let price = prices[sample.assetID] ?? prices[sample.assetID.uppercased()]
            flows.append(PnLFlow(
                timestamp: date,
                assetID: sample.assetID,
                qtyDelta: delta,
                isLiability: sample.isLiability,
                unitPriceUSD: price
            ))
        }
        return flows
    }

    /// Today: since local midnight. Needs a real pre-midnight baseline.
    /// A snapshot taken today is already after deposits, so using it as the
    /// start value would count those deposits as a loss.
    static func today(
        currentNetWorth: Decimal,
        points: [(date: Date, value: Decimal)],
        flows: [PnLFlow],
        spot: [String: Decimal],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> MarketPnL? {
        let start = calendar.startOfDay(for: now)
        guard let startValue = startValue(points: points, before: start) else { return nil }
        let deposits = netDeposits(flows: flows, from: start, to: now, spot: spot)
        return compute(currentNetWorth: currentNetWorth, startNetWorth: startValue, netDeposits: deposits)
    }

    /// Rolling seven days, using the last series point at or before `now - 7d`.
    static func week(
        currentNetWorth: Decimal,
        points: [(date: Date, value: Decimal)],
        flows: [PnLFlow],
        spot: [String: Decimal],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> MarketPnL? {
        guard let start = calendar.date(byAdding: .day, value: -7, to: now) else { return nil }
        let startValue = startValue(points: points, before: start)
            ?? firstValue(onDayOf: start, points: points, calendar: calendar)
            ?? points.filter { $0.date <= start }.sorted { $0.date < $1.date }.last?.value
        guard let startValue else { return nil }
        let deposits = netDeposits(flows: flows, from: start, to: now, spot: spot)
        return compute(currentNetWorth: currentNetWorth, startNetWorth: startValue, netDeposits: deposits)
    }
}
