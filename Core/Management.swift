import Foundation

struct MovieCollection: Decodable, Identifiable {
    let ratingKey, title: String
    let childCount: Int
    let editable, smart, member: Bool
    var id: String { ratingKey }
    var writable: Bool { editable && !smart }
}

struct CollectionMembership: Decodable {
    let ratingKey: String
    let collections: [MovieCollection]
    let item: Media?
}

enum CollectionChange {
    case membership(MovieCollection)
    case create(String)
    case rename(MovieCollection, String)
    case delete(MovieCollection)

    func fields(movie: Media) throws -> [String: Any] {
        guard movie.type == "movie" else { throw ServerError.media }
        var values: [String: Any] = ["ratingKey": movie.id]
        switch self {
        case .membership(let list), .rename(let list, _), .delete(let list):
            guard list.writable else { throw ServerError.reply("Smart collections are read-only.") }
            values["collectionRatingKey"] = list.id
        case .create: break
        }
        switch self {
        case .create(let name), .rename(_, let name):
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...120).contains(title.count), title.rangeOfCharacter(from: .controlCharacters) == nil
            else { throw ServerError.reply("Enter a collection name of 1 to 120 characters.") }
            values["title"] = title
            if case .create = self { values["action"] = "create" }
            else { values["action"] = "rename" }
        case .delete: values["action"] = "delete"
        case .membership(let list): values["member"] = !list.member
        }
        return values
    }
}

struct MatchResults: Decodable {
    let ratingKey: String
    let results: [Candidate]
}

struct Candidate: Decodable, Identifiable {
    let guid, name, type: String
    let year: Int?
    let summary, posterUrl: String?
    let posterCanApply, best, current: Bool
    var id: String { guid }
    var label: String { name + (year.map { " (\($0))" } ?? "") }
    var externalPoster: URL? {
        guard let posterUrl, let url = URL(string: posterUrl), url.scheme == "https",
              url.host == "images.plex.tv", url.user == nil, url.password == nil, url.port == nil
        else { return nil }
        return url
    }
}

struct MetadataUpdate: Decodable {
    let ok: Bool
    let pending: Bool?
    let item: Media
}

enum MetadataAction {
    case refresh, match(Candidate), poster(Candidate)

    func request(for media: Media) throws -> (String, [String: Any]) {
        guard media.matchable else { throw ServerError.media }
        var fields: [String: Any] = ["ratingKey": media.id]
        switch self {
        case .refresh: return ("/api/media-refresh", fields)
        case .poster(let choice):
            guard choice.type == media.type, choice.posterCanApply, let url = choice.externalPoster
            else { throw ServerError.reply("This poster can't be applied separately.") }
            fields["posterUrl"] = url.absoluteString
            return ("/api/media-poster", fields)
        case .match(let choice):
            guard choice.type == media.type else { throw ServerError.media }
            fields["guid"] = choice.guid
            fields["name"] = choice.name
            fields["year"] = choice.year
            return ("/api/media-match", fields)
        }
    }
}

struct DeletePlan: Decodable {
    struct Torrent: Decodable {
        let name: String
        let complete, containsOtherFiles: Bool
    }
    let ratingKey, type, title, confirmationToken, confirmationPhrase, totalSizeText: String
    let enabled, canDelete: Bool
    let blockReason: String?
    let hardLinkCopies, fileCount, folderCount: Int
    let files, folders, warnings: [String]
    let torrents: [Torrent]

    func confirmation(for item: Media, typed: String) -> [String: String]? {
        guard enabled, canDelete, blockReason?.isEmpty != false, item.playable, item.id == ratingKey,
              item.type == type, !confirmationToken.isEmpty, typed == "DELETE", typed == confirmationPhrase,
              !files.isEmpty || !folders.isEmpty, fileCount > 0, folderCount == folders.count,
              torrents.allSatisfy(\.complete) else { return nil }
        return ["ratingKey": ratingKey, "confirmationToken": confirmationToken, "confirmation": typed]
    }
}

struct DeletedMedia: Decodable {
    let ok: Bool
    let ratingKey, deletedSizeText: String
    let deletedFileCount: Int
    let warnings: [String]
}

extension Client {
    func changeCollections(_ change: CollectionChange, movie: Media) async throws -> CollectionMembership {
        let fields = try change.fields(movie: movie)
        let path = fields["action"] == nil ? "/api/collection-membership" : "/api/collection-management"
        let response: CollectionMembership = try await post(path, fields)
        guard response.ratingKey == movie.id else { throw ServerError.media }
        return response
    }

    func deleteMedia(_ item: Media, plan: DeletePlan, typed: String) async throws -> DeletedMedia {
        guard let fields = plan.confirmation(for: item, typed: typed) else {
            throw ServerError.reply("Review this title again before deleting.")
        }
        let response: DeletedMedia = try await post("/api/media-delete", fields)
        guard response.ok && response.ratingKey == item.id else { throw ServerError.media }
        return response
    }
}
