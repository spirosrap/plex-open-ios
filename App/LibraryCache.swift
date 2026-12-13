import CryptoKit
import Network
import SwiftUI

func cacheKey(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
}

@MainActor
final class LibraryCache {
    private struct Snapshot: Codable {
        let saved: Date
        let selection: Selection
        let payload: Bootstrap
    }

    private var folder: URL?
    private var metadata: [String: (Date, Media)] = [:]
    private var fetching: [String: Task<UIImage?, Never>] = [:]
    private let images = NSCache<NSString, UIImage>()
    private let files = FileManager.default
    private var revision = 0

    func select(_ namespace: String) {
        let path = URL.cachesDirectory.appending(path: "Library/" + namespace, directoryHint: .isDirectory)
        guard folder != path else { return }
        reset()
        folder = path
        images.totalCostLimit = 72 * 1024 * 1024
        try? files.createDirectory(at: path, withIntermediateDirectories: true)
        Task.detached(priority: .utility) { Self.prune(path) }
    }

    func reset(erase: Bool = false) {
        revision += 1
        for task in fetching.values { task.cancel() }
        fetching = [:]
        images.removeAllObjects()
        metadata.removeAll()
        if erase, let folder { try? files.removeItem(at: folder) }
        folder = nil
    }

    func clearImages() {
        guard let path = folder else { return }
        reset(erase: true)
        select(path.lastPathComponent)
    }

    private nonisolated static func prune(_ folder: URL) {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let children = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) else { return }
        let entries = children.compactMap { file -> (URL, Date, Int)? in
            guard let attrs = try? file.resourceValues(forKeys: keys),
                  let time = attrs.contentModificationDate, let size = attrs.fileSize else { return nil }
            return (file, time, size)
        }.sorted { $0.1 > $1.1 }
        var bytes = 0
        for (file, date, size) in entries {
            bytes += size
            if bytes > 180 * 1024 * 1024 || date.timeIntervalSinceNow < -604800 {
                try? files.removeItem(at: file)
            }
        }
    }

    func snapshot(for selection: Selection) -> Bootstrap? {
        guard let url = folder?.appending(path: "startup.json"),
              let data = try? Data(contentsOf: url),
              let result = try? JSONDecoder().decode(Snapshot.self, from: data),
              result.selection == selection, result.payload.authenticated,
              (-60...0).contains(result.saved.timeIntervalSinceNow) else { return nil }
        return result.payload
    }

    func save(_ payload: Bootstrap, selection: Selection) {
        guard let file = folder?.appending(path: "startup.json") else { return }
        let snapshot = Snapshot(saved: Date(), selection: selection, payload: payload)
        try? JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
    }

    func invalidateMetadata() {
        metadata.removeAll()
        if let file = folder?.appending(path: "startup.json") { try? files.removeItem(at: file) }
    }

    func insert(_ items: [Media]) {
        if metadata.count + items.count > 72 { metadata.removeAll() }
        for item in items { metadata[item.id] = (Date(), item) }
    }

    func fresh(_ id: String) -> Media? {
        guard let (time, media) = metadata[id], time.timeIntervalSinceNow > -15 else { return nil }
        return media
    }

    func artwork(source: String?, local: URL?, api: Client?) async -> UIImage? {
        guard let path = local?.path ?? source, let folder else { return nil }
        let key = cacheKey(path)
        if let image = images.object(forKey: key as NSString) { return image }
        if let existing = fetching[key] { return await existing.value }
        let file = folder.appending(path: key)
        let version = revision
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            var data = try? Data(contentsOf: local ?? file)
            if data == nil, let api, let source {
                data = try? await api.data(source)
                if !Task.isCancelled, let data { try? data.write(to: file, options: .atomic) }
            }
            guard !Task.isCancelled, let data, let image = UIImage(data: data) else { return nil }
            return await image.byPreparingForDisplay() ?? image
        }
        fetching[key] = task
        let result = await task.value
        guard version == revision else { return nil }
        fetching[key] = nil
        if let result {
            images.setObject(result, forKey: key as NSString, cost: Int(result.size.width * result.size.height * 4))
        }
        return result
    }
}

@Observable @MainActor
final class Reachability {
    private let monitor = NWPathMonitor()
    private(set) var status = ConnectionStatus()
    private var failure: Error?

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let restricted = path.status == .unsatisfied &&
                [.cellularDenied, .localNetworkDenied, .wifiDenied].contains(path.unsatisfiedReason)
            let current = ConnectionStatus(available: path.status == .satisfied,
                                           privateRoute: Self.hasPrivateRoute(), restricted: restricted)
            Task { @MainActor in
                if self?.status != current { self?.failure = nil }
                self?.status = current
            }
        }
        monitor.start(queue: DispatchQueue(label: "PlexOpen.Network"))
    }

    // Only inspect local tunnel addresses. A generic VPN is not evidence of a tailnet route.
    private nonisolated static func hasPrivateRoute() -> Bool {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return false }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            guard entry.ifa_flags & UInt32(IFF_UP) != 0, String(cString: entry.ifa_name).hasPrefix("utun"),
                  let address = entry.ifa_addr else { continue }
            let bytes: [UInt8]
            switch Int32(address.pointee.sa_family) {
            case AF_INET:
                let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                bytes = withUnsafeBytes(of: ip) { Array($0) }
            case AF_INET6:
                let ip = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                bytes = withUnsafeBytes(of: ip) { Array($0) }
            default: continue
            }
            if ConnectionStatus.tailnetAddress(bytes) { return true }
        }
        return false
    }

    func report(_ error: Error?) { failure = error }

    func explanation(tailnet: Bool) -> String {
        status.message(tailnet: tailnet, failure: failure)
    }
}
