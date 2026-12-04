import Foundation

/// Resolves names and conflicts, places every entry and costs the whole batch.
/// Throws before anything is written.
struct Fat12AddPlanner {
    private struct Input {
        let node: FileTreeNode
        let requested: Fat12RequestedName
        /// A file this input overwrites.
        var replaced: Fat12Entry?
        /// A directory this input is merged into.
        var merged: Fat12Entry?

        var slotCount: Int {
            requested.isShortOnly ? 1 : 1 + Fat12LongName.entryCount(units: requested.text.utf16.count)
        }
    }

    /// A directory being filled, kept on the heap instead of in a stack frame:
    /// recursion this deep overflows the small stacks of secondary threads.
    private struct Level {
        let directory: Int
        let inputs: [Input]
        let reused: [Int: Range<Int>]
        var taken: Set<[UInt16]>
        let reserved: Set<[UInt16]>
        let depth: Int
        let source: String
        let path: String
        var next = 0
    }

    private struct RootNeed {
        var needed = 0
        var free = 0
        var largestRun = 0
        var failed = false
    }

    private let bytes: [UInt8]
    private let geometry: Fat12Geometry
    private let naming: Fat12NamingMode
    private let overwrite: Bool
    private let timeZone: TimeZone
    private var plan = Fat12AddPlan()
    private var root = RootNeed()

    private var slotsPerCluster: Int { geometry.clusterSize / Fat12Geometry.directoryEntrySize }

    init(_ bytes: [UInt8], _ geometry: Fat12Geometry, naming: Fat12NamingMode, overwrite: Bool, timeZone: TimeZone) {
        self.bytes = bytes
        self.geometry = geometry
        self.naming = naming
        self.overwrite = overwrite
        self.timeZone = timeZone
    }

    /// `chain` leads from the root to the target directory.
    mutating func plan(
        _ nodes: [FileTreeNode], into chain: [Fat12Entry], volume: Fat12Volume
    ) throws(Fat12EditError) -> Fat12AddPlan {
        let path = chain.map(\.name).joined(separator: "/")
        let target = existingDirectory(chain.last, path: path)
        try fill(open(target, with: nodes, existing: chain.last?.children ?? volume.root,
                      depth: chain.count, source: "", path: path))
        try checkCapacity(freeClusters: volume.freeClusterCount)
        return plan
    }

    /// Registers a directory of the volume; nil means the root.
    private mutating func existingDirectory(_ entry: Fat12Entry?, path: String) -> Int {
        let offsets = entry.map { entry in
            entry.clusters.flatMap { cluster in
                let range = geometry.byteRange(ofCluster: cluster)
                return Array(stride(from: range.lowerBound, to: range.upperBound, by: Fat12Geometry.directoryEntrySize))
            }
        } ?? geometry.rootSlotOffsets
        plan.directories.append(Fat12AddPlan.Directory(
            map: Fat12SlotMap(bytes, offsets: offsets, slotsPerCluster: slotsPerCluster),
            offsets: offsets, chain: entry?.clusters ?? [], isRoot: entry == nil, isNew: false,
            parent: nil, modified: nil, path: path
        ))
        return plan.directories.count - 1
    }

    /// Resolves the inputs of a directory and frees what they replace.
    private mutating func open(
        _ directory: Int, with nodes: [FileTreeNode], existing: [Fat12Entry],
        depth: Int, source: String, path: String
    ) throws(Fat12EditError) -> Level {
        let inRoot = plan.directories[directory].isRoot
        let inputs = try resolve(nodes, existing: existing, inRoot: inRoot, source: source, path: path)

        // Replaced entries leave the directory before anything is placed.
        let reused = release(inputs, from: directory, path: path)
        if inRoot {
            root.free = plan.directories[directory].map.freeCount
            root.largestRun = plan.directories[directory].map.largestFreeRun
        }

        let replacedOffsets = Set(inputs.compactMap { $0.replaced?.slotOffset })
        var taken: Set<[UInt16]> = []
        for entry in existing where !replacedOffsets.contains(entry.slotOffset) {
            taken.insert(Fat12NameFold.fold(entry.name))
            taken.insert(Fat12NameFold.fold(entry.shortName))
        }
        // Names inputs ask for by themselves are never given out as aliases.
        let reserved = Set(inputs.filter { naming == .long || $0.requested.isFaithful }
            .map { Fat12NameFold.fold($0.requested.text) })
        return Level(directory: directory, inputs: inputs, reused: reused, taken: taken,
                     reserved: reserved, depth: depth, source: source, path: path)
    }

    /// Plans the tree depth first: the contents of a directory come before
    /// whatever follows it.
    private mutating func fill(_ first: Level) throws(Fat12EditError) {
        var levels = [first]
        while let level = levels.last {
            guard level.next < level.inputs.count else {
                levels.removeLast()
                continue
            }
            let top = levels.count - 1
            levels[top].next += 1
            if let child = try plan(level.next, of: &levels[top]) { levels.append(child) }
        }
    }

    /// Plans one input; returns the directory to fill next, if it is one.
    private mutating func plan(_ index: Int, of level: inout Level) throws(Fat12EditError) -> Level? {
        let input = level.inputs[index]
        let sourcePath = Self.join(level.source, input.node.name)
        if let merged = input.merged {
            guard case .directory(let children) = input.node.content else { return nil }
            let storedPath = Self.join(level.path, merged.name)
            let target = existingDirectory(merged, path: storedPath)
            return try open(target, with: children, existing: merged.children,
                            depth: level.depth + 1, source: sourcePath, path: storedPath)
        }
        let short = try shortName(for: input.requested, source: sourcePath,
                                  taken: level.taken, reserved: level.reserved)
        let storedName = input.requested.isShortOnly ? short.text : input.requested.text
        let storedPath = Self.join(level.path, storedName)
        level.taken.insert(Fat12NameFold.fold(short.text))
        level.taken.insert(Fat12NameFold.fold(storedName))
        guard let (target, children) = try add(
            input, short: short, to: level.directory, reusing: level.reused[index],
            depth: level.depth, path: storedPath, source: sourcePath
        ) else { return nil }
        return try open(target, with: children, existing: [], depth: level.depth + 1,
                        source: sourcePath, path: storedPath)
    }

    /// Matches every input against the directory.
    private func resolve(
        _ nodes: [FileTreeNode], existing: [Fat12Entry], inRoot: Bool, source: String, path: String
    ) throws(Fat12EditError) -> [Input] {
        var literal: Set<[UInt16]> = []
        var inputs: [Input] = []
        for node in nodes {
            let sourcePath = Self.join(source, node.name)
            let requested: Fat12RequestedName
            do {
                requested = try Fat12RequestedName(node.name, mode: naming)
            } catch {
                throw .invalidName(name: sourcePath, reason: error)
            }
            guard literal.insert(Fat12NameFold.fold(node.name.precomposedStringWithCanonicalMapping)).inserted
            else { throw .duplicateInput(path: sourcePath) }
            var input = Input(node: node, requested: requested)
            try match(&input, existing: existing, inRoot: inRoot, path: path)
            inputs.append(input)
        }
        return inputs
    }

    private func match(
        _ input: inout Input, existing: [Fat12Entry], inRoot: Bool, path: String
    ) throws(Fat12EditError) {
        // An approximated 8.3 name is never taken to mean an existing entry.
        guard naming == .long || input.requested.isFaithful else { return }
        let key = Fat12NameFold.fold(input.requested.text)
        let matches = existing.filter {
            Fat12NameFold.fold($0.name) == key || Fat12NameFold.fold($0.shortName) == key
        }
        let wanted = Self.join(path, input.requested.text)
        guard matches.count <= 1 else { throw .ambiguousPath(path: wanted) }
        guard let found = matches.first else { return }
        let foundPath = Self.join(path, found.name)
        // Only an alias of some other name: not what the caller asked to replace.
        guard Fat12NameFold.fold(found.name) == key else { throw .nameExists(path: foundPath) }

        if case .directory = input.node.content {
            guard found.isDirectory else { throw .typeConflict(path: foundPath) }
            guard overwrite else { throw .nameExists(path: foundPath) }
            input.merged = found
        } else {
            guard !found.isDirectory else { throw .typeConflict(path: foundPath) }
            guard overwrite else { throw .nameExists(path: foundPath) }
            guard !Fat12Protection.forbidsOverwrite(
                attributes: found.attributes, shortName: found.shortName, longName: found.longName, inRoot: inRoot
            ) else { throw .protected(paths: [foundPath]) }
            input.replaced = found
        }
    }

    /// Records the removals. A replacement of the same size keeps its slots,
    /// returned by input index; the others are freed.
    private mutating func release(_ inputs: [Input], from directory: Int, path: String) -> [Int: Range<Int>] {
        var reused: [Int: Range<Int>] = [:]
        for (index, input) in inputs.enumerated() {
            guard let entry = input.replaced else { continue }
            plan.removals.append(Fat12AddPlan.Removal(entry: entry, path: Self.join(path, entry.name)))
            let offsets = entry.longNameOffsets + [entry.slotOffset]
            let slots = offsets.compactMap { plan.directories[directory].offsets.firstIndex(of: $0) }.sorted()
            // The new short name is the old one unless the old one differed from
            // the name, so its checksum decides whether orphans would be adopted.
            let adopts = input.requested.isShortOnly && plan.directories[directory].map.wouldAdopt(
                at: slots[0], checksum: LongNameAssembler.checksum(of: input.requested.short.bytes)
            )
            if slots.count == input.slotCount, !adopts {
                reused[index] = slots[0] ..< slots[0] + slots.count
            } else {
                plan.directories[directory].map.release(slots)
            }
        }
        return reused
    }

    private func shortName(
        for requested: Fat12RequestedName, source: String, taken: Set<[UInt16]>, reserved: Set<[UInt16]>
    ) throws(Fat12EditError) -> Fat12ShortName {
        // Only a name the input really asks for is exempt from its reservation.
        let own = requested.isFaithful ? Fat12NameFold.fold(requested.text) : nil
        func isTaken(_ candidate: Fat12ShortName) -> Bool {
            let key = Fat12NameFold.fold(candidate.text)
            return taken.contains(key) || (key != own && reserved.contains(key))
        }
        // In long names an approximation is always numbered, as Windows does.
        let usable = requested.isFaithful || requested.mode == .dos83
        if usable, !isTaken(requested.short) { return requested.short }
        guard let numbered = requested.short.firstFreeNumbered(isTaken: isTaken) else {
            throw .invalidName(name: source, reason: .aliasesExhausted)
        }
        // A short-only name cannot be stored under another one.
        guard !(requested.isFaithful && requested.isShortOnly) else { throw .nameExists(path: source) }
        return numbered
    }

    private mutating func add(
        _ input: Input, short: Fat12ShortName, to directory: Int, reusing: Range<Int>?,
        depth: Int, path: String, source: String
    ) throws(Fat12EditError) -> (directory: Int, children: [FileTreeNode])? {
        let (modified, clamped) = DosDateTime.clamping(input.node.modified ?? Date(), timeZone: timeZone)
        if clamped { plan.clamped.append(path) }

        let target: Fat12AddPlan.Target
        var children: [FileTreeNode]?
        switch input.node.content {
        case .file(let data):
            plan.files.append(Fat12AddPlan.File(contents: [UInt8](data), path: path))
            target = .file(plan.files.count - 1)
        case .directory(let nodes):
            guard depth < Fat12DirectoryReader.maxDepth else { throw .directoryTooDeep(path: path) }
            plan.directories.append(Fat12AddPlan.Directory(
                map: Fat12SlotMap(newDirectoryWith: slotsPerCluster), offsets: [], chain: [], isRoot: false,
                isNew: true, parent: directory, modified: modified, path: path
            ))
            target = .directory(plan.directories.count - 1)
            children = nodes
        }
        // A replaced file is not new, but its replacement is listed all the same.
        plan.added.append(Fat12AddedEntry(source: source, stored: path, isDirectory: children != nil))

        if let slots = reusing ?? place(input, short: short, in: directory) {
            if !input.requested.isShortOnly {
                let raws = Fat12LongName.entries(input.requested.text, shortName: short.bytes)
                for (slot, raw) in zip(slots, raws) {
                    plan.directories[directory].writes.append(.longName(slot: slot, raw: raw))
                }
            }
            plan.directories[directory].writes.append(
                .entry(slot: slots.upperBound - 1, name: short.bytes, modified: modified, target: target)
            )
        }
        // Planned even if the entry did not fit, so that the cost is complete.
        guard let children, case .directory(let index) = target else { return nil }
        return (index, children)
    }

    /// Takes slots, growing a subdirectory as needed. Nil if the root is full.
    private mutating func place(_ input: Input, short: Fat12ShortName, in directory: Int) -> Range<Int>? {
        let checksum = input.requested.isShortOnly ? LongNameAssembler.checksum(of: short.bytes) : nil
        let isRoot = plan.directories[directory].isRoot
        if isRoot { root.needed += input.slotCount }
        while true {
            if let placement = plan.directories[directory].map.place(input.slotCount, shortOnlyChecksum: checksum) {
                if let slot = placement.deleted {
                    plan.directories[directory].writes.append(
                        .marker(slot: slot, value: Fat12DirectorySlot.deletedMarker)
                    )
                }
                if let slot = placement.terminator {
                    plan.directories[directory].writes.append(.marker(slot: slot, value: 0))
                }
                return placement.slots
            }
            if isRoot {
                root.failed = true
                return nil
            }
            plan.directories[directory].map.grow()
        }
    }

    private func checkCapacity(freeClusters: Int) throws(Fat12EditError) {
        let clusterSize = geometry.clusterSize
        let needed = plan.files.reduce(0) { $0 + ($1.contents.count + clusterSize - 1) / clusterSize }
            + plan.directories.reduce(0) { $0 + $1.map.addedClusters }
        let free = freeClusters + plan.removals.reduce(0) { $0 + $1.entry.clusters.count }
        let space = needed > free
            ? Fat12Shortfall.Space(neededBytes: needed * clusterSize, freeBytes: free * clusterSize)
            : nil
        let rootShortfall = root.failed
            ? Fat12Shortfall.Root(neededEntries: root.needed, freeEntries: root.free, largestRun: root.largestRun)
            : nil
        guard space == nil, rootShortfall == nil else {
            throw .insufficientCapacity(Fat12Shortfall(space: space, root: rootShortfall))
        }
    }

    private static func join(_ path: String, _ name: String) -> String {
        path.isEmpty ? name : "\(path)/\(name)"
    }
}
