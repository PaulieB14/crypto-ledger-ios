import Foundation

/// Chart and PnL history. Recorded snapshots stay the source of truth, but a
/// point recorded while a loan or wallet read was partial can drop straight
/// to zero and recover on the next good read. Those spikes are not net worth.
enum NetWorthHistoryMath {
    /// Drop a point that falls by more than half versus the previous kept
    /// point and is back within half of that previous point on the next
    /// sample. Also drop a last point that falls by more than half, which is
    /// the same bad read before the recovery has been recorded. Non-positive
    /// values are dropped when a neighbor is clearly positive.
    static func cleaned(_ points: [(date: Date, value: Double)]) -> [(date: Date, value: Double)] {
        let sorted = points.sorted { $0.date < $1.date }
        guard sorted.count >= 2 else { return sorted.filter { $0.value > 0 } }
        var keep = Array(repeating: true, count: sorted.count)
        for i in sorted.indices {
            let value = sorted[i].value
            if value <= 0 {
                let prev = i > 0 ? sorted[i - 1].value : 0
                let next = i + 1 < sorted.count ? sorted[i + 1].value : 0
                if prev > 1 || next > 1 { keep[i] = false }
                continue
            }
            guard i > 0 else { continue }
            let prev = sorted[i - 1].value
            guard prev > 0, value < prev * 0.5 else { continue }
            if i + 1 < sorted.count {
                let next = sorted[i + 1].value
                if next >= prev * 0.5 { keep[i] = false }
            } else {
                keep[i] = false
            }
        }
        return sorted.indices.compactMap { keep[$0] ? sorted[$0] : nil }
    }
}
