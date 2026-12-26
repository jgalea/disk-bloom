import Foundation

/// Compact binary format for shipping a scanned tree between the privileged
/// helper and the app. Preorder walk; little-endian.
///
/// Header: "BLM2" + u32 rootPathLength + rootPath + u32 skipped
/// Node:   u8 isDirectory + u16 nameLength + name(UTF-8) + s64 modified
///         + (file: s64 size) | (directory: u32 childCount, then children)
///
/// BLM1 is the same without the modified field; it still reads, with every
/// node reporting an unknown (0) mtime.
public enum TreeSerializer {
    public enum SerializerError: Error {
        case malformed
        case unsupportedVersion
    }

    private static let magic = Array("BLM2".utf8)
    private static let legacyMagic = Array("BLM1".utf8)

    public static func write(root: FileNode, skipped: Int, to url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try write(root: root, skipped: skipped, to: handle)
    }

    /// Stream the tree into an already-open handle (e.g. a descriptor passed
    /// over XPC from the app to the privileged helper).
    public static func write(root: FileNode, skipped: Int, to handle: FileHandle) throws {
        var buffer = Data(capacity: 4 << 20)
        buffer.append(contentsOf: magic)
        appendString32(root.path, to: &buffer)
        appendInteger(UInt32(clamping: skipped), to: &buffer)

        var stack: [FileNode] = [root]
        while let node = stack.popLast() {
            buffer.append(node.isDirectory ? 1 : 0)
            appendString16(node.name, to: &buffer)
            appendInteger(UInt64(bitPattern: node.modified), to: &buffer)
            if node.isDirectory {
                appendInteger(UInt32(node.children.count), to: &buffer)
                stack.append(contentsOf: node.children.reversed())
            } else {
                appendInteger(UInt64(bitPattern: node.size), to: &buffer)
            }
            if buffer.count > (4 << 20) - 4096 {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        try handle.write(contentsOf: buffer)
    }

    /// `foldingBelow` merges anything smaller into its parent's own size, so a
    /// disk with tens of millions of files loads as a few hundred thousand
    /// nodes. Totals and modification times are unchanged.
    public static func read(from url: URL, foldingBelow floor: Int64 = 0) throws -> (root: FileNode, skipped: Int) {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try data.withUnsafeBytes { bytes in
            var reader = Reader(bytes: bytes, floor: floor)
            let prefix = Array(bytes.prefix(magic.count))
            if prefix == legacyMagic {
                reader.hasModified = false
            } else if prefix != magic {
                throw SerializerError.unsupportedVersion
            }
            guard bytes.count > magic.count + 8 else { throw SerializerError.unsupportedVersion }
            reader.offset = magic.count
            let rootPath = try reader.string(length: Int(reader.integer(UInt32.self)))
            let skipped = Int(try reader.integer(UInt32.self))
            guard case .node(let root) = try reader.entry(rootPath: rootPath), root.isDirectory else {
                throw SerializerError.malformed
            }
            return (root, skipped)
        }
    }

    // MARK: - Reading

    /// Walks the mapped file in place. A whole-disk scan is over a gigabyte
    /// and tens of millions of entries, so files that will be folded away are
    /// never turned into strings or nodes.
    private struct Reader {
        enum Entry {
            case node(FileNode)
            case folded(size: Int64, modified: Int64)
        }

        let bytes: UnsafeRawBufferPointer
        let floor: Int64
        var offset = 0
        var hasModified = true

        init(bytes: UnsafeRawBufferPointer, floor: Int64) {
            self.bytes = bytes
            self.floor = floor
        }

        mutating func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            let end = offset + MemoryLayout<T>.size
            guard end <= bytes.count else { throw SerializerError.malformed }
            defer { offset = end }
            return T(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: T.self))
        }

        mutating func string(length: Int) throws -> String {
            guard offset + length <= bytes.count else { throw SerializerError.malformed }
            defer { offset += length }
            return String(decoding: bytes[offset..<(offset + length)], as: UTF8.self)
        }

        /// Recursive; tree depth is filesystem depth.
        mutating func entry(rootPath: String? = nil) throws -> Entry {
            let isDirectory = try integer(UInt8.self) == 1
            let nameLength = Int(try integer(UInt16.self))
            let nameOffset = offset
            guard offset + nameLength <= bytes.count else { throw SerializerError.malformed }
            offset += nameLength
            var modified = hasModified ? Int64(bitPattern: try integer(UInt64.self)) : 0

            var children: [FileNode] = []
            var ownSize: Int64 = 0
            if isDirectory {
                for _ in 0..<(try integer(UInt32.self)) {
                    switch try entry() {
                    case .node(let child):
                        children.append(child)
                    case .folded(let size, let childModified):
                        ownSize += size
                        modified = max(modified, childModified)
                    }
                }
            } else {
                ownSize = Int64(bitPattern: try integer(UInt64.self))
            }
            if rootPath == nil, children.isEmpty, ownSize < floor {
                return .folded(size: ownSize, modified: modified)
            }
            let name = String(decoding: bytes[nameOffset..<(nameOffset + nameLength)], as: UTF8.self)
            return .node(FileNode(
                name: name, isDirectory: isDirectory, size: ownSize, modified: modified,
                children: children, rootPath: rootPath
            ))
        }
    }

    // MARK: - Writing

    private static func appendInteger<T: FixedWidthInteger>(_ value: T, to buffer: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { buffer.append(contentsOf: $0) }
    }

    private static func appendString16(_ string: String, to buffer: inout Data) {
        let bytes = Array(string.utf8).prefix(Int(UInt16.max))
        appendInteger(UInt16(bytes.count), to: &buffer)
        buffer.append(contentsOf: bytes)
    }

    private static func appendString32(_ string: String, to buffer: inout Data) {
        let bytes = Array(string.utf8)
        appendInteger(UInt32(bytes.count), to: &buffer)
        buffer.append(contentsOf: bytes)
    }
}
