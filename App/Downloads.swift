import AVFoundation
import SwiftUI
import UserNotifications

@MainActor @Observable
final class Downloads {
    static let shared = Downloads()
    private let transfers = TransferDelegate.shared
    private var active: [String: Transfer] = [:]
    private var repairs: Task<Void, Never>?
    private var finishing: Set<UUID> = []
    private(set) var progressByID: [String: Double] = [:]
    private(set) var archives: [String: URL] = [:]
    private(set) var serverCopies: [String: SavedStream] = [:]
    private(set) var preparing = Set<String>()
    private(set) var namespace = ""
    private(set) var items: [Media] = []
    private(set) var jobs: [String: String] = [:]
    private(set) var sizes: [String: Int64] = [:]
    var error: String?
    private var tasks: [String: Task<Void, Never>] = [:]
    private var folder: URL = .applicationSupportDirectory
    private let files = FileManager.default

    private func hash(_ value: String) -> String { cacheKey(value) }

    private func directory(_ item: Media) -> URL {
        folder.appending(path: hash(item.id), directoryHint: .isDirectory)
    }

    var used: String {
        let archiveBytes = archives.values.compactMap(fileSize).reduce(0, +)
        return ByteCountFormatter.string(fromByteCount: sizes.values.reduce(archiveBytes, +), countStyle: .file)
    }

    var free: String {
        guard let bytes = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage else { return "Unknown" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func select(_ endpoint: Endpoint) {
        if namespace == hash(endpoint.base.absoluteString) { return }
        if !namespace.isEmpty { stopAll() }
        namespace = hash(endpoint.base.absoluteString)
        folder = URL.applicationSupportDirectory.appending(path: "Downloads/" + namespace, directoryHint: .isDirectory)
        items = []
        sizes = [:]
        archives = [:]
        serverCopies = [:]
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            for url in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                if url.lastPathComponent.hasPrefix("pending-") {
                    if let job = Transfer.read(url), job.namespace == namespace {
                        restore(job)
                    } else { try? files.removeItem(at: url) }
                    continue
                }
                if url.lastPathComponent.hasPrefix("archive-") {
                    if let file = try? files.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                        .first(where: { $0.pathExtension == "zip" }) {
                        archives[String(url.lastPathComponent.dropFirst(8))] = file
                    }
                    continue
                }
                guard let data = try? Data(contentsOf: url.appending(path: "item.json")),
                      let media = try? JSONDecoder().decode(Media.self, from: data),
                      directory(media).lastPathComponent == url.lastPathComponent,
                      let size = fileSize(url.appending(path: "video.mp4")), size > 0 else { continue }
                items.append(media)
                sizes[media.id] = size
            }
            items.sort { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        } catch { self.error = error.localizedDescription }
    }

    private func fileSize(_ url: URL) -> Int64? {
        (try? files.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    func video(_ media: Media) -> URL? {
        let file = directory(media).appending(path: "video.mp4")
        guard let size = sizes[media.id], fileSize(file) == size else { return nil }
        return file
    }

    func poster(_ media: Media) -> URL? {
        guard sizes[media.id] != nil else { return nil }
        let file = directory(media).appending(path: "poster")
        return files.fileExists(atPath: file.path) ? file : nil
    }

    func subtitle(_ media: Media, _ track: Caption) -> URL {
        directory(media).appending(path: hash(track.id) + ".vtt")
    }

    func update(_ media: Media) {
        guard let index = items.firstIndex(of: media) else { return }
        items[index].viewOffset = media.viewOffset
        items[index].viewCount = media.viewCount
        items[index].introMarker = media.introMarker
        items[index].introAnalysis = media.introAnalysis
        try? JSONEncoder().encode(items[index]).write(to: directory(media).appending(path: "item.json"), options: .atomic)
    }

    func keep(_ track: Caption, for media: Media, using api: Client) async throws {
        guard let path = track.subtitleUrl, video(media) != nil else { return }
        let server = namespace
        let data = try await api.data(path)
        try Task.checkCancellation()
        guard namespace == server, let index = items.firstIndex(of: media) else { return }
        guard !data.isEmpty else { throw ServerError.reply("The subtitle file was empty.") }
        var saved = items[index]
        saved.subtitles = [track] + saved.tracks.filter { $0.id != track.id }
        try data.write(to: subtitle(saved, track), options: .atomic)
        try JSONEncoder().encode(saved).write(to: directory(saved).appending(path: "item.json"), options: .atomic)
        items[index] = saved
    }

    func remove(_ item: Media) throws {
        guard sizes[item.id] != nil else { return }
        try files.removeItem(at: directory(item))
        items.removeAll { $0.id == item.id }
        sizes[item.id] = nil
    }

    func stopAll() {
        stopRepairs()
        if !namespace.isEmpty {
            for url in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                where url.lastPathComponent.hasPrefix("preparing-") {
                try? files.removeItem(at: url)
            }
        }
        for job in active.values { transfers.cancel(job) }
        active = [:]
        progressByID = [:]
        preparing = []
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        jobs.removeAll()
    }

    func cancel(id: String) {
        tasks[id]?.cancel()
        if let job = active[id] { cancelTransfer(job) }
    }

    func cancelTransfer(_ job: Transfer) {
        transfers.cancel(job)
        if active[job.item.id]?.id == job.id { clear(job.item.id) }
    }

    private func clear(_ id: String) {
        active[id] = nil
        progressByID[id] = nil
        jobs[id] = nil
    }

    func progress(_ key: String, written: Int64, expected: Int64) {
        guard let job = active.values.first(where: { $0.key == key }) else { return }
        let id = job.item.id
        let total = job.expectedBytes ?? expected
        if total > 0 {
            let percent = min(100, Int(Double(written) * 100 / Double(total)))
            guard progressByID[id] != Double(percent) / 100 else { return }
            progressByID[id] = Double(percent) / 100
            jobs[id] = "\(job.item.displayTitle) / \(percent)%"
            if percent > 0 && percent < 100 && percent % 25 == 0 && UIApplication.shared.applicationState != .active {
                transfers.notify(job, text: "\(percent)% downloaded", active: true)
            }
        } else {
            let label = ByteCountFormatter.string(fromByteCount: written, countStyle: .file)
            jobs[id] = "ZIP / \(label) / \(job.item.displayTitle)"
        }
    }

    func failed(_ job: Transfer, message: String) {
        transfers.notify(job, text: "Download failed", active: false)
        if active[job.item.id]?.id == job.id {
            clear(job.item.id)
            error = message
        }
    }

    private func restore(_ job: Transfer) {
        active[job.item.id] = job
        jobs[job.item.id] = "Downloading " + job.item.displayTitle
        if files.fileExists(atPath: job.payload.path) { finish(job); return }
        Task {
            let all = await transfers.session.allTasks
            guard active[job.item.id]?.id == job.id else { return }
            if let task = all.first(where: { $0.taskDescription == job.key }) {
                progress(job.key, written: task.countOfBytesReceived, expected: task.countOfBytesExpectedToReceive)
            } else if files.fileExists(atPath: job.payload.path) { finish(job) }
            else {
                cancelTransfer(job)
                error = "Download interrupted. Start the download again."
            }
        }
    }

    func finish(_ job: Transfer) {
        let id = job.item.id
        guard namespace == job.namespace, active[id]?.id == job.id, finishing.insert(job.id).inserted else { return }
        jobs[id] = "Verifying " + job.item.displayTitle
        Task {
            defer { finishing.remove(job.id) }
            do {
                guard let bytes = fileSize(job.payload), bytes > 0 else { throw ServerError.media }
                if job.kind == .video {
                    let playable = try await AVURLAsset(url: job.payload).load(.isPlayable)
                    guard active[id]?.id == job.id else { return }
                    guard playable else { throw ServerError.reply("The saved video isn't playable.") }
                    try JSONEncoder().encode(job.item).write(to: job.folder.appending(path: "item.json"), options: .atomic)
                    let destination = directory(job.item)
                    try files.moveItem(at: job.folder, to: destination)
                    try? files.removeItem(at: destination.appending(path: "transfer.json"))
                    sizes[id] = bytes
                    items.insert(job.item, at: 0)
                } else {
                    let target = folder.appending(path: "archive-" + hash(id), directoryHint: .isDirectory)
                    try files.createDirectory(at: target, withIntermediateDirectories: true)
                    let name = String(job.item.displayTitle.prefix(50)).components(separatedBy:
                        CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: "-")
                    let output = target.appending(path: name + " + subtitles.zip")
                    try files.moveItem(at: job.payload, to: output)
                    archives[hash(id)] = output
                    try? files.removeItem(at: job.folder)
                }
                transfers.notify(job, text: job.kind == .video ? "Ready offline" : "ZIP ready in Downloads", active: false)
                clear(id)
            } catch {
                guard active[id]?.id == job.id else { return }
                failed(job, message: error.localizedDescription)
                try? files.removeItem(at: job.folder)
            }
        }
    }

    func archive(_ item: Media) -> URL? { archives[hash(item.id)] }

    func removeArchive(_ url: URL) throws {
        guard let key = archives.first(where: { $0.value == url })?.key else { return }
        try files.removeItem(at: url.deletingLastPathComponent())
        archives[key] = nil
    }

    func save(_ item: Media, using client: Client, kind: Transfer.Kind = .video) {
        guard jobs[item.id] == nil, !preparing.contains(item.id),
              kind == .video ? sizes[item.id] == nil : archive(item) == nil else { return }
        let server = namespace
        let record = folder.appending(path: "preparing-" + hash(item.id))
        if kind == .video {
            do { try JSONEncoder().encode(item).write(to: record, options: .atomic) }
            catch { self.error = error.localizedDescription; return }
        }
        jobs[item.id] = "Preparing " + item.displayTitle
        tasks[item.id] = Task {
            defer {
                if namespace == server && (!Task.isCancelled || tasks[item.id]?.isCancelled == true) {
                    if kind == .video { try? files.removeItem(at: record) }
                    tasks[item.id] = nil
                    if active[item.id] == nil { jobs[item.id] = nil }
                }
            }
            do {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                try Task.checkCancellation()
                let media = try await client.metadata(item.id)
                try Task.checkCancellation()
                if kind == .original {
                    guard let path = media.downloadOriginalUrl else { throw ServerError.media }
                    let job = Transfer(id: UUID(), namespace: server, kind: kind, item: media, expectedBytes: nil)
                    try queue(job, path: path, using: client)
                } else { try await fetch(media, using: client) }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func queue(_ job: Transfer, path: String, using api: Client) throws {
        try Task.checkCancellation()
        guard job.namespace == namespace else { throw CancellationError() }
        try transfers.enqueue(job, url: api.endpoint.url(path))
        jobs[job.item.id] = "Downloading " + job.item.displayTitle
        active[job.item.id] = job
    }

    func serverCopy(_ item: Media, using api: Client, delete: Bool) {
        let id = item.id
        guard jobs[id] == nil, preparing.insert(id).inserted else { return }
        tasks[id] = Task {
            defer {
                if !Task.isCancelled { preparing.remove(id); tasks[id] = nil }
            }
            do {
                if delete {
                    let response: Preparation = try await api.post("/api/saved-playback", ["ratingKey": id, "action": "delete"])
                    try Task.checkCancellation()
                    serverCopies[id] = response.savedPlayback
                } else {
                    _ = try await prepare(id, using: api)
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func prepare(_ id: String, using api: Client) async throws -> SavedStream {
        let path = "/api/saved-playback"
        let query = ["ratingKey": id]
        var result: Preparation = try await api.post(path, query)
        for _ in 0..<720 {
            try Task.checkCancellation()
            serverCopies[id] = result.savedPlayback
            if result.savedPlayback.state != "saving" { break }
            try await Task.sleep(for: .seconds(4))
            result = try await api.get(path, query)
        }
        guard result.savedPlayback.ready == true else {
            throw ServerError.reply(result.savedPlayback.message ?? "The server copy is not ready yet.")
        }
        return result.savedPlayback
    }

    private func fetch(_ item: Media, using api: Client) async throws {
        var media = item
        let status: SavedStream
        if let saved = item.savedPlayback, saved.ready == true { status = saved }
        else { status = try await prepare(item.id, using: api) }
        try Task.checkCancellation()
        guard let path = status.streamUrl else { throw ServerError.media }
        if let bytes = status.bytes, let available = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, bytes > available {
            throw ServerError.reply("There isn't enough space on this device for this title.")
        }
        let seed = Transfer(id: UUID(), namespace: namespace, kind: .video, item: media, expectedBytes: status.bytes)
        try files.createDirectory(at: seed.folder, withIntermediateDirectories: true)
        defer { if active[item.id]?.id != seed.id { try? files.removeItem(at: seed.folder) } }
        jobs[item.id] = "Saving artwork and subtitles for " + item.displayTitle
        if let poster = media.posterUrl, let data = try? await api.data(poster) {
            try data.write(to: seed.folder.appending(path: "poster"))
        }
        var available: [Caption] = []
        let tracks = media.tracks
        for track in tracks {
            try Task.checkCancellation()
            guard let url = track.subtitleUrl, let data = try? await api.data(url), !data.isEmpty else { continue }
            try data.write(to: seed.folder.appending(path: hash(track.id) + ".vtt"))
            available.append(track)
        }
        media.subtitles = available
        media.savedPlayback = status
        let job = Transfer(id: seed.id, namespace: seed.namespace, kind: .video, item: media, expectedBytes: status.bytes)
        try queue(job, path: path, using: api)
        if available.count != tracks.count { error = "\(tracks.count - available.count) subtitle tracks were unavailable." }
    }

    func refreshMetadata(_ item: Media) {
        guard let index = items.firstIndex(of: item) else { return }
        var update = item
        update.subtitles = items[index].subtitles
        update.viewCount = items[index].viewCount
        update.viewOffset = items[index].viewOffset
        items[index] = update
        try? JSONEncoder().encode(update).write(to: directory(item).appending(path: "item.json"), options: .atomic)
    }

    func stopRepairs() { repairs?.cancel(); repairs = nil }

    func repair(using api: Client) {
        stopRepairs()
        for record in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where record.lastPathComponent.hasPrefix("preparing-") {
            guard let data = try? Data(contentsOf: record), let item = try? JSONDecoder().decode(Media.self, from: data),
                  video(item) == nil, active[item.id] == nil else {
                try? files.removeItem(at: record)
                continue
            }
            save(item, using: api)
        }
        let ids = items.map(\.id)
        repairs = Task {
            for start in stride(from: 0, to: ids.count, by: 12) {
                guard !Task.isCancelled else { return }
                guard let results = try? await api.batch(Array(ids.dropFirst(start).prefix(12))) else { continue }
                for fresh in results {
                    guard !Task.isCancelled else { return }
                    let old = items.first(where: { $0.id == fresh.id })
                    refreshMetadata(fresh)
                    if old?.posterUrl != fresh.posterUrl || poster(fresh) == nil { await refreshPoster(fresh, using: api) }
                }
            }
        }
    }

    func refreshPoster(_ item: Media, using api: Client) async {
        let server = namespace
        guard let path = item.posterUrl, video(item) != nil, let data = try? await api.data(path),
              namespace == server, !Task.isCancelled, video(item) != nil else { return }
        try? data.write(to: directory(item).appending(path: "poster"), options: .atomic)
    }

    func refreshTracks(_ item: Media, using api: Client) async throws -> Media {
        let server = namespace
        let fresh = try await api.metadata(item.id, refresh: true)
        guard server == namespace else { throw CancellationError() }
        if video(item) == nil { return fresh }
        for track in fresh.tracks where !files.fileExists(atPath: subtitle(item, track).path) {
            try Task.checkCancellation()
            guard server == namespace else { throw CancellationError() }
            try? await keep(track, for: item, using: api)
        }
        guard server == namespace else { throw CancellationError() }
        refreshMetadata(fresh)
        var merged = fresh
        let ids = Set(fresh.tracks.map(\.id))
        merged.subtitles = fresh.tracks + (items.first(where: { $0.id == item.id })?.tracks ?? []).filter { !ids.contains($0.id) }
        return merged
    }
}
