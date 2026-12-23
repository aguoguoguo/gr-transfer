import Foundation

/// A sideways drag across the grid. Every photo between the first and current one gets the opposite
/// of the first photo's state. Dragging back restores what was there before.
struct RangeSelection {
    let start: Int
    private let base: Set<String>
    private let selecting: Bool

    init(start: Int, order: [String], selected: Set<String>) {
        self.start = start
        base = selected
        selecting = !selected.contains(order[start])
    }

    func selection(to current: Int, order: [String]) -> Set<String> {
        let range = min(start, current)...max(start, current)
        let ids = order[range.clamped(to: 0...(order.count - 1))]
        return selecting ? base.union(ids) : base.subtracting(ids)
    }
}
