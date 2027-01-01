/// One changed metadata field. Owners are indices in `Fat12ClusterMap.owners`.
/// `slot` is the byte offset of the directory slot in the volume at the time of
/// the change.
public enum DefragChange: Equatable, Sendable {
    case fatEntry(cluster: Int, from: Int, to: Int)
    /// The first cluster in the directory entry of `owner`.
    case firstCluster(owner: Int, slot: Int, from: Int, to: Int)
    /// The cluster in the `.` or `..` of the directory `owner`.
    case dot(ScanDiskDot, owner: Int, slot: Int, from: Int, to: Int)
}
