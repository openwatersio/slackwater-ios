// Slackwater — GPL v3.
// World coverage: the app must not assume the user is in the Salish Sea.
// Bryan opened it in the Solent and got a Vancouver Island camera and a Near
// Me list ranked far from their actual location.

import CoreLocation
import XCTest
@testable import Slackwater

final class WorldDefaultsTests: XCTestCase {
    @MainActor
    func testFirstRunAreaHasBundledTidesAndCurrentsWithoutDownloads() {
        let (ranked, _) = RankedStations.near(lat: firstRunFix.lat, lon: firstRunFix.lon)
        let firstScreen = Array(ranked.prefix(5))
        XCTAssertEqual(firstScreen.count, 5)
        XCTAssertTrue(firstScreen.allSatisfy {
            if case .tide = $0 { return true }
            if case .current = $0 { return true }
            return false
        }, "first-run stations must ship ready to use")
        XCTAssertTrue(firstScreen.contains { $0.series == .tide })
        XCTAssertTrue(firstScreen.contains { $0.series == .current })
        XCTAssertTrue(ChsFitService.autoFitSet(lat: firstRunFix.lat, lon: firstRunFix.lon).isEmpty)
        XCTAssertTrue(ChsFitService.autoPrefetchGates(lat: firstRunFix.lat, lon: firstRunFix.lon).isEmpty)
    }

    func testCachedLocationMustBeRecentAndValid() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let recent = CLLocation(coordinate: .init(latitude: 48.42, longitude: -123.37),
                                altitude: 0, horizontalAccuracy: 100, verticalAccuracy: 100,
                                timestamp: now.addingTimeInterval(-599))
        let stale = CLLocation(coordinate: recent.coordinate,
                               altitude: 0, horizontalAccuracy: 100, verticalAccuracy: 100,
                               timestamp: now.addingTimeInterval(-601))
        let invalid = CLLocation(coordinate: recent.coordinate,
                                 altitude: 0, horizontalAccuracy: -1, verticalAccuracy: 100,
                                 timestamp: now)

        XCTAssertEqual(LocationService.recentLocation(recent, now: now), recent)
        XCTAssertNil(LocationService.recentLocation(stale, now: now))
        XCTAssertNil(LocationService.recentLocation(invalid, now: now))
        // The widget's copy of the rule is the same function.
        XCTAssertEqual(recentFix(recent, now: now), recent)
        XCTAssertNil(recentFix(stale, now: now))
    }

    func testNearestWidgetStationCacheChangesOnlyWhenStationChanges() throws {
        let d = UserDefaults(suiteName: #function)!
        defer { d.removePersistentDomain(forName: #function) }
        let portsmouth = try XCTUnwrap(TideStationRecord.all.first {
            $0.name == "Portsmouth" && $0.latitude > 50 && $0.longitude < 0
        })

        XCTAssertTrue(cacheNearestWidgetStations(
            lat: portsmouth.latitude, lon: portsmouth.longitude, defaults: d))
        XCTAssertEqual(d.string(forKey: AppGroup.currentLocationStationKey),
                       portsmouth.id)
        XCTAssertFalse(cacheNearestWidgetStations(
            lat: portsmouth.latitude, lon: portsmouth.longitude, defaults: d))

        // The same fix caches the series-narrowed siblings, each of its own
        // series — the nearest tide station here IS the any-series answer.
        XCTAssertEqual(d.string(forKey: AppGroup.nearestTideStationKey), portsmouth.id)
        let nearestCurrent = try XCTUnwrap(d.string(forKey: AppGroup.nearestCurrentStationKey))
        XCTAssertEqual(StationItem.byId[nearestCurrent]?.series, .current)
    }

    /// The app and the phone widget both rank fixes; whichever finishes last
    /// must not put back the harbour an older fix was taken at.
    func testAnOlderFixLeavesANewerRankingStanding() throws {
        let d = UserDefaults(suiteName: #function)!
        defer { d.removePersistentDomain(forName: #function) }
        let portsmouth = try XCTUnwrap(TideStationRecord.all.first {
            $0.name == "Portsmouth" && $0.latitude > 50 && $0.longitude < 0
        })
        let friday = try XCTUnwrap(StationItem.byId[TideStationRecord.fridayHarborID])
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        XCTAssertTrue(cacheNearestWidgetStations(
            lat: portsmouth.latitude, lon: portsmouth.longitude, fixedAt: now, now: now, defaults: d))
        XCTAssertFalse(cacheNearestWidgetStations(
            lat: friday.latitude, lon: friday.longitude, fixedAt: now.addingTimeInterval(-60), now: now,
            defaults: d))
        XCTAssertEqual(d.string(forKey: AppGroup.nearestTideStationKey), portsmouth.id)

        XCTAssertTrue(cacheNearestWidgetStations(
            lat: friday.latitude, lon: friday.longitude, fixedAt: now.addingTimeInterval(60), now: now,
            defaults: d))
        XCTAssertEqual(d.string(forKey: AppGroup.nearestTideStationKey), friday.id)
    }

    /// A pick made in the app while it holds an older fix than a widget's
    /// still replaces its place's station.
    func testAPickAppliesFromAnOlderFix() throws {
        let d = UserDefaults(suiteName: #function)!
        defer { d.removePersistentDomain(forName: #function) }
        let here = try XCTUnwrap(StationItem.byId["current:noaa/PCT3921"])
        let far = try XCTUnwrap(StationItem.byId["current:noaa/SEA0803"])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(cacheNearestWidgetStations(
            lat: here.latitude, lon: here.longitude, fixedAt: now, now: now, defaults: d))
        XCTAssertEqual(d.string(forKey: AppGroup.nearestCurrentStationKey), here.id)

        d.set([far.id], forKey: AppGroup.chosenStationsKey)
        XCTAssertTrue(cacheNearestWidgetStations(
            lat: 0, lon: 0, fixedAt: now.addingTimeInterval(-600), now: now, defaults: d))
        XCTAssertEqual(d.string(forKey: AppGroup.nearestCurrentStationKey), far.id)
        XCTAssertEqual(d.object(forKey: AppGroup.nearestStationsFixTimeKey) as? Date, now)
    }

    /// A fix time stored under a clock since set back must not hold the cache.
    func testAFixTimeFromAFastClockIsIgnored() throws {
        let d = UserDefaults(suiteName: #function)!
        defer { d.removePersistentDomain(forName: #function) }
        let friday = try XCTUnwrap(StationItem.byId[TideStationRecord.fridayHarborID])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        d.set(now.addingTimeInterval(86_400), forKey: AppGroup.nearestStationsFixTimeKey)

        XCTAssertTrue(cacheNearestWidgetStations(
            lat: friday.latitude, lon: friday.longitude, fixedAt: now, now: now, defaults: d))
        XCTAssertEqual(d.string(forKey: AppGroup.nearestTideStationKey), friday.id)
    }

    /// The widget keeps a station it can draw over a nearer one it cannot.
    func testARefusedNearestStationKeepsItsKey() throws {
        let d = UserDefaults(suiteName: #function)!
        defer { d.removePersistentDomain(forName: #function) }
        let friday = try XCTUnwrap(StationItem.byId[TideStationRecord.fridayHarborID])
        d.set("kept", forKey: AppGroup.nearestTideStationKey)

        XCTAssertTrue(cacheNearestWidgetStations(
            lat: friday.latitude, lon: friday.longitude,
            accepts: { $0 != friday.id }, defaults: d))
        XCTAssertEqual(d.string(forKey: AppGroup.nearestTideStationKey), "kept")
        XCTAssertNotNil(d.string(forKey: AppGroup.nearestCurrentStationKey))
    }

    /// A fix whose stations were all turned down ranked nothing, so it must
    /// not hold back an older fix the app is still waiting on.
    func testAFixWithNothingTakenLeavesTheFixTime() throws {
        let d = UserDefaults(suiteName: #function)!
        defer { d.removePersistentDomain(forName: #function) }
        let friday = try XCTUnwrap(StationItem.byId[TideStationRecord.fridayHarborID])
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        XCTAssertFalse(cacheNearestWidgetStations(
            lat: friday.latitude, lon: friday.longitude, fixedAt: now, now: now,
            accepts: { _ in false }, defaults: d))
        XCTAssertNil(d.object(forKey: AppGroup.nearestStationsFixTimeKey))
    }

    /// A newer fix stored by the other process while this call settled its
    /// stations wins: this call's older ranking is not written.
    func testANewerFixStoredMidCallWins() throws {
        let d = UserDefaults(suiteName: #function)!
        defer { d.removePersistentDomain(forName: #function) }
        let friday = try XCTUnwrap(StationItem.byId[TideStationRecord.fridayHarborID])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        d.set("theirs", forKey: AppGroup.nearestTideStationKey)

        XCTAssertFalse(cacheNearestWidgetStations(
            lat: friday.latitude, lon: friday.longitude, fixedAt: now.addingTimeInterval(-60), now: now,
            accepts: { _ in
                d.set(now, forKey: AppGroup.nearestStationsFixTimeKey)
                return true
            }, defaults: d))
        XCTAssertEqual(d.string(forKey: AppGroup.nearestTideStationKey), "theirs")
        XCTAssertEqual(d.object(forKey: AppGroup.nearestStationsFixTimeKey) as? Date, now)
    }

    /// The widget ranks a catalog it decodes and drops; it must be `all`, in
    /// `all`'s order, which ranking ties break on.
    func testTheWidgetsTransientCatalogIsAll() throws {
        let items = try XCTUnwrap(StationItem.transientCatalog())
        XCTAssertEqual(items.map(\.id), StationItem.all.map(\.id))
    }

    /// A namesake chosen in the app is what the nearest-station widgets show.
    func testNearestWidgetStationHonoursAChosenNamesake() throws {
        let d = UserDefaults(suiteName: #function)!
        defer { d.removePersistentDomain(forName: #function) }
        let here = try XCTUnwrap(StationItem.byId["current:noaa/PCT3921"])
        let far = try XCTUnwrap(StationItem.byId["current:noaa/SEA0803"])
        XCTAssertEqual(here.name, far.name, "Juneau Harbor, S of: two current stations by one name")
        d.set([far.id], forKey: AppGroup.chosenStationsKey)

        XCTAssertTrue(cacheNearestWidgetStations(
            lat: here.latitude, lon: here.longitude, defaults: d))
        XCTAssertEqual(d.string(forKey: AppGroup.nearestCurrentStationKey), far.id)
        XCTAssertEqual(d.string(forKey: AppGroup.currentLocationStationKey), far.id)
    }

    /// Friday Harbor was pinned to the head of the station list. That is a
    /// home-water courtesy that reads as a bug from anywhere else.
    func testStationListIsNotPinnedToOneStation() throws {
        let all = TideStationRecord.all
        // 2,500 is `gen-tides.mjs`'s own floor on `stations.json` — a sanity
        // check against a broken filter, not a tautology of today's exact
        // count (its comment: "keeps the floor a sanity check ... not a
        // tautology of today's exact count"). Reusing it here means this test
        // moves with the generator's own contract instead of hard-coding a
        // snapshot of the current bundle size, which would just re-fail the
        // next time the data set is legitimately trimmed or grown. Far above
        // the pre-world-coverage 1,473 US+Canada count either way.
        XCTAssertGreaterThan(all.count, 2500, "world bundle expected")
        XCTAssertNotEqual(all.first?.id, "noaa/9449880",
                          "Friday Harbor must no longer be pinned to the head of the list")
    }

    /// The regression this exists for: `StationItem.all` (`CurrentStation.swift`)
    /// is the list the app actually renders — search, Near Me, the map pin
    /// source — and it had its OWN independent Friday-Harbor pin, structurally
    /// identical to `TideStationRecord.all`'s but a separate implementation.
    /// The test above only asserts the tide-record layer underneath; this one
    /// asserts the thing the UI shows, not its neighbour.
    func testUIStationListIsNotPinnedToOneStation() throws {
        XCTAssertGreaterThan(StationItem.all.count, 2500, "world bundle expected")
        XCTAssertNotEqual(StationItem.all.first?.id, "noaa/9449880",
                          "Friday Harbor must no longer be pinned to the head of the UI's own list")
    }

    /// The no-fix fallback must come from what the user last opened, and only
    /// fall back to a fixed coordinate on a genuinely first run.
    @MainActor
    func testFallbackAnchorPrefersTheLastOpenedStation() throws {
        let service = LocationService.shared
        let oldStatus = service.status
        let oldLocation = service.location
        let recents = RecentsStore.shared
        let oldIDs = recents.ids
        let oldSkip = recents.skipNextRecordID
        service.status = .denied
        service.location = nil
        recents.skipNextRecordID = nil
        defer {
            service.status = oldStatus
            service.location = oldLocation
            recents.ids.forEach { recents.remove($0) }
            oldIDs.reversed().forEach { recents.record($0) }
            recents.skipNextRecordID = oldSkip
        }

        // RecentsStore has no clear() — seed it by recording, and read back
        // through `items`, which is the accessor the app already uses.
        let pompey = try XCTUnwrap(TideStationRecord.all.first {
            $0.name == "Portsmouth" && $0.latitude > 50 && $0.longitude < 0 })
        recents.record(pompey.id)

        let last = try XCTUnwrap(RecentsStore.shared.lastOpened,
                                 "lastOpened must follow the most recent record()")
        XCTAssertEqual(last.id, pompey.id)

        // LocationService.location is nil in a test process, so the anchor
        // falls through to the last-opened station rather than to Annapolis.
        let anchor = LocationService.shared.rankingAnchor
        XCTAssertEqual(anchor.lat, pompey.latitude, accuracy: 0.001,
                       "with no fix, the ranking anchor must follow the last opened station")
        XCTAssertNotEqual(anchor.lat, firstRunFix.lat, accuracy: 0.001,
                          "Chesapeake Bay is the first-run value only")

    }
}
