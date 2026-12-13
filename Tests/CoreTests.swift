import XCTest
@testable import PlexOpenCore

final class CoreTests: XCTestCase {
    let server = try! Endpoint("media.example.org/")

    func media(_ fields: String = "") throws -> Media {
        let json = "{\"ratingKey\":\"5\",\"title\":\"Story\",\"type\":\"movie\"" + fields + "}"
        return try JSONDecoder().decode(Media.self, from: Data(json.utf8))
    }

    func testAddresses() throws {
        XCTAssertEqual(server.base.absoluteString, "https://media.example.org")
        XCTAssertThrowsError(try Endpoint("https://user:pass@example.org"))
        XCTAssertThrowsError(try Endpoint("http://insecure.example.org"))
        XCTAssertThrowsError(try Endpoint("https://example.org/a?token=abc"))
        XCTAssertThrowsError(try server.url("//other.example.org/video"))
        XCTAssertThrowsError(try server.url("https://media.example.org:8000/video"))
        XCTAssertThrowsError(try server.url("file:///data"))
    }

    func testEncoding() throws {
        let url = try server.url("/api/search", ["query": "C++ & me"])
        XCTAssertTrue(url.absoluteString.contains("C%2B%2B%20%26%20me"))
    }

    func testFilters() {
        var selection = Selection(library: "1", genre: "3", sort: .year)
        XCTAssertFalse(selection.showResume)
        selection.shelf = .queue
        XCTAssertEqual(selection.query()["genre"], "")
        XCTAssertEqual(selection.query()["sort"], "")
        selection.shelf = .all
        XCTAssertEqual(selection.query()["genre"], "3")
        selection.genre = ""
        XCTAssertTrue(selection.showResume)
    }

    func testProgress() throws {
        let item = try media(",\"viewOffset\":120000,\"duration\":600000")
        XCTAssertEqual(item.fraction, 0.2)
        XCTAssertEqual(item.remaining, "8 min left")
        XCTAssertEqual(try media(",\"viewOffset\":571000,\"duration\":600000").resume, 0)
        XCTAssertEqual(try media(",\"viewOffset\":9000").resume, 0)
    }

    func testStreamPriority() throws {
        let item = try media(",\"partKey\":\"/a\",\"streamUrl\":\"/original\",\"media\":{\"container\":\"mp4\"}")
        XCTAssertEqual(try server.stream(for: item, session: "s").path, "/original")
        let hls = try server.stream(for: item, session: "s", forceHLS: true)
        XCTAssertTrue(hls.absoluteString.contains("format=hls"))
        XCTAssertTrue(hls.absoluteString.contains("ratingKey=5"))
        let saved = try media(",\"savedPlayback\":{\"ready\":true,\"streamUrl\":\"/saved\"}")
        XCTAssertEqual(try server.stream(for: saved, session: "s").path, "/saved")
        XCTAssertThrowsError(try server.stream(for: media(), session: "s"))
    }

    func testLibraryAPI() throws {
        let json = """
        {"authenticated":true,"libraries":[{"key":"7","type":"show","title":"Series"}],
         "selectedLibraryKey":"7","browse":{"library":"7","genres":[],
          "page":{"totalSize":1,"items":[{"ratingKey":"44","title":"Pilot","type":"episode",
            "parentIndex":2,"index":4,"introMarker":{"startTimeOffset":1000,"endTimeOffset":5000},
            "subtitles":[{"label":"Greek","selected":true,"subtitleUrl":"/track"},
                         {"subtitleUrl":"/track"},{"supported":false,"subtitleUrl":"/skipped"}]}]}}}
        """
        let boot = try JSONDecoder().decode(Bootstrap.self, from: Data(json.utf8))
        XCTAssertEqual(boot.libraries?.first?.key, boot.selectedLibraryKey)
        let episode = try XCTUnwrap(boot.browse?.page.items.first)
        XCTAssertTrue(episode.playable)
        XCTAssertEqual(episode.code, "S02E04")
        XCTAssertEqual(episode.introMarker?.endTimeOffset, 5000)
        XCTAssertEqual(episode.tracks.count, 1)
        XCTAssertEqual(episode.defaultTrack?.name, "Greek")
        XCTAssertFalse(try JSONDecoder().decode(Bootstrap.self, from: Data(#"{"authenticated":false}"#.utf8)).authenticated)
    }

    func testCaptionsAfterSeeking() {
        let vtt = """
        WEBVTT

        1
        00:01.100 --> 00:08.000 align:center
        <i>One &amp; two</i>

        00:03,000 --> 00:05,000
        Line A
        Line B

        01:02:03.050 --> 01:02:05.000
        Final line

        00:12.000 --> 00:10.000
        Invalid
        """
        let cues = Cue.parse(vtt.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertEqual(cues.count, 3)
        XCTAssertEqual(Cue.at(1, in: cues), "")
        XCTAssertEqual(Cue.at(3, in: cues), "One & two\nLine A\nLine B")
        XCTAssertEqual(Cue.at(3723.1, in: cues), "Final line")
        XCTAssertEqual(Cue.at(5, in: cues), "One & two")
        XCTAssertEqual(Cue.at(8, in: cues), "")
    }
}
