import AVFoundation
import CryptoKit
import SwiftUI

@MainActor @Observable
final class Downloads {
    private(set) var namespace = ""
    private(set) var items: [Media] = []
    private(set) var jobs: [String: String] = [:]
    private(set) var sizes: [String: Int64] = [:]
    var error: String?
    private var tasks: [String: Task<Void, Never>] = [:]
    private var folder: URL = .applicationSupportDirectory
    private let files = FileManager.default

    private func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func directory(_ item: Media) -> URL {
        folder.appending(path: hash(item.id), directoryHint: .isDirectory)
    }

    var used: String {
        ByteCountFormatter.string(fromByteCount: sizes.values.reduce(0, +), countStyle: .file)
    }

    func select(_ endpoint: Endpoint) {
        stopAll()
        namespace = hash(endpoint.base.absoluteString)
        folder = URL.applicationSupportDirectory.appending(path: "Downloads/" + namespace, directoryHint: .isDirectory)
        items = []
        sizes = [:]
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            for url in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                if url.lastPathComponent.hasPrefix("pending-") {
                    try? files.removeItem(at: url)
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
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        jobs.removeAll()
    }

    func cancel(id: String) { tasks[id]?.cancel() }

    func save(_ item: Media, using client: Client) {
        guard tasks[item.id] == nil, sizes[item.id] == nil else { return }
        let server = namespace
        jobs[item.id] = "Preparing " + item.displayTitle
        tasks[item.id] = Task {
            defer {
                if namespace == server {
                    tasks[item.id] = nil
                    jobs[item.id] = nil
                }
            }
            do { try await fetch(item, using: client) }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func fetch(_ item: Media, using api: Client) async throws {
        var media = try await api.metadata(item.id)
        let endpoint = "/api/saved-playback"
        let query = ["ratingKey": item.id]
        var status = media.savedPlayback
        if status?.ready != true {
            let response: Preparation = try await api.post(endpoint, query)
            status = response.savedPlayback
        }
        while status?.state == "saving" {
            try await Task.sleep(for: .seconds(4))
            let response: Preparation = try await api.get(endpoint, query)
            status = response.savedPlayback
        }
        try Task.checkCancellation()
        guard status?.ready == true, let path = status?.streamUrl else {
            throw ServerError.reply(status?.message ?? "The server could not prepare a copy.")
        }
        if let bytes = status?.bytes, let available = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, bytes > available {
            throw ServerError.reply("There isn't enough space on this device for this title.")
        }
        let pending = folder.appending(path: "pending-" + UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: pending, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: pending) }
        jobs[item.id] = "Downloading " + item.displayTitle
        let (source, response) = try await api.network.download(from: api.endpoint.url(path))
        let target = pending.appending(path: "video.mp4")
        try files.moveItem(at: source, to: target)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let bytes = fileSize(target), bytes > 0, bytes == (status?.bytes ?? bytes),
              response.expectedContentLength < 0 || bytes == response.expectedContentLength,
              try await AVURLAsset(url: target).load(.isPlayable) else {
            throw ServerError.reply("The download was incomplete or unplayable.")
        }

        jobs[item.id] = "Saving subtitles for " + item.displayTitle
        if let poster = media.posterUrl, let data = try? await api.data(poster) {
            try data.write(to: pending.appending(path: "poster"))
        }
        var available: [Caption] = []
        let tracks = media.tracks
        for track in tracks {
            try Task.checkCancellation()
            guard let url = track.subtitleUrl, let data = try? await api.data(url), !data.isEmpty else { continue }
            try data.write(to: pending.appending(path: hash(track.id) + ".vtt"))
            available.append(track)
        }
        try Task.checkCancellation()
        media.subtitles = available
        try JSONEncoder().encode(media).write(to: pending.appending(path: "item.json"), options: .atomic)
        try files.moveItem(at: pending, to: directory(media))
        sizes[item.id] = bytes
        items.insert(media, at: 0)
        if available.count != tracks.count {
            error = "Video saved. \(tracks.count - available.count) subtitle tracks were unavailable."
        }
    }
}
