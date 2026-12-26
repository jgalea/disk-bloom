import Foundation

/// Why free space does not move by as much as you just deleted.
///
/// Time Machine keeps local APFS snapshots on the boot volume, and a snapshot
/// pins the blocks of every file it captured. Delete 11 GB and `df` can report
/// the same free space afterwards, because the blocks belong to a snapshot
/// until it expires. The space is not lost, and it is not leaked; it is held.
public struct VolumeInsight: Sendable, Equatable {
    /// Bytes macOS will hand back automatically when a volume runs low.
    public let purgeableBytes: Int64
    /// Local Time Machine snapshots pinning blocks on this volume.
    public let localSnapshots: [String]

    public var snapshotCount: Int { localSnapshots.count }

    /// Bytes the volume really has in use, 0 when unknown.
    public let usedBytes: Int64

    /// APFS clones share blocks, but each copy is listed at full size, so a
    /// whole-volume scan can add up to more than the disk holds. Deleting one
    /// copy of a clone frees nothing until the last copy goes.
    public func cloneNote(scannedBytes: Int64) -> String? {
        let shared = scannedBytes - usedBytes
        guard usedBytes > 0, shared > max(1 << 30, usedBytes / 50) else { return nil }
        return "The files listed add up to \(formatted(shared)) more than the disk has in use, because cloned copies share space. Package caches and node_modules can free less than their listed size."
    }

    public var holdsSpaceBack: Bool { snapshotCount > 0 || purgeableBytes > 0 }

    public init(purgeableBytes: Int64, localSnapshots: [String], usedBytes: Int64 = 0) {
        self.purgeableBytes = purgeableBytes
        self.localSnapshots = localSnapshots
        self.usedBytes = usedBytes
    }

    /// One sentence for the UI, or nil when nothing is being held back.
    public var explanation: String? {
        guard holdsSpaceBack else { return nil }
        var parts: [String] = []
        if snapshotCount > 0 {
            let noun = snapshotCount == 1 ? "snapshot is" : "snapshots are"
            parts.append("\(snapshotCount) local Time Machine \(noun) pinning blocks from deleted files")
        }
        if purgeableBytes > 0 {
            parts.append("\(formatted(purgeableBytes)) is purgeable and comes back automatically under disk pressure")
        }
        return parts.joined(separator: ", and ") + "."
    }

    private func formatted(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private static let dataVolume = "/System/Volumes/Data"

    /// Whether a scan root covers the volume, so totals can be compared.
    public static func isWholeVolume(_ path: String) -> Bool {
        path == "/" || path == dataVolume
    }

    public static func measure(volume: URL = URL(fileURLWithPath: "/")) -> VolumeInsight {
        VolumeInsight(
            purgeableBytes: purgeable(volume: volume),
            localSnapshots: snapshots(volume: volume),
            // "/" is the sealed system volume; the files live on Data.
            usedBytes: used(volume: isWholeVolume(volume.path) ? URL(fileURLWithPath: dataVolume) : volume)
        )
    }

    private static func purgeable(volume: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        guard let values = try? volume.resourceValues(forKeys: keys),
              let important = values.volumeAvailableCapacityForImportantUsage,
              let free = values.volumeAvailableCapacity
        else { return 0 }
        // "Important usage" includes space macOS would purge to make room;
        // the difference over plain free space is what is currently held.
        return max(0, Int64(important) - Int64(free))
    }

    /// Space used by this volume alone; other volumes share the container's
    /// free space, so total minus free would overstate it.
    private static func used(volume: URL) -> Int64 {
        var attributes = attrlist()
        attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attributes.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_SPACEUSED)
        var buffer = [UInt8](repeating: 0, count: 64)
        guard getattrlist(volume.path, &attributes, &buffer, buffer.count, 0) == 0 else { return 0 }
        return buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
    }

    private static func snapshots(volume: URL) -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tmutil")
        process.arguments = ["listlocalsnapshots", volume.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("com.apple.TimeMachine.") }
    }
}
