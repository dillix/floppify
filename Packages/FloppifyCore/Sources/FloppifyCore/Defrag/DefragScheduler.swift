/// Decides in which order clusters go to their places.
///
/// With a free cluster on the volume, whatever has a free place goes there, the
/// lowest place first. If nothing has, all clusters that are left wait for each other
/// in circles, and every free cluster is nobody's place. Then the occupant of the
/// lowest wrong place moves to a free one, where it is in nobody's way. So every
/// cluster moves twice at most, and the work ends.
///
/// Without a free cluster, clusters are exchanged with the occupants of their
/// places. Each exchange puts at least one of the two in place.
struct DefragScheduler {
    private struct Item {
        let owner: Int
        let position: Int
        let target: Int
    }

    private var builder: DefragMoveBuilder
    private let stepSize: Int
    /// All movable clusters; their targets ascend.
    private let items: [Item]
    /// By cluster number: the item that belongs there.
    private var wantedBy: [Int?]

    static func moves(_ builder: DefragMoveBuilder, stepSize: Int) -> [DefragMove] {
        var scheduler = DefragScheduler(builder, stepSize)
        if scheduler.builder.isFree.contains(true) { scheduler.relocateAll() } else { scheduler.exchangeAll() }
        return scheduler.builder.moves
    }

    private init(_ builder: DefragMoveBuilder, _ stepSize: Int) {
        self.builder = builder
        self.stepSize = stepSize
        let layout = builder.layout
        items = layout.order.flatMap { owner in
            layout.targets[owner].enumerated().map { Item(owner: owner, position: $0.offset, target: $0.element) }
        }
        wantedBy = Array(repeating: nil, count: builder.isFree.count)
        for (index, item) in items.enumerated() { wantedBy[item.target] = index }
    }

    private func place(_ item: Item) -> Int { builder.chains[item.owner][item.position] }
    private func isPlaced(_ item: Item) -> Bool { place(item) == item.target }

    // MARK: With free clusters

    private mutating func relocateAll() {
        /// No item before this one can be put in place.
        var next = 0
        /// All items before this one are in place.
        var firstWrong = 0
        while true {
            while next < items.count, isPlaced(items[next]) || !builder.isFree[items[next].target] { next += 1 }
            let source: Range<Int>
            if next < items.count {
                let item = items[next]
                let count = movableCount(from: next)
                source = place(item) ..< place(item) + count
                builder.relocate(.move, item.owner, item.position, count: count, to: item.target)
            } else {
                while firstWrong < items.count, isPlaced(items[firstWrong]) { firstWrong += 1 }
                guard firstWrong < items.count,
                      let occupant = builder.occupant(of: items[firstWrong].target) else { return }
                let run = freeRun(evacuationCount(occupant))
                source = items[firstWrong].target ..< items[firstWrong].target + run.count
                builder.relocate(.evacuation, occupant.owner, occupant.position, count: run.count, to: run.lowerBound)
            }
            // The places just freed may be wanted by earlier items.
            for cluster in source { if let item = wantedBy[cluster] { next = min(next, item) } }
        }
    }

    /// How many items from `first` on can go to their places in one move.
    private func movableCount(from first: Int) -> Int {
        let item = items[first]
        var count = 1
        while count < stepSize, first + count < items.count {
            let other = items[first + count]
            guard other.owner == item.owner, place(other) == place(item) + count,
                  other.target == item.target + count, builder.isFree[other.target] else { break }
            count += 1
        }
        return count
    }

    /// How many clusters from `occupant` on are in the way of others, in one run.
    private func evacuationCount(_ occupant: (owner: Int, position: Int)) -> Int {
        let chain = builder.chains[occupant.owner]
        let start = chain[occupant.position]
        var count = 1
        while count < stepSize, occupant.position + count < chain.count, chain[occupant.position + count] == start + count,
              let wanted = wantedBy[start + count], !isPlaced(items[wanted]) { count += 1 }
        return count
    }

    /// The first run of `count` free clusters, else the longest one there is.
    private func freeRun(_ count: Int) -> Range<Int> {
        var best = 0 ..< 0
        var start = 0
        for cluster in builder.isFree.indices {
            guard builder.isFree[cluster] else {
                start = cluster + 1
                continue
            }
            if cluster + 1 - start > best.count { best = start ..< cluster + 1 }
            if best.count == count { break }
        }
        return best
    }

    // MARK: Without free clusters

    private mutating func exchangeAll() {
        for item in items where !isPlaced(item) {
            guard let occupant = builder.occupant(of: item.target) else { continue }
            builder.exchange(item.owner, item.position, with: occupant)
        }
    }
}
