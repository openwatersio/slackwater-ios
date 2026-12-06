// Slackwater — GPL v3. The shared station link — `https://slackwater.xyz/<kind>/
// <slug>[/<instant>]` — parsed by `stationLink(from:)`. Mostly a test of what it
// *refuses*: this runs on every URL the app is handed, and anything it accepts
// it also claims, so a link it half-understands swallows a URL the browser
// should have shown.
import XCTest
@testable import Slackwater

@MainActor final class StationLinkTests: XCTestCase {
    private func link(_ string: String) -> StationLink? {
        guard let url = URL(string: string) else { return nil }
        return stationLink(from: url)
    }

    // MARK: - Accepts

    func testTideStation() {
        XCTAssertEqual(link("https://slackwater.xyz/tides/friday-harbor"),
                       StationLink(kind: .tides, slug: "friday-harbor", instant: nil))
    }

    func testCurrentStation() {
        XCTAssertEqual(link("https://slackwater.xyz/currents/dodd-narrows"),
                       StationLink(kind: .currents, slug: "dodd-narrows", instant: nil))
    }

    /// A share sheet or link preview routinely appends one.
    func testTrailingSlash() {
        XCTAssertEqual(link("https://slackwater.xyz/currents/dodd-narrows/"),
                       StationLink(kind: .currents, slug: "dodd-narrows", instant: nil))
    }

    /// The kind is not decoration: a tide and a current station may hold the
    /// same slug, and only the path tells them apart.
    func testSameSlugInBothKindsIsTwoDifferentLinks() {
        XCTAssertEqual(link("https://slackwater.xyz/tides/dodd-narrows")?.kind, .tides)
        XCTAssertEqual(link("https://slackwater.xyz/currents/dodd-narrows")?.kind, .currents)
    }

    // MARK: - The instant

    /// Written in the station's own offset, so it survives the receiver being
    /// somewhere else. 14:30-07:00 is 21:30 UTC wherever it is read.
    func testInstantIsAnAbsoluteMoment() {
        let parsed = link("https://slackwater.xyz/currents/dodd-narrows/2026-08-30T14:30-07:00")
        XCTAssertEqual(parsed?.slug, "dodd-narrows")
        XCTAssertEqual(parsed?.instant, Date(timeIntervalSince1970: 1_788_125_400))
    }

    /// The web writes minute precision; accept seconds rather than guess which
    /// a future writer uses.
    func testInstantWithSeconds() {
        let parsed = link("https://slackwater.xyz/tides/everett/2026-08-30T14:30:00-07:00")
        XCTAssertEqual(parsed?.instant, Date(timeIntervalSince1970: 1_788_125_400))
    }

    /// A bare station link means "now", which is what sharing an unscrubbed
    /// view means.
    func testNoInstantMeansNow() {
        XCTAssertNil(link("https://slackwater.xyz/tides/everett")?.instant)
    }

    /// Refused, not silently treated as "now". Landing someone on a different
    /// moment without saying so is the failure this format exists to prevent.
    func testUnparseableInstantIsRefused() {
        XCTAssertNil(link("https://slackwater.xyz/tides/everett/tuesday-afternoon"))
        XCTAssertNil(link("https://slackwater.xyz/tides/everett/2026-08-30"))
    }

    // MARK: - Refuses

    func testOtherHostsAreNotOurs() {
        XCTAssertNil(link("https://example.com/tides/everett"))
        XCTAssertNil(link("https://slackwater.xyz.example.com/tides/everett"))
    }

    /// The entitlement claims the apex only, so anything else must not be
    /// treated as a station link by the parser either.
    func testSubdomainsAreNotClaimed() {
        XCTAssertNil(link("https://www.slackwater.xyz/tides/everett"))
    }

    func testHttpIsNotAUniversalLink() {
        XCTAssertNil(link("http://slackwater.xyz/tides/everett"))
    }

    /// The pages that must keep opening in a browser. Claiming these would take
    /// the landing page away from the one reader most likely to share it on.
    func testSitePagesAreNotStationLinks() {
        XCTAssertNil(link("https://slackwater.xyz/"))
        XCTAssertNil(link("https://slackwater.xyz/privacy"))
        XCTAssertNil(link("https://slackwater.xyz/support"))
    }

    func testUnknownKind() {
        XCTAssertNil(link("https://slackwater.xyz/stations/everett"))
    }

    func testKindWithNoSlug() {
        XCTAssertNil(link("https://slackwater.xyz/tides"))
        XCTAssertNil(link("https://slackwater.xyz/tides/"))
    }

    func testTooManyPathComponents() {
        XCTAssertNil(link("https://slackwater.xyz/tides/everett/2026-08-30T14:30-07:00/extra"))
    }

    /// The widget's own scheme must keep going down its own path, not be
    /// mistaken for a shared link.
    func testWidgetSchemeIsNotAStationLink() {
        XCTAssertNil(link("slackwater://station/noaa%2F9449880"))
    }

    // MARK: - Resolving a link to a bundled station (Resources/slugs.json)

    private func item(_ string: String) -> StationItem? {
        link(string).flatMap(stationItem(for:))
    }

    func testTideSlugResolvesToItsStation() {
        XCTAssertEqual(item("https://slackwater.xyz/tides/friday-harbor")?.id, "noaa/9449880")
    }

    /// The table keys a NOAA current by its catalog id; the list keys it with
    /// the app's own `current:` prefix. The resolver bridges the two.
    func testNoaaCurrentSlugResolvesToThePrefixedListID() {
        XCTAssertEqual(item("https://slackwater.xyz/currents/0-15-nm-wsw-of-pier-no-2")?.id,
                       "current:noaa/CHB9904")
    }

    /// CHS current gates and derived gates key the list bare, and both are
    /// currents on the web.
    func testChsGateSlugsResolveBare() {
        XCTAssertEqual(item("https://slackwater.xyz/currents/dodd-narrows")?.id, StationSuccessors.resolve("chs-dodd-narrows"))
        XCTAssertEqual(item("https://slackwater.xyz/currents/malibu-rapids")?.id, StationSuccessors.resolve("chs-malibu-rapids"))
    }

    /// Alcatraz Island is a tide station and a current station with one
    /// slug between them; the kind in the path is what picks.
    func testSameSlugResolvesToADifferentStationPerKind() {
        XCTAssertEqual(item("https://slackwater.xyz/tides/alcatraz-island")?.id, "noaa/9414792")
        XCTAssertEqual(item("https://slackwater.xyz/currents/alcatraz-island")?.id, "current:noaa/SFB1204")
    }

    /// A slug this build doesn't know — a newer build's, a tombstoned station,
    /// a typo — opens nothing. It must never open something else.
    func testUnknownSlugResolvesToNothing() {
        XCTAssertNil(item("https://slackwater.xyz/tides/atlantis"))
        XCTAssertNil(item("https://slackwater.xyz/currents/friday-harbor"))
    }

    /// A slug an older build minted keeps opening the water it did then. The
    /// database renamed Sawyer Key's two stations for the channel side each
    /// sits on; a message from before that still carries `sawyer-key`, and
    /// `former` in the table is what turns it into the same station.
    func testFormerSlugResolvesToTheSameStation() {
        XCTAssertEqual(item("https://slackwater.xyz/tides/sawyer-key")?.id, "noaa/8724369")
        XCTAssertEqual(item("https://slackwater.xyz/tides/sawyer-key-inside-cudjoe-channel")?.id, "noaa/8724369")
        XCTAssertEqual(item("https://slackwater.xyz/currents/agate-passage")?.id, "current:noaa/PUG1501")
    }

    func testJapaneseFormerSlugsResolveToTheirCurrentGauges() {
        for (former, current) in [("ogasawara", "chichijima"),
                                  ("miyakeshima", "miyakejima-tsubota")] {
            for instant in ["", "/2026-11-03T09:00+09:00"] {
                let live = item("https://slackwater.xyz/tides/\(current)\(instant)")
                XCTAssertNotNil(live)
                XCTAssertEqual(item("https://slackwater.xyz/tides/\(former)\(instant)")?.id, live?.id)
            }
        }
    }

    // MARK: - Minting the link (the share button's half, UI pending #187)

    private let vancouver = TimeZone(identifier: "America/Vancouver")!

    /// One id of every shape the list holds, out through `shareURL` and back
    /// through the parser and resolver to the same station.
    func testShareURLRoundTripsEveryIDShape() throws {
        for id in ["noaa/9454616", "current:noaa/CHB9904", "chs-abbotts-harbour",
                   "chs-dodd-narrows", "chs-malibu-rapids", "ticon/aberdeen-abe-gbr-bodc"] {
            let url = try XCTUnwrap(shareURL(forStationID: id, at: nil, tz: vancouver), id)
            let parsed = try XCTUnwrap(stationLink(from: url), id)
            XCTAssertNil(parsed.instant, id)
            XCTAssertEqual(stationItem(for: parsed)?.id, StationSuccessors.resolve(id))
        }
    }

    /// The instant rides in the station's own offset and reads back as the
    /// same absolute moment.
    func testShareURLWritesTheInstantInTheStationsOffset() throws {
        let moment = Date(timeIntervalSince1970: 1_788_125_400)
        let url = try XCTUnwrap(shareURL(forStationID: "chs-dodd-narrows", at: moment, tz: vancouver))
        XCTAssertEqual(url.absoluteString, "https://slackwater.xyz/currents/dodd-narrows/2026-08-30T14:30-07:00")
        XCTAssertEqual(stationLink(from: url)?.instant, moment)
    }

    func testShareURLForAnUnknownStationIsNil() {
        XCTAssertNil(shareURL(forStationID: "noaa/0000000", at: nil, tz: vancouver))
    }

    // MARK: - What the share button offers

    /// Sharing an unscrubbed view means "now", and the bare link already says
    /// that — so the moment rides along only once the strip is parked somewhere
    /// else. The threshold is the Now pill's, not a second one.
    func testTheInstantRidesAlongOnlyWhenScrubbedAway() {
        let now = Date(timeIntervalSince1970: 1_788_125_400)
        let nudged = now.addingTimeInterval(Timeline.scrubbedSeconds)
        let scrubbed = now.addingTimeInterval(3 * 3600)

        XCTAssertEqual(detailShareURL(stationID: "chs-dodd-narrows", scrubTime: nudged,
                                      now: now, tz: vancouver)?.absoluteString,
                       "https://slackwater.xyz/currents/dodd-narrows")
        XCTAssertEqual(detailShareURL(stationID: "chs-dodd-narrows", scrubTime: scrubbed,
                                      now: now, tz: vancouver)?.absoluteString,
                       "https://slackwater.xyz/currents/dodd-narrows/2026-08-30T17:30-07:00")
    }

    /// The download screen wears the same header and has no strip to read a
    /// moment off. It still shares the station.
    func testNoScrubTimeSharesTheBareStation() {
        XCTAssertEqual(detailShareURL(stationID: "chs-dodd-narrows", scrubTime: nil,
                                      tz: vancouver)?.absoluteString,
                       "https://slackwater.xyz/currents/dodd-narrows")
    }

    /// No published slug, no button — `nil` is what the header hides on.
    func testUnknownStationOffersNothing() {
        XCTAssertNil(detailShareURL(stationID: "noaa/0000000", scrubTime: nil, tz: vancouver))
    }

    // MARK: - Handing the instant to the detail

    /// The nearby list, the same-name chooser and the tide-at-port link all
    /// push by appending to the path, so nothing resets the waiting instant
    /// between stations: only the station the link named may take it, and
    /// taking it spends it.
    func testLinkedInstantIsOnlyTakenByItsStation() {
        let moment = Date(timeIntervalSince1970: 1_788_125_400)
        LinkedInstant.shared.pending = .init(station: "chs-dodd-narrows", at: moment)
        defer { LinkedInstant.shared.pending = nil }
        XCTAssertNil(LinkedInstant.shared.take(for: "noaa/9449880"))
        XCTAssertNotNil(LinkedInstant.shared.pending, "a miss must leave the instant waiting for its station")
        XCTAssertEqual(LinkedInstant.shared.take(for: "chs-dodd-narrows"), moment)
        XCTAssertNil(LinkedInstant.shared.take(for: "chs-dodd-narrows"), "taken once")
    }

    /// A link to later today stays on the strip the detail opens with; a
    /// link into another week moves the window to that day's local midnight.
    func testLinkedAnchorMovesTheWindowOnlyOffTheStrip() {
        let today = todayLocal(vancouver)
        XCTAssertNil(linkedAnchor(for: today.addingTimeInterval(2 * 3600), anchor: .distantPast, tz: vancouver),
                     "later today is on the strip already")
        let farAhead = today.addingTimeInterval(20 * 86_400 + 5 * 3600)
        XCTAssertEqual(linkedAnchor(for: farAhead, anchor: .distantPast, tz: vancouver), dayLocal(farAhead, vancouver))
        let farBack = today.addingTimeInterval(-20 * 86_400 + 5 * 3600)
        XCTAssertEqual(linkedAnchor(for: farBack, anchor: .distantPast, tz: vancouver), dayLocal(farBack, vancouver))
        // An anchor already parked on that week keeps it.
        XCTAssertNil(linkedAnchor(for: farAhead, anchor: dayLocal(farAhead, vancouver), tz: vancouver))
    }
}
