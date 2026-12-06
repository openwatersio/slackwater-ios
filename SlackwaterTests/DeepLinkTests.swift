// Slackwater — GPL v3. The widget deep link, round-tripped through the exact
// pair the app uses — `deepLink(forStationID:)` out, `stationID(from:)` back —
// for one id of each shape the bundled catalogs actually ship, since only the
// "/"-bearing ones exposed the `.urlPathAllowed` bug DeepLink.swift's charset
// fixes (task-9-report.md). The receiving end this pairs with is
// DeepLinkUITests, which opens the URL for real.
import XCTest
@testable import Slackwater

final class DeepLinkTests: XCTestCase {
    private func assertRoundTrips(_ id: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let url = try XCTUnwrap(deepLink(forStationID: id), file: file, line: line)
        let decoded = stationID(from: url)
        XCTAssertEqual(decoded, StationSuccessors.resolve(id), file: file, line: line)
        XCTAssertNotNil(StationItem.byId[decoded], "no bundled station for \(id)", file: file, line: line)
    }

    func testNoaaTideID() throws {
        try assertRoundTrips("noaa/9454616")
    }

    func testNoaaCurrentIDWithSlash() throws {
        try assertRoundTrips("current:noaa/CHB9904")
    }

    func testChsID() throws {
        try assertRoundTrips("chs-abbotts-harbour")
        try assertRoundTrips(StationSuccessors.resolve("chs-abbotts-harbour"))
    }

    func testTiconID() throws {
        try assertRoundTrips("ticon/aberdeen-abe-gbr-bodc")
    }

    /// The escape does not always survive the trip to `.onOpenURL`: an id whose
    /// "/" arrives resolved has to read back the same, or the lookup misses
    /// (#167).
    func testIDReadsBackWhenTheEscapeArrivesResolved() throws {
        let url = try XCTUnwrap(URL(string: "slackwater://station/noaa/9449880"))
        XCTAssertEqual(stationID(from: url), "noaa/9449880")
        XCTAssertNotNil(StationItem.byId[stationID(from: url)])
    }

    /// M2: no resolvable station never mints a dead `slackwater://station`
    /// with nothing after it. Where it falls back to instead is what
    /// PREMIUM_ENABLED decides, so this asserts against the build it runs in;
    /// the other branch is covered by the Release compile.
    func testNoStationIDMintsNoStationLink() {
        #if PREMIUM_ENABLED
        XCTAssertEqual(deepLink(forStationID: nil), URL(string: "slackwater://premium"))
        #else
        XCTAssertNil(deepLink(forStationID: nil))
        #endif
    }

    func testConfiguredWidgetEntryDeepLinksToItsStation() {
        let entry = SlackwaterEntry(date: .distantPast, snapshot: nil, card: nil,
                                    premium: false, stationID: "current:noaa/CHB9904")
        XCTAssertEqual(deepLink(entry),
                       URL(string: "slackwater://station/current%3Anoaa%2FCHB9904"))
    }

    /// #213: an unlocked lock-screen widget opens its station; a locked one
    /// opens the Widgets page even though its entry still names a station.
    func testAccessoryWidgetLinksToStationOnlyWhenUnlocked() {
        func entry(premium: Bool) -> SlackwaterEntry {
            SlackwaterEntry(date: .distantPast, snapshot: nil, card: nil,
                            premium: premium, stationID: "noaa/9454616")
        }
        XCTAssertEqual(accessoryDeepLink(entry(premium: true)),
                       URL(string: "slackwater://station/noaa%2F9454616"))
        XCTAssertEqual(accessoryDeepLink(entry(premium: false)), URL(string: "slackwater://premium"))
    }

    func testLoadingAccessoryDoesNotOpenPremiumForASubscriber() {
        let entry = SlackwaterEntry(date: .distantPast, snapshot: nil, card: nil,
                                    premium: true, stationID: nil, isPlaceholder: true)
        XCTAssertNil(accessoryDeepLink(entry))
    }
}
