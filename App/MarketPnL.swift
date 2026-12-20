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
        let fraction: Decimal? = startNetWorth != 0 ? amount / startNetWorth : nil
        return MarketPnL(
            amountUSD: amount,
            fraction: fraction,
            startNetWorthUSD: startNetWorth,
            currentNetWorthUSD: currentNetWorth,
            netDepositsUSD: netDeposits
        )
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
