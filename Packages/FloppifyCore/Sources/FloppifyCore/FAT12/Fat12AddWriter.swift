/// Carries out a plan on a volume buffer, in strict phases: removals, directory
/// clusters, file data, then directory entries.
struct Fat12AddWriter {
    private let plan: Fat12AddPlan
    private let geometry: Fat12Geometry

    init(_ plan: Fat12AddPlan, _ geometry: Fat12Geometry) {
        self.plan = plan
        self.geometry = geometry
    }

    /// Returns what ended up fragmented.
    func write(to bytes: inout [UInt8]) throws(Fat12EditError) -> [Fat12Fragmentation] {
        for removal in plan.removals {
            _ = Fat12Removal.remove(removal.entry, path: removal.path, from: &bytes, geometry)
        }
        var allocator = Fat12Allocator(bytes, geometry)
        var fragmented: [Fat12Fragmentation] = []

        // New directories first, then growth.
        var chains = plan.directories.map(\.chain)
        let order = plan.directories.indices.filter { plan.directories[$0].isNew }
            + plan.directories.indices.filter { !plan.directories[$0].isNew }
        for index in order {
            let directory = plan.directories[index]
            guard directory.map.addedClusters > 0 else { continue }
            let added = try allocate(directory.map.addedClusters, &allocator)
            for cluster in added {
                bytes.replaceSubrange(geometry.byteRange(ofCluster: cluster),
                                      with: repeatElement(0, count: geometry.clusterSize))
            }
            Fat12Allocator.link(added, in: &bytes, geometry)
            if let tail = directory.chain.last {
                Fat12Table.setEntry(tail, to: added[0], in: &bytes, geometry)
            }
            chains[index] += added
            report(chains[index], path: directory.path, into: &fragmented)
        }

        var fileChains: [[Int]] = []
        for file in plan.files {
            let size = geometry.clusterSize
            let chain = try allocate((file.contents.count + size - 1) / size, &allocator)
            for (number, cluster) in chain.enumerated() {
                var data = Array(file.contents[number * size ..< min((number + 1) * size, file.contents.count)])
                data += repeatElement(0, count: size - data.count)
                bytes.replaceSubrange(geometry.byteRange(ofCluster: cluster), with: data)
            }
            Fat12Allocator.link(chain, in: &bytes, geometry)
            fileChains.append(chain)
            report(chain, path: file.path, into: &fragmented)
        }

        for (index, directory) in plan.directories.enumerated() {
            let offsets = directory.offsets + (directory.isRoot ? [] : slotOffsets(chains[index].dropFirst(directory.chain.count)))
            if directory.isNew, let parent = directory.parent, let modified = directory.modified {
                writeDots(at: offsets, own: chains[index][0],
                          parent: plan.directories[parent].isRoot ? 0 : chains[parent][0],
                          modified: modified, in: &bytes)
            }
            for write in directory.writes {
                switch write {
                case .marker(let slot, let value):
                    bytes[offsets[slot]] = value
                case .longName(let slot, let raw):
                    put(raw, at: offsets[slot], in: &bytes)
                case .entry(let slot, let name, let modified, let target):
                    let raw = switch target {
                    case .file(let file):
                        Fat12DirectorySlot.entry(
                            name, attributes: .archive, cluster: fileChains[file].first ?? 0,
                            size: plan.files[file].contents.count, modified: modified
                        )
                    case .directory(let child):
                        Fat12DirectorySlot.entry(
                            name, attributes: .directory, cluster: chains[child][0], size: 0, modified: modified
                        )
                    }
                    put(raw, at: offsets[slot], in: &bytes)
                }
            }
        }
        return fragmented
    }

    /// The planner has checked the total, so this cannot run short.
    private func allocate(_ count: Int, _ allocator: inout Fat12Allocator) throws(Fat12EditError) -> [Int] {
        let free = allocator.freeCount
        guard let chain = allocator.allocate(count) else {
            throw .insufficientCapacity(Fat12Shortfall(
                space: .init(neededBytes: count * geometry.clusterSize, freeBytes: free * geometry.clusterSize),
                root: nil
            ))
        }
        return chain
    }

    private func slotOffsets(_ clusters: ArraySlice<Int>) -> [Int] {
        clusters.flatMap { cluster in
            let range = geometry.byteRange(ofCluster: cluster)
            return Array(stride(from: range.lowerBound, to: range.upperBound, by: Fat12Geometry.directoryEntrySize))
        }
    }

    private func writeDots(
        at offsets: [Int], own: Int, parent: Int, modified: DosDateTime, in bytes: inout [UInt8]
    ) {
        for (slot, cluster, dots) in [(0, own, 1), (1, parent, 2)] {
            let name = [UInt8](repeating: 0x2E, count: dots) + [UInt8](repeating: 0x20, count: 11 - dots)
            put(Fat12DirectorySlot.entry(name, attributes: .directory, cluster: cluster, size: 0, modified: modified),
                at: offsets[slot], in: &bytes)
        }
    }

    private func put(_ raw: [UInt8], at offset: Int, in bytes: inout [UInt8]) {
        bytes.replaceSubrange(offset ..< offset + Fat12Geometry.directoryEntrySize, with: raw)
    }

    private func report(_ chain: [Int], path: String, into fragmented: inout [Fat12Fragmentation]) {
        let runs = Fat12Fragmentation.runCount(chain)
        if runs > 1 { fragmented.append(Fat12Fragmentation(path: path, fragments: runs)) }
    }
}
