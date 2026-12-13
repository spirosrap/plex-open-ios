import Foundation

enum Shelf: String, CaseIterable, Identifiable, Codable {
    case all, recent, unwatched, resume = "continue", collections, mylist, queue

    var id: String { rawValue }
    var name: String {
        switch self {
        case .all: "All"
        case .recent: "Recent"
        case .unwatched: "Unwatched"
        case .resume: "Continue"
        case .collections: "Collections"
        case .mylist: "My List"
        case .queue: "Queue"
        }
    }
    var allowsGenre: Bool { ![.collections, .mylist, .queue].contains(self) }
    var allowsSort: Bool { allowsGenre && self != .resume }
}

enum Ordering: String, CaseIterable, Identifiable, Codable {
    case added = "addedAt:desc", title = "titleSort", year = "year:desc", watched = "lastViewedAt:desc"
    var id: String { rawValue }
    var name: String {
        switch self {
        case .added: "Recently added"
        case .title: "Title"
        case .year: "Year"
        case .watched: "Recently watched"
        }
    }
}

struct Library: Codable, Identifiable, Hashable {
    let key: String
    let title: String
    let type: String?
    var id: String { key }
    var symbol: String { type == "show" ? "tv" : "film" }

    func label(in sections: [Library]) -> String {
        guard sections.filter({ $0.type == type }).count == 1 else { return title }
        if type == "movie" { return "Movies" }
        if type == "show" { return "TV Shows" }
        return title
    }
}

struct Selection: Hashable, Codable {
    var library: String = ""
    var shelf: Shelf = .all
    var genre = ""
    var sort: Ordering = .added

    var activeGenre: String { shelf.allowsGenre ? genre : "" }
    var showResume: Bool { shelf == .all && activeGenre.isEmpty }
    func query(start: Int = 0) -> [String: String] {
        ["view": shelf.rawValue, "start": String(start), "limit": shelf == .queue ? "100" : "30",
         "genre": activeGenre, "sort": shelf.allowsSort ? sort.rawValue : ""]
    }
}

struct Bootstrap: Codable {
    let mediaDeletionEnabled: Bool?
    struct Server: Codable { let friendlyName: String? }
    let authenticated: Bool
    let server: Server?
    let version: String?
    let libraries: [Library]?
    let selectedLibraryKey: String?
    let ratingKeys, queueRatingKeys: [String]?
    let browse: Browse?
}

struct Browse: Codable {
    let library: String
    let genres: [Library]
    let page: Page
}

struct Page: Codable {
    let items: [Media]
    let totalSize: Int?
    let ratingKeys, queueRatingKeys: [String]?
}

struct ResultItem: Decodable { let item: Media? }
struct Neighbors: Decodable { let previous, next: Media? }
struct Membership: Decodable { let ratingKeys, queueRatingKeys: [String]? }
struct Preparation: Decodable { let savedPlayback: SavedStream }
struct Auth: Decodable { let authenticated: Bool }
struct Outcome: Decodable { let ok: Bool }

struct SavedStream: Codable {
    let ready: Bool?
    let state, streamUrl, message: String?
    let bytes: Int64?
}

struct Caption: Identifiable, Codable, Hashable {
    let partId, streamId, codec: String?
    let hearingImpaired, embedded, external: Bool?
    let languageCode: String?
    let subtitleUrl: String?
    let label, language, srclang, source: String?
    let selected, supported, forced: Bool?
    let `default`: Bool?
    var id: String { subtitleUrl ?? name }
    var name: String { label ?? language ?? "Subtitle" }
    var details: String {
        let kind: String
        if embedded == true || source == "embedded" { kind = "Embedded" }
        else if source?.lowercased().contains("opensubtitles") == true { kind = "Downloaded" }
        else if external == true || source == "plex" || source == "local" { kind = "Sidecar" }
        else { kind = "Plex" }
        return [kind, codec?.uppercased(), forced == true ? "Forced" : nil,
                hearingImpaired == true ? "SDH" : nil].compactMap { $0 }.joined(separator: " / ")
    }

    func hasLanguage(_ codes: [String]) -> Bool {
        [srclang, languageCode].compactMap { $0?.lowercased() }.contains { codes.contains($0) }
    }
}

struct SubtitleSearch: Decodable {
    let results: [Match]
    let message: String?

    struct Match: Identifiable, Decodable {
        let fileId: Int?
        let fileName, release, language, languageName: String?
        let downloads: Int?
        let rating: Double?
        let trusted, hearingImpaired, aiTranslated: Bool
        var id: Int { fileId ?? -1 }

        private enum CodingKeys: CodingKey {
            case fileId, fileName, release, language, languageName, downloads, rating, trusted, hearingImpaired, aiTranslated
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            func string(_ key: CodingKeys) -> String? { try? values.decode(String.self, forKey: key) }
            func int(_ key: CodingKeys) -> Int? { (try? values.decode(Int.self, forKey: key)) ?? string(key).flatMap(Int.init) }
            func flag(_ key: CodingKeys) -> Bool { (try? values.decode(Bool.self, forKey: key)) == true }
            fileId = int(.fileId)
            fileName = string(.fileName)
            release = string(.release)
            language = string(.language)
            languageName = string(.languageName)
            downloads = int(.downloads)
            rating = (try? values.decode(Double.self, forKey: .rating)) ?? string(.rating).flatMap(Double.init)
            trusted = flag(.trusted)
            hearingImpaired = flag(.hearingImpaired)
            aiTranslated = flag(.aiTranslated)
        }

        var details: String {
            [languageName ?? language, rating.map { String(format: "%.1f/10", $0) },
             downloads.map { "\($0.formatted()) downloads" }, trusted ? "Trusted" : nil,
             hearingImpaired ? "SDH" : nil, aiTranslated ? "AI translated" : nil]
                .compactMap { $0 }.joined(separator: " / ")
        }

        func downloadLanguage(fallback: String) -> String {
            if let language, !language.isEmpty, language != "all" { return language }
            return fallback == "all" ? "und" : fallback
        }
    }
}

struct NewCaption: Decodable { let subtitle: Caption }
struct Intro: Codable {
    let type: String?
    let startTimeOffset, endTimeOffset: Int64

    func isVisible(at ms: Double) -> Bool {
        (type == nil || type == "intro") && startTimeOffset >= 0 &&
        Double(endTimeOffset) - Double(startTimeOffset) > 3_000 &&
        ms >= max(0, Double(startTimeOffset) - 2_000) && ms < Double(endTimeOffset) - 500
    }

    func target(duration: Int64?) -> Int64 {
        let landing = min(Int64.max - 200, endTimeOffset) + 200
        guard let duration, duration > 0 else { return landing }
        return min(landing, max(0, duration - 250))
    }
}

struct Analysis: Codable {
    let state: String
    var finished: Bool { ["ready", "failed", "disabled", "unavailable"].contains(state) }
}

struct MarkerResponse: Decodable {
    let ratingKey: String
    let introMarker: Intro?
    let introAnalysis: Analysis?
}

struct Media: Identifiable, Codable, Hashable {
    struct Info: Codable {
        let partId: String?
        let file, videoResolution, container, videoCodec, audioCodec: String?
    }
    struct Playback: Codable {
        let compatibilityTranscodeRequired: Bool?
    }
    let ratingKey: String
    let type: String
    let title: String
    let summary, contentRating, grandparentTitle, durationText: String?
    let posterUrl, artUrl, streamUrl, partKey: String?
    let downloadOriginalUrl, parentRatingKey, librarySectionID: String?
    let smart: Bool?
    let updatedAt: Int64?
    let year, leafCount, childCount, index, parentIndex: Int?
    var viewCount: Int?
    let duration: Int64?
    var viewOffset: Int64?
    var savedPlayback: SavedStream?
    var offlineVideoBytes: Int64?
    let media: Info?
    let playback: Playback?
    var subtitles: [Caption]?
    var introMarker: Intro?
    var introAnalysis: Analysis?

    var id: String { ratingKey }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    var playable: Bool { type == "movie" || type == "episode" }
    var matchable: Bool { type == "movie" || type == "show" }
    var episode: Bool { type == "episode" }
    var watched: Bool { (viewCount ?? 0) > 0 }
    var code: String {
        guard episode, let index else { return "" }
        return String(format: "S%02dE%02d", parentIndex ?? 0, index)
    }
    var displayTitle: String {
        [code, title].filter { !$0.isEmpty }.joined(separator: "  ")
    }
    var posterCaption: String {
        if type == "collection" { return "\(childCount ?? leafCount ?? 0) titles" }
        if type == "season" { return leafCount.map { "\($0) episodes" } ?? "" }
        let length = type == "show" ? leafCount.map { "\($0) episodes" } : durationText
        return [year.map(String.init), length].compactMap { $0 }.joined(separator: "  \u{00b7}  ")
    }
    var resume: Int64 {
        guard let offset = viewOffset, offset >= 10_000 else { return 0 }
        if let duration, duration - offset < 30_000 { return 0 }
        return offset
    }
    var fraction: Double {
        guard let duration, duration > 0 else { return 0 }
        return min(1, Double(resume) / Double(duration))
    }

    var playLabel: String {
        guard resume > 0 else { return "Play" }
        let seconds = Int(resume / 1000)
        let clock = seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
        return "Resume " + clock
    }

    var watchedLabel: String? {
        if fraction > 0 { return "\(min(99, max(1, Int((fraction * 100).rounded()))))% watched" }
        return watched ? "Watched" : nil
    }
    var remaining: String {
        var time = durationText ?? ""
        if let duration, resume > 0 {
            let minutes = (duration - resume + 59_999) / 60_000
            let hours = minutes / 60
            time = minutes < 60 ? "\(minutes) min left"
                : "\(hours)h" + (minutes % 60 > 0 ? " \(minutes % 60)m" : "") + " left"
        }
        return [code, time].filter { !$0.isEmpty }.joined(separator: "  \u{00b7}  ")
    }
    var tracks: [Caption] {
        var seen = Set<String>()
        return (subtitles ?? []).filter {
            $0.supported != false && $0.subtitleUrl?.isEmpty == false && seen.insert($0.id).inserted
        }
    }
    var defaultTrack: Caption? {
        let choices = tracks
        if let selected = choices.first(where: { $0.selected == true }) { return selected }
        if let preferred = choices.first(where: { $0.default == true || $0.forced == true }) { return preferred }
        return choices.first { $0.hasLanguage(["el", "ell", "gre"]) }
            ?? choices.first { $0.hasLanguage(["en", "eng"]) } ?? choices.first
    }
    var subtitleQuery: String {
        guard let file = media?.file, !file.isEmpty else { return displayTitle }
        return URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
    }
    var needsHLS: Bool {
        if playback?.compatibilityTranscodeRequired == true { return true }
        return !["mp4", "mov", "m4v"].contains(media?.container?.lowercased() ?? "")
    }

    func subtitleSelection(_ choice: String) -> [String: String]? {
        let track = tracks.first { $0.id == choice }
        guard let part = track?.partId ?? media?.partId,
              let stream = choice == "off" ? "0" : track?.streamId,
              [part, stream].allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } })
        else { return nil }
        return ["ratingKey": id, "partId": part, "streamId": stream]
    }

    func matches(_ text: String) -> Bool {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || [displayTitle, grandparentTitle, year.map(String.init)]
            .compactMap { $0 }.joined(separator: " ").localizedStandardContains(term)
    }
}
