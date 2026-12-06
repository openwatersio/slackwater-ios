// Slackwater — GPL v3. Rejected models cannot leave generated current events behind.
import XCTest
@testable import Slackwater

final class CalendarInvalidationTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "calendar-invalidation-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    @MainActor func testMissingLegacyCalendarIsRetriedAfterItAppears() {
        let d = defaults()
        CurrentCalendarInvalidations.recordDeferred(stationID: "gate", calendarIDs: ["legacy"], in: d)
        CurrentCalendarInvalidations.retryDeferred(in: d) { _, _ in false }
        XCTAssertEqual(CurrentCalendarInvalidations.deferred(in: d)["gate"], ["legacy"])
        CurrentCalendarInvalidations.retryDeferred(in: d) { station, calendar in
            station == "gate" && calendar == "legacy"
        }
        XCTAssertTrue(CurrentCalendarInvalidations.deferred(in: d).isEmpty)
    }

    @MainActor func testUnsubscribeCancelsDeferredEventRemoval() {
        let d = defaults()
        let store = StationCalendarStore(defaults: d, successors: [:])
        store.subscribe("gate")
        CurrentCalendarInvalidations.record(["gate"], in: d)
        CurrentCalendarInvalidations.recordDeferred(stationID: "gate", calendarIDs: ["legacy"], in: d)
        store.unsubscribe("gate")
        XCTAssertTrue(CurrentCalendarInvalidations.pending(in: d).isEmpty)
        XCTAssertTrue(CurrentCalendarInvalidations.deferred(in: d).isEmpty)
    }

    @MainActor func testUnsubscribeWithoutAccessKeepsPendingCleanup() {
        let d = defaults()
        let store = StationCalendarStore(defaults: d, successors: [:])
        store.subscribe("current:test")
        store.setCalendarID("new", for: "current:test")
        CurrentCalendarInvalidations.record(["current:test"], in: d)
        store.unsubscribe("current:test", preserveInvalidation: true)
        XCTAssertEqual(CurrentCalendarInvalidations.pending(in: d), ["current:test"])
        XCTAssertEqual(CurrentCalendarInvalidations.deferred(in: d)["current:test"], ["new"])
        XCTAssertTrue(store.subscriptions.isEmpty)
    }

    func testMissingLegacyCalendarDoesNotBlockInvalidatingCurrentCalendar() {
        XCTAssertTrue(calendarInvalidationCanProceed(windowID: "current", found: ["current"]))
        XCTAssertFalse(calendarInvalidationCanProceed(windowID: "current", found: ["legacy"]))
        XCTAssertTrue(calendarInvalidationCanProceed(windowID: nil, found: []))
    }

    func testOnlyFutureEventsWithTheAffectedStationsMintedURLAreRemoved() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000), id = "chs-dodd-narrows"
        let own = deepLink(forStationID: id)
        let canonicalID = StationSuccessors.resolve(id)
        let canonical = deepLink(forStationID: canonicalID)
        let shared = try XCTUnwrap(shareURL(forStationID: id, at: now, tz: .gmt))
        let events: [(start: Date, url: URL?)] = [
            (now.addingTimeInterval(1), own),
            (now.addingTimeInterval(2), shared),
            (now.addingTimeInterval(3), canonical),
            (now.addingTimeInterval(-1), own),
            (now, own),
            (now.addingTimeInterval(1), nil),
            (now.addingTimeInterval(1), URL(string: "https://example.com/manual")),
            (now.addingTimeInterval(1), deepLink(forStationID: "chs-active-pass")),
        ]
        XCTAssertEqual(calendarInvalidationRemovals(events, stationID: id, now: now), [0, 1, 2])
        XCTAssertEqual(calendarInvalidationRemovals(events, stationID: canonicalID, now: now), [0, 1, 2])
    }

    @MainActor func testPendingCleanupFollowsAnExactCHSStationRename() {
        let d = defaults()
        let old = "chs-dodd-narrows", current = StationSuccessors.resolve("chs-dodd-narrows")
        d.set([old, current], forKey: "slackwater.invalidatedCurrentCalendars")
        var deferred = [old: ["legacy-calendar"]]
        deferred[current, default: []].append("current-calendar")
        d.set(deferred, forKey: "slackwater.deferredCurrentCalendarInvalidations")

        XCTAssertEqual(CurrentCalendarInvalidations.pending(in: d), [current])
        XCTAssertEqual(CurrentCalendarInvalidations.deferred(in: d)[current], ["current-calendar", "legacy-calendar"])
        CurrentCalendarInvalidations.retry(in: d) { $0 == current }
        XCTAssertTrue(CurrentCalendarInvalidations.pending(in: d).isEmpty)
        CurrentCalendarInvalidations.forget(stationID: current, in: d)
        XCTAssertTrue(CurrentCalendarInvalidations.deferred(in: d).isEmpty)
    }

    @MainActor func testInvalidationSurvivesFailedClearsAndAcknowledgesOnlySuccess() {
        let d = defaults()
        let dodd = StationSuccessors.resolve("chs-dodd-narrows"), active = StationSuccessors.resolve("chs-active-pass")
        CurrentCalendarInvalidations.record([dodd, active], in: d)
        CurrentCalendarInvalidations.retry(in: d) { _ in false }
        XCTAssertEqual(CurrentCalendarInvalidations.pending(in: d), [dodd, active])
        CurrentCalendarInvalidations.retry(in: d) { $0 == dodd }
        XCTAssertEqual(CurrentCalendarInvalidations.pending(in: d), [active])
        CurrentCalendarInvalidations.retry(in: d) { _ in true }
        XCTAssertTrue(CurrentCalendarInvalidations.pending(in: d).isEmpty)
    }

    @MainActor func testOldFileScanMarksAndRetainsFilesUntilRefitOrChunkSweep() throws {
        let fitted = try XCTUnwrap(ChsCurrentGateInfo.all.first { !$0.isOnline })
        let online = try XCTUnwrap(ChsCurrentGateInfo.all.first { $0.isOnline })
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func legacy(_ id: String) -> ChsModel {
            ChsModel(stationID: id, iwlsID: "fixture", iwlsName: "Fixture", fittedAt: .now,
                     fitStartMs: 0, fitEndMs: 1, fitDays: 60, offset: 0, rms: 0,
                     constituents: [.init(name: "M2", amplitude: 1, phase: 0)])
        }
        let fittedName = ChsModelStore.filename(fitted.id, suffix: "-current")
        let onlineName = ChsModelStore.filename(online.id, suffix: "-current")
        try JSONEncoder().encode(legacy(fitted.id)).write(to: dir.appendingPathComponent(fittedName))
        try JSONEncoder().encode(legacy(online.id)).write(to: dir.appendingPathComponent(onlineName))
        let d = defaults()
        ChsFitService.invalidateCurrentCalendars(in: [fittedName, onlineName], directory: dir, defaults: d)
        XCTAssertEqual(CurrentCalendarInvalidations.pending(in: d), [fitted.id, online.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(fittedName).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(onlineName).path))
    }

    @MainActor func testMissingOnlineCoverageDoesNotInvalidateCalendars() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let d = defaults()
        ChsFitService.invalidateCurrentCalendars(in: [], directory: dir, defaults: d)
        XCTAssertTrue(CurrentCalendarInvalidations.pending(in: d).isEmpty)
    }

    @MainActor func testCompatibleStoredModelDoesNotInvalidateItsCalendar() throws {
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first { !$0.isOnline })
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = ChsModel(stationID: gate.id, iwlsID: "fixture", iwlsName: gate.name, fittedAt: .now,
                             fitStartMs: 0, fitEndMs: 1, fitDays: gate.fitDays, recipe: gate.recipe,
                             offset: 0, rms: 0, constituents: [.init(name: "M2", amplitude: 1, phase: 0)])
        let name = ChsModelStore.filename(gate.id, suffix: "-current")
        try JSONEncoder().encode(model).write(to: dir.appendingPathComponent(name))
        let d = defaults()
        ChsFitService.invalidateCurrentCalendars(in: [name], directory: dir, defaults: d)
        XCTAssertTrue(CurrentCalendarInvalidations.pending(in: d).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path))
    }
}
