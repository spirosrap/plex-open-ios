import Foundation

enum OfflineCopy {
    static func expectedBytes(_ item: Media, actual: Int64?) -> Int64? {
        if let bytes = item.offlineVideoBytes, bytes > 0 { return bytes }
        // Older versions saved the server's preparation receipt alongside the MP4.
        if let stream = item.savedPlayback, stream.ready == true, let bytes = stream.bytes, bytes > 0 {
            return bytes
        }
        guard let actual, actual > 0 else { return nil }
        return actual
    }

    static func complete(expected: Int64?, actual: Int64?) -> Bool {
        guard let expected, expected > 0 else { return false }
        return expected == actual
    }

    static func size(in folder: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(at: folder,
                includingPropertiesForKeys: Array(keys)) else { return 0 }
        return entries.reduce(0) { total, url in
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let bytes = values.fileSize else { return total }
            return total + Int64(bytes)
        }
    }
}
