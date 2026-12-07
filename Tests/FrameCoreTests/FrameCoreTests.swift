import XCTest
@testable import FrameCore

final class FrameCoreTests: XCTestCase {
    #if canImport(CommonCrypto)
    func testProfilePINMatchesFrameWebProtocol() throws {
        XCTAssertEqual(try Credential.derivePIN("1234",salt:"00112233445566778899aabbccddeeff"),"d7eb973c765dbd5bc56c68688684a18d9d1dfb52c4fbb44d128851477cf7246b")
    }
    func testCredentialMatchesFramesBrowserProtocol() throws {
        // Independent Node.js pbkdf2Sync reference, with a Unicode UTF-8 password.
        XCTAssertEqual(try Credential.derive(password: "Frame test password 🌙", salt: "00112233445566778899aabbccddeeff"),
                       "c883c067f6688807af61d72958b66f7468871c1bd257d0eb6833842e9e2fdd51")
        XCTAssertThrowsError(try Credential.derive(password: "x", salt: "bad"))
        XCTAssertThrowsError(try Credential.derive(password: "x", salt: "00112233445566778899aabbccddeeff", iterations: 1))
    }
    #endif
    let relay = URL(string: "https://relay.frame.jordanlindsay.com.au")!
    func ticket(_ changes: [String: Any] = [:]) throws -> PlaybackTicket {
        var value: [String: Any] = [
            "source": "movie:42", "format": "hls", "expiresAt": 2_000_000_000,
            "proxyUrl": "https://relay.frame.jordanlindsay.com.au/v1/stream?ticket=signed",
            "variants": [], "subtitles": []
        ]
        value.merge(changes) { _, new in new }
        return try JSONDecoder().decode(PlaybackTicket.self, from: JSONSerialization.data(withJSONObject: value))
    }
    func testAcceptsTitleScopedRelayTicket() throws {
        try ticket().validate(relay: relay, movieID: 42, now: Date(timeIntervalSince1970: 1_900_000_000))
    }
    func testRejectsDirectCDNInsteadOfRelay() throws {
        let t = try ticket(["proxyUrl": "https://cdn.example.org/v1/stream?ticket=signed"])
        XCTAssertThrowsError(try t.validate(relay: relay, movieID: 42))
    }
    func testRejectsHostSuffixTrick() throws {
        let t = try ticket(["proxyUrl": "https://relay.frame.jordanlindsay.com.au.evil.example/v1/stream?ticket=signed"])
        XCTAssertThrowsError(try t.validate(relay: relay, movieID: 42))
    }
    func testRejectsExpiredAndWrongTitleTickets() throws {
        XCTAssertThrowsError(try ticket(["expiresAt": 100]).validate(relay: relay, movieID: 42))
        XCTAssertThrowsError(try ticket().validate(relay: relay, movieID: 43))
    }
    func testRejectsMismatchedVariantTicket() throws {
        let t = try ticket(["variants": [["id": "1080", "label": "1080p", "proxyUrl": relay.absoluteString + "/v1/stream?ticket=other"]]])
        XCTAssertThrowsError(try t.validate(relay: relay, movieID: 42))
    }
    func testRejectsSubtitleAsVideoVariant() throws {
        let t = try ticket(["variants": [["id": "1080", "label": "1080p", "proxyUrl": relay.absoluteString + "/v1/subtitle?ticket=signed"]]])
        XCTAssertThrowsError(try t.validate(relay: relay, movieID: 42))
    }
    func testRejectsHTTPAndUserInfo() {
        XCTAssertFalse(PlaybackTicket.isRelayURL(URL(string: "http://relay.frame.jordanlindsay.com.au/v1/stream")!, relay: relay, path: "/v1/stream"))
        XCTAssertFalse(PlaybackTicket.isRelayURL(URL(string: "https://secret@relay.frame.jordanlindsay.com.au/v1/stream")!, relay: relay, path: "/v1/stream"))
    }
    func testSortsHighestQualityFirst() throws {
        let variants = ["480p", "2160p", "1080p", "720p"].map { ["id": $0, "label": $0, "proxyUrl": relay.absoluteString + "/v1/stream?ticket=signed"] }
        XCTAssertEqual(try ticket(["variants": variants]).sortedVariants.map(\.label), ["2160p", "1080p", "720p", "480p"])
    }
    func testParsesWebVTTCueSettingsAndIdentifiers() {
        let source = "WEBVTT\r\n\r\nfirst\r\n00:01.250 --> 00:03.500 align:center\r\n<i>Hello &amp; goodbye</i>\r\n\r\n2\r\n01:00:00.000 --> 01:00:01.000\r\nLater\r\n"
        let result = WebVTT.parse(source)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.first?.start, 1.25)
        XCTAssertEqual(result.first?.end, 3.5)
        XCTAssertEqual(result.first?.text, "Hello & goodbye")
        XCTAssertEqual(result.last?.start, 3600)
    }
    func testRejectsMalformedCaptionTimes() {
        XCTAssertTrue(WebVTT.parse("WEBVTT\n\n00:bad:01 --> 00:02.000\nBad").isEmpty)
        XCTAssertTrue(WebVTT.parse("WEBVTT\n\n00:59.000 --> 00:02.000\nBackwards").isEmpty)
        XCTAssertTrue(WebVTT.parse("WEBVTT\n\n00:61.000 --> 01:02.000\nOverflow").isEmpty)
    }
    func testOfflinePermissionIsIndependentOfTheStreamTicket() throws {
        XCTAssertNil(try ticket().download)
        XCTAssertEqual(try ticket(["download": ["allowed": false]]).download?.permitsClearOffline, false)
        XCTAssertEqual(try ticket(["download": ["allowed": true, "expiresAt": 1]]).download?.permitsClearOffline, false)
        XCTAssertEqual(try ticket(["download": ["allowed": true, "requiresPersistentKey": true]]).download?.permitsClearOffline, false)
        XCTAssertEqual(try ticket(["download": ["allowed": true]]).download?.permitsClearOffline, true)
    }
    func testDecodesRealCatalogueShape() throws {
        let source = #"{"results":[{"id":42,"title":"Test Movie","overview":"Synopsis","poster_path":"/test.jpg","release_date":"2026-11-27","vote_average":7.2}],"total_pages":4}"#
        let page = try JSONDecoder().decode(MoviePage.self, from: Data(source.utf8))
        XCTAssertEqual(page.results.first?.year, "2026")
        XCTAssertEqual(page.total_pages, 4)
    }
    func testSeriesAndAnimeUseTitleScopedEpisodeSources() throws {
        let data=Data(#"{"id":42,"name":"A Series","first_air_date":"2026-01-01","media_type":"tv"}"#.utf8)
        var title=try JSONDecoder().decode(Movie.self,from:data)
        title.season=2;title.episode=3
        XCTAssertEqual(title.source,"tv:42:2:3")
        title.mediaType="anime"
        XCTAssertEqual(title.source,"anime:42:3")
        let copy=try JSONDecoder().decode(Movie.self,from:JSONEncoder().encode(title))
        XCTAssertEqual(copy.source,title.source)
    }
    func testCloudItemPreservesContentTypeAndCertification() throws {
        var title=Movie(id:42,title:"Family Series",type:"tv")
        title.certification="TV-PG"
        let restored=Movie.cloud(title.cloudItem)
        XCTAssertEqual(restored?.mediaType,"tv")
        XCTAssertEqual(restored?.certification,"TV-PG")
    }
    func testDynamicStateRoundTripPreservesUnknownFields() throws {
        let raw=Data(#"{"profiles":[{"id":"p1","name":"Jordan","list":[],"history":[],"custom":{"enabled":true,"amount":2,"empty":null}}]}"#.utf8)
        let value=try JSONDecoder().decode(JSONValue.self,from:raw)
        let copy=try JSONDecoder().decode(JSONValue.self,from:JSONEncoder().encode(value))
        XCTAssertEqual(value,copy)
        XCTAssertEqual(copy.object?["profiles"]?.array?.first?.object?["custom"]?.object?["enabled"]?.bool,true)
    }
}
