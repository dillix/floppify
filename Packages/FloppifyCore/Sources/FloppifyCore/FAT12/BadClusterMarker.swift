import Foundation

/// Marks the clusters containing bad sectors as bad in every FAT copy.
///
/// Only free clusters can be marked: cutting a file's chain is a repair, not a
/// marking. Nothing changes unless every sector can be handled.
public enum BadClusterMarker {
    public static func mark(
        badSectors: [Int], in image: inout Data
    ) throws(Fat12EditError) -> ImageModification {
        try Fat12Edit.apply(to: &image) { bytes, volume throws(Fat12EditError) in
            let geometry = volume.geometry
            let sectors = badSectors.sorted()
            if let lba = sectors.first(where: { $0 >= 0 && $0 < geometry.dataStart }) {
                throw .systemAreaSector(lba: lba)
            }
            if volume.problems.contains(.fatCopiesDiffer) { throw .damaged([.fatCopiesDiffer]) }

            let table = Fat12Table(geometry)
            var clusters: [Int] = []
            for lba in sectors {
                guard lba >= geometry.dataStart, lba < geometry.totalSectors else {
                    throw .sectorOutsideVolume(lba: lba)
                }
                // Trailing sectors that do not fill a cluster belong to none.
                let cluster = (lba - geometry.dataStart) / geometry.sectorsPerCluster + 2
                guard geometry.clusters.contains(cluster) else { throw .sectorOutsideVolume(lba: lba) }
                let entry = table.entry(cluster, in: bytes)
                guard entry == Fat12Table.free || entry == Fat12Table.bad else {
                    throw .clusterInUse(cluster: cluster)
                }
                clusters.append(cluster)
            }
            for cluster in clusters {
                Fat12Table.setEntry(cluster, to: Fat12Table.bad, in: &bytes, geometry)
            }
        }.modification
    }
}
