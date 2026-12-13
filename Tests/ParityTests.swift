import XCTest
@testable import PlexOpenCore

final class ParityTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ fields: [String: Any]) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func movie(_ fields: [String: Any] = [:]) throws -> Media {
        try decode(Media.self, fields.merging(["ratingKey": "7", "type": "movie", "title": "North"]) { a, _ in a })
    }

    private var preview: [String: Any] {
        ["ratingKey": "7", "type": "movie", "title": "North", "enabled": true, "canDelete": true,
         "confirmationToken": "fixture", "confirmationPhrase": "DELETE", "totalSizeText": "2 GB",
         "fileCount": 3, "folderCount": 1, "hardLinkCopies": 1, "folders": ["movies/North"],
         "files": ["linked/North.mkv"], "warnings": ["Linked copy"], "torrents": []]
    }

    func testDeletionRequiresExactConsentAndServerPlan() throws {
        let plan = try decode(DeletePlan.self, preview)
        let item = try movie()
        for value in ["", "delete", "Delete", " DELETE", "DELETE\n"] {
            XCTAssertNil(plan.confirmation(for: item, typed: value))
        }
        XCTAssertEqual(plan.confirmation(for: item, typed: "DELETE"),
                       ["ratingKey": "7", "confirmationToken": "fixture", "confirmation": "DELETE"])
        XCTAssertNil(plan.confirmation(for: try movie(["ratingKey": "8"]), typed: "DELETE"))
        XCTAssertNil(plan.confirmation(for: try movie(["type": "show"]), typed: "DELETE"))
    }

    func testBlockedAndIncompletePreviewsFailClosed() throws {
        let invalid: [[String: Any]] = [
            ["enabled": false], ["canDelete": false], ["blockReason": "busy"], ["confirmationToken": ""],
            ["confirmationPhrase": "ok"], ["folders": [], "files": [], "folderCount": 0],
            ["torrents": [["name": "active", "complete": false, "containsOtherFiles": true]]]
        ]
        for change in invalid {
            let plan = try decode(DeletePlan.self, preview.merging(change) { _, new in new })
            XCTAssertNil(plan.confirmation(for: try movie(), typed: "DELETE"))
        }
    }

    func testManualCollectionsAndSmartGuards() throws {
        var row: [String: Any] = ["ratingKey": "19", "title": "Favorites", "member": false,
                                  "smart": false, "editable": true, "childCount": 2]
        let collection = try decode(MovieCollection.self, row)
        let item = try movie()
        let fields = try CollectionChange.membership(collection).fields(movie: item)
        XCTAssertEqual(fields["member"] as? Bool, true)
        XCTAssertEqual(fields["collectionRatingKey"] as? String, "19")
        XCTAssertNil(fields["action"])
        XCTAssertEqual(try CollectionChange.create(" Art ").fields(movie: item)["title"] as? String, "Art")
        XCTAssertEqual(try CollectionChange.rename(collection, "New").fields(movie: item)["action"] as? String, "rename")
        XCTAssertThrowsError(try CollectionChange.create("  ").fields(movie: item))
        XCTAssertThrowsError(try CollectionChange.create(String(repeating: "A", count: 121)).fields(movie: item))
        row["smart"] = true
        let smart = try decode(MovieCollection.self, row)
        for action in [CollectionChange.membership(smart), .rename(smart, "Film"), .delete(smart)] {
            XCTAssertThrowsError(try action.fields(movie: item))
        }
    }

    func testPosterOnlyCannotReplaceMatch() throws {
        var result: [String: Any] = ["guid": "plex://movie/test", "name": "Example", "type": "movie",
                                    "posterUrl": "https://images.plex.tv/test", "posterCanApply": true,
                                    "current": false, "best": true]
        let candidate = try decode(Candidate.self, result)
        let item = try movie()
        let (path, fields) = try MetadataAction.poster(candidate).request(for: item)
        XCTAssertEqual(path, "/api/media-poster")
        XCTAssertEqual(Set(fields.keys), ["ratingKey", "posterUrl"])
        let match = try MetadataAction.match(candidate).request(for: item)
        XCTAssertEqual(match.0, "/api/media-match")
        XCTAssertNil(match.1["posterUrl"])
        XCTAssertEqual(try MetadataAction.refresh.request(for: item).0, "/api/media-refresh")
        result["posterUrl"] = "https://images.plex.tv.invalid/fake"
        XCTAssertThrowsError(try MetadataAction.poster(decode(Candidate.self, result)).request(for: item))
        XCTAssertThrowsError(try MetadataAction.match(candidate).request(for: movie(["type": "episode"])))
    }

    func testSubtitleSelectionDoesNotDisablePlexForASidecar() throws {
        let item = try movie(["media": ["partId": "11"], "subtitles": [
            ["subtitleUrl": "/a", "partId": "12", "streamId": "4"],
            ["subtitleUrl": "/b", "source": "local"]]])
        XCTAssertEqual(item.subtitleSelection("/a"), ["ratingKey": "7", "partId": "12", "streamId": "4"])
        XCTAssertEqual(item.subtitleSelection("off"), ["ratingKey": "7", "partId": "11", "streamId": "0"])
        XCTAssertNil(item.subtitleSelection("/b"))
        XCTAssertNil(item.subtitleSelection("unknown"))
    }

    func testIntroTimingAndOfflineSearch() throws {
        let episode = try movie(["type": "episode", "index": 4, "parentIndex": 2, "grandparentTitle": "Cinema",
                                 "introMarker": ["type": "intro", "startTimeOffset": 3000, "endTimeOffset": 30000]])
        let marker = try XCTUnwrap(episode.introMarker)
        XCTAssertFalse(marker.isVisible(at: 999))
        XCTAssertTrue(marker.isVisible(at: 1000))
        XCTAssertFalse(marker.isVisible(at: 29500))
        XCTAssertEqual(marker.target(duration: 100000), 30200)
        XCTAssertEqual(marker.target(duration: 30000), 29750)
        XCTAssertTrue(episode.matches("cinema"))
        XCTAssertTrue(episode.matches(" s02e04 "))
        XCTAssertFalse(episode.matches("West"))
    }

    func testSubtitlePreferenceOrder() throws {
        let common = [["subtitleUrl": "/a", "srclang": "de"], ["subtitleUrl": "/b", "srclang": "en"]]
        XCTAssertEqual(try movie(["subtitles": common]).defaultTrack?.id, "/b")
        let choices: [[String: Any]] = common + [["subtitleUrl": "/c", "languageCode": "ell"]]
        XCTAssertEqual(try movie(["subtitles": choices]).defaultTrack?.id, "/c")
        let forced = choices + [["subtitleUrl": "/d", "forced": true]]
        XCTAssertEqual(try movie(["subtitles": forced]).defaultTrack?.id, "/d")
        let selected = forced + [["subtitleUrl": "/e", "selected": true]]
        XCTAssertEqual(try movie(["subtitles": selected]).defaultTrack?.id, "/e")
    }

    func testArchiveNeedsEndRecord() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var zip = Data([80,75,3,4]) + Data(repeating: 0, count: 100)
        try zip.write(to: file)
        XCTAssertFalse(try ArchiveCheck.complete(file))
        zip += Data([80,75,5,6]) + Data(repeating: 0, count: 18)
        try zip.write(to: file)
        XCTAssertTrue(try ArchiveCheck.complete(file))
    }

    func testExistingOfflineRecordIsStillDecodable() throws {
        let legacy = #"{"ratingKey":"7","type":"movie","title":"North","subtitles":[{"label":"English","subtitleUrl":"/a"}]}"#
        let media = try JSONDecoder().decode(Media.self, from: Data(legacy.utf8))
        XCTAssertNil(media.introAnalysis)
        XCTAssertEqual(media.tracks.first?.id, "/a")
        XCTAssertEqual(media.id, "7")
    }
}
