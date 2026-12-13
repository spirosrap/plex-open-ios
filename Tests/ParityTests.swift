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

    func testQueueHonorsAutoplayAndNeverContinuesIntoSeries() throws {
        let first = try movie()
        let series = try movie(["ratingKey": "8", "type": "show"])
        let last = try movie(["ratingKey": "9", "type": "episode"])
        let context = PlaybackContext.start(first, downloads: false, queue: [first, series, last])
        XCTAssertEqual(context.next?.id, last.id)
        XCTAssertNil(context.countdown(next: context.next, autoplay: false))
        XCTAssertEqual(context.countdown(next: context.next, autoplay: true), 5)
        XCTAssertNil(context.advanced.next)
        XCTAssertFalse(context.advanced.lookupNext(for: last))
        XCTAssertFalse(PlaybackContext.start(last, downloads: false, queue: [last]).lookupNext(for: last))
        XCTAssertTrue(PlaybackContext.start(last, downloads: false, queue: nil).lookupNext(for: last))
        let local = PlaybackContext.start(first, downloads: true, queue: [first, last])
        XCTAssertNil(local.next)
        XCTAssertNil(local.countdown(next: last, autoplay: true))
        XCTAssertFalse(local.lookupNext(for: last))
    }

    func testSubtitleSearchUsesActualLanguageAndFlexibleNumbers() throws {
        let result = try decode(SubtitleSearch.Match.self, [
            "fileId": "123", "languageName": "Greek", "language": "el", "rating": "8.5",
            "downloads": "42", "trusted": true, "aiTranslated": true, "hearingImpaired": true
        ])
        XCTAssertEqual(result.fileId, 123)
        XCTAssertEqual(result.downloadLanguage(fallback: "all"), "el")
        for field in ["Greek", "8.5/10", "42 downloads", "Trusted", "SDH", "AI translated"] {
            XCTAssertTrue(result.details.contains(field))
        }
        let other = try decode(SubtitleSearch.Match.self, ["fileId": 10, "downloads": NSNull()])
        XCTAssertEqual(other.downloadLanguage(fallback: "all"), "und")
        XCTAssertEqual(other.downloadLanguage(fallback: "es"), "es")
    }

    func testStoredVideoReceiptSurvivesTruncationAndServerChanges() throws {
        var old = try movie(["savedPlayback": ["ready": true, "bytes": 40]])
        XCTAssertEqual(OfflineCopy.expectedBytes(old, actual: 15), 40)
        old.offlineVideoBytes = 50
        let restored = try JSONDecoder().decode(Media.self, from: JSONEncoder().encode(old))
        let expected = OfflineCopy.expectedBytes(restored, actual: 15)
        XCTAssertEqual(expected, 50)
        XCTAssertFalse(OfflineCopy.complete(expected: expected, actual: 15))
        XCTAssertFalse(OfflineCopy.complete(expected: expected, actual: nil))
        XCTAssertTrue(OfflineCopy.complete(expected: expected, actual: 50))
        XCTAssertFalse(OfflineCopy.complete(expected: nil, actual: nil))
        XCTAssertNil(OfflineCopy.expectedBytes(try movie(), actual: 0))
    }

    func testOfflineSizeIncludesArtworkSubtitlesAndMetadata() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["poster", "one.vtt", "video.mp4", "item.json"] {
            try Data(repeating: 1, count: 15).write(to: folder.appendingPathComponent(name))
        }
        XCTAssertEqual(OfflineCopy.size(in: folder), 60)
    }

    func testNetworkDiagnosticsDoNotClaimVPNAuthentication() {
        XCTAssertTrue(ConnectionStatus.usesTailnet("example.ts.net"))
        XCTAssertTrue(ConnectionStatus.tailnetAddress([100, 64, 0, 1]))
        XCTAssertFalse(ConnectionStatus.tailnetAddress([100, 128, 0, 1]))
        var path = ConnectionStatus(available: false)
        XCTAssertTrue(path.message(tailnet: true, failure: nil).contains("No network"))
        path.available = true
        XCTAssertTrue(path.message(tailnet: true, failure: nil).contains("Tailscale"))
        XCTAssertTrue(path.message(tailnet: true, failure: ServerError.reply("Busy")).contains("Busy"))
        path.privateRoute = true
        XCTAssertTrue(path.message(tailnet: true, failure: URLError(.timedOut)).contains("did not respond"))
        XCTAssertTrue(path.message(tailnet: true, failure: nil).contains("Reconnect"))
    }

    func testResumeTimeAndPercent() throws {
        let media = try movie(["viewOffset": 3_661_000, "duration": 7_322_000])
        XCTAssertEqual(media.playLabel, "Resume 1:01:01")
        XCTAssertEqual(media.watchedLabel, "50% watched")
        XCTAssertEqual(try movie(["viewOffset": 62_000]).playLabel, "Resume 1:02")
        XCTAssertNil(try movie().watchedLabel)
    }

    func testConcurrentTapSharesBatchButFreshReadsBypassIt() async throws {
        let flights = MetadataFlights()
        let first = try movie()
        let other = try movie(["ratingKey": "8"])
        let signal = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let batch = Task {
            try await flights.fetch(["7", "8", "7"], batch: true) { keys in
                XCTAssertEqual(keys, ["7", "8"])
                signal.continuation.yield()
                for await _ in release.stream { break }
                return [other, first]
            }
        }
        for await _ in signal.stream { break }
        let refreshed = try await flights.fetch(["8"], refresh: true) { _ in [other] }
        XCTAssertEqual(refreshed, [other])
        let joined = try await flights.fetch(["7", "9"]) { keys in
            XCTAssertEqual(keys, ["9"])
            release.continuation.yield()
            return []
        }
        XCTAssertEqual(joined, [first])
        let results = try await batch.value
        XCTAssertEqual(results, [first, other])
        let retried = try await flights.fetch(["7"]) { _ in [] }
        XCTAssertTrue(retried.isEmpty)
    }
}
