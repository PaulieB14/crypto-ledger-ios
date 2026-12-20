import Foundation

/// One open holding, as the Profit and loss card sees it.
struct UnrealizedHolding: Equatable, Sendable {
    var costBasisUSD: Decimal
    var marketValueUSD: Decimal?
    var isLiability: Bool = false
}

/// Total paper gain or loss across holdings that have an entered cost basis.
struct UnrealizedPnL: Equatable, Sendable {
    /// Market value minus entered cost, for holdings that have both.
    var amountUSD: Decimal
    /// Sum of entered cost basis for those same holdings.
    var costBasisUSD: Decimal
    /// `amountUSD / costBasisUSD` when cost is not zero.
    var fraction: Decimal?
    /// Holdings with an entered price and a live market value.
    var pricedHoldings: Int
    /// Open holdings counted in the caption, liabilities excluded.
    var totalHoldings: Int

    var missingPriceCaption: String? {
        guard totalHoldings > 0, pricedHoldings < totalHoldings else { return nil }
        return "Based on \(pricedHoldings) of \(totalHoldings) holdings with an entered price"
    }
}

/// Aggregates unrealized PnL without treating a missing purchase price as a gain.
enum UnrealizedPnLMath {
    /// A holding counts when it is not a liability, has a live market value,
    /// and has a cost basis above zero. A zero basis is treated as "no entered
    /// price", so an unpriced import cannot show its full market value as profit.
    static func aggregate(_ holdings: [UnrealizedHolding]) -> UnrealizedPnL {
        let open = holdings.filter { !$0.isLiability }
        var amount: Decimal = 0
        var cost: Decimal = 0
        var priced = 0
        for holding in open {
            guard holding.costBasisUSD > 0, let market = holding.marketValueUSD else { continue }
            amount += market - holding.costBasisUSD
            cost += holding.costBasisUSD
            priced += 1
        }
        let fraction: Decimal? = cost > 0 ? amount / cost : nil
        return UnrealizedPnL(
            amountUSD: amount,
            costBasisUSD: cost,
            fraction: fraction,
            pricedHoldings: priced,
            totalHoldings: open.count
        )
    }
}
