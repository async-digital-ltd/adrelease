/// A stable, machine-independent digest of the derived graph model. Computed over the canonical
/// (sorted) node and edge sets — never over raw `dump-package` JSON, whose key ordering, `traits`
/// arrays, and absolute `fileSystem` paths would leak in and make the digest non-portable. A
/// local-path edge contributes its identity only (via `canonicalToken`), so moving a checkout does
/// not change the digest of an otherwise-identical graph.
public enum Digest {
    public static func canonical(of graph: DependencyGraph) -> String {
        var lines: [String] = []
        lines.append("nodes:" + graph.nodes.map(\.rawValue).sorted().joined(separator: ","))
        let edgeLines =
            graph.edges
            .map { "\($0.dependency)>\($0.dependent)|\($0.requirement.canonicalToken)" }
            .sorted()
        lines.append(contentsOf: edgeLines)
        return fnv1a64Hex(lines.joined(separator: "\n"))
    }

    /// FNV-1a 64-bit. Not cryptographic — this is a change-detection fingerprint, and a pure-Swift
    /// hash keeps `AdReleaseKit` free of any framework dependency.
    static func fnv1a64Hex(_ string: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        let prime: UInt64 = 0x0000_0100_0000_01b3
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* prime
        }
        return String(hash, radix: 16)
    }
}
