import Foundation

enum ArchiveCheck {
    // The server streams ZIP64 without Content-Length. Require a complete end record.
    static func complete(_ file: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard size >= 22 else { return false }
        try handle.seek(toOffset: 0)
        guard try handle.read(upToCount: 4) == Data([0x50, 0x4b, 3, 4]) else { return false }
        try handle.seek(toOffset: size - 22)
        guard let footer = try handle.read(upToCount: 22), footer.count == 22 else { return false }
        return footer.starts(with: [0x50, 0x4b, 5, 6]) && footer.suffix(2) == Data([0, 0])
    }
}
