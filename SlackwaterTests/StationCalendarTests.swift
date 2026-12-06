// Slackwater — GPL v3. Station calendar subscriptions: what each kind publishes, what it's
// called, and which toggles the tier gates.
import XCTest
@testable import Slackwater

final class StationCalendarTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "station-calendar-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    // MARK: what a kind publishes

    @MainActor func testSuccessorCollisionRetainsDisplacedCalendarForCleanup() throws {
        let d = defaults()
        let old = "current:noaa/old", successor = "current:noaa/new"
        let subscriptions = [StationCalendar(stationID: successor, calendarID: "legacy")]
        d.set(try JSONEncoder().encode(subscriptions), forKey: AppGroup.stationCalendarsKey)
        d.set([old: "old-window", successor: "new-window"], forKey: "slackwater.currentWindowCalendarIDs")
        let store = StationCalendarStore(defaults: d, successors: [old: successor])
        XCTAssertEqual(store.calendarID(for: successor), "new-window")
        XCTAssertEqual(Array(store.orphanedWindowCalendars.values), ["old-window"])
    }

    @MainActor func testReusedCalendarIsNotDeletedByOrphanCleanup() {
        let store = StationCalendarStore(defaults: defaults(), successors: [:])
        let id = "current:noaa/test"
        store.rememberOrphanCalendar("calendar", for: id)
        store.subscribe(id)
        store.setCalendarID("calendar", for: id)
        XCTAssertTrue(store.orphanedWindowCalendars.isEmpty)
    }

    @MainActor func testResubscribingCancelsPendingCalendarRemoval() {
        let d = defaults()
        let store = StationCalendarStore(defaults: d, successors: [:])
        let id = "current:noaa/test"
        store.rememberOrphanCalendar("legacy", for: id)
        store.subscribe(id)
        XCTAssertTrue(store.orphanedWindowCalendars.isEmpty)
        XCTAssertEqual(store.calendarIDsForRemoval(id), ["legacy"],
                       "the old calendar must remain tracked for a later turn-off")
        store.setCalendarID("new-window", for: id)
        let restored = StationCalendarStore(defaults: d, successors: [:])
        XCTAssertEqual(Set(restored.calendarIDsForRemoval(id)), ["legacy", "new-window"])
        XCTAssertTrue(restored.orphanedWindowCalendars.isEmpty)
    }

    @MainActor func testUnavailableLegacyCalendarIsRetainedAfterUnsubscribe() {
        let d = defaults()
        let id = "current:noaa/test"
        let store = StationCalendarStore(defaults: d, successors: [:])
        store.subscribe(id)
        store.rememberOrphanCalendar("legacy", for: id)
        store.unsubscribe(id)
        let restored = StationCalendarStore(defaults: d, successors: [:])
        XCTAssertEqual(Array(restored.orphanedWindowCalendars.values), ["legacy"])
    }

    @MainActor func testRevokedAccessPreservesCalendarIdentifiersWithoutDeletingCalendars() throws {
        let d = defaults()
        let id = "current:noaa/test"
        d.set(try JSONEncoder().encode([StationCalendar(stationID: id, calendarID: "legacy")]),
              forKey: AppGroup.stationCalendarsKey)
        d.set([id: "window"], forKey: "slackwater.currentWindowCalendarIDs")
        let store = StationCalendarStore(defaults: d, successors: [:])
        store.unsubscribe(id, preserveInvalidation: true)
        let restored = StationCalendarStore(defaults: d, successors: [:])
        XCTAssertTrue(restored.orphanedWindowCalendars.isEmpty)
        restored.subscribe(id)
        XCTAssertEqual(Set(restored.calendarIDsForRemoval(id)), ["legacy", "window"])
        XCTAssertTrue(restored.orphanedWindowCalendars.isEmpty)
    }

    @MainActor func testResubscribingAfterAnExactCHSRenameRestoresPreservedCalendars() {
        let d = defaults(), old = "chs-dodd-narrows"
        let id = StationSuccessors.resolve(old)
        d.set([old: ["legacy": "legacy", "window": "window"]], forKey: "slackwater.preservedCalendarIDs")
        let store = StationCalendarStore(defaults: d)
        store.subscribe(id)
        XCTAssertEqual(Set(store.calendarIDsForRemoval(id)), ["legacy", "window"])
    }

    @MainActor func testResubscribingAfterAnExactCHSRenameAdoptsPendingCalendar() {
        let old = "chs-dodd-narrows", id = StationSuccessors.resolve("chs-dodd-narrows")
        let store = StationCalendarStore(defaults: defaults())
        store.rememberOrphanCalendar("legacy", for: old)
        store.subscribe(id)
        XCTAssertEqual(store.calendarIDsForRemoval(id), ["legacy"])
        XCTAssertTrue(store.orphanedWindowCalendars.isEmpty)
    }

    @MainActor func testCorruptSubscriptionDataDoesNotOrphanCalendars() {
        let defaults = defaults()
        defaults.set(Data("invalid".utf8), forKey: AppGroup.stationCalendarsKey)
        defaults.set(["current:noaa/test": "calendar-id"], forKey: "slackwater.currentWindowCalendarIDs")
        let store = StationCalendarStore(defaults: defaults, successors: [:])
        XCTAssertTrue(store.orphanedWindowCalendars.isEmpty)
    }

    func testEmptyValidForecastWaitsForAnEventBeforeCreatingCalendar() {
        let id = "current:noaa/weak"
        XCTAssertTrue(calendarWriteGroups([], subscribed: [id], live: [id], skipping: [])[id]?.isEmpty == true)
        XCTAssertFalse(calendarShouldCreate(stationID: id, stopped: [], hasEvents: false))
        XCTAssertTrue(calendarShouldCreate(stationID: id, stopped: [], hasEvents: true))
        XCTAssertFalse(calendarShouldCreate(stationID: id, stopped: [id], hasEvents: true))
    }

    func testATideStationPublishesBothExtremesAndEclipses() {
        XCTAssertEqual(calendarTriggers(for: .tide), [.tideExtreme(high: true),
                                                      .tideExtreme(high: false), .eclipse])
    }

    func testACurrentStationPublishesSlackWindowsAndEclipses() {
        XCTAssertEqual(calendarTriggers(for: .current), [.slackWindowOpens, .eclipse])
    }

    func testADerivedGatePublishesItsSlacksAndEclipses() {
        XCTAssertEqual(calendarTriggers(for: .derived), [.slack, .eclipse])
    }

    func testMaxFloodAndEbbAreNotPublished() {
        // ~8 events a day would make the calendar unreadable (spec §5.1).
        XCTAssertFalse(calendarTriggers(for: .current).contains(.currentPeak(flood: true)))
        XCTAssertFalse(calendarTriggers(for: .current).contains(.currentPeak(flood: false)))
    }

    // MARK: titles

    func testATideAndACurrentStationSharingANameGetDifferentTitles() {
        // Friday Harbor is both a tide station and a current station. One title between them
        // would have each run adopt the other's calendar and rewrite its events.
        XCTAssertNotEqual(stationCalendarTitle(name: "Friday Harbor", kind: .tide),
                          stationCalendarTitle(name: "Friday Harbor", kind: .current))
    }

    func testATitleNamesTheStationAndItsSeries() {
        XCTAssertEqual(stationCalendarTitle(name: "Friday Harbor", kind: .tide), "Friday Harbor Tides")
        XCTAssertEqual(stationCalendarTitle(name: "Race Passage", kind: .current), "Race Passage Currents · Slackwater")
        XCTAssertEqual(stationCalendarTitle(name: "Dodd Narrows", kind: .derived), "Dodd Narrows Currents")
        XCTAssertEqual(stationCalendarTitle(name: "Dodd Narrows", kind: .derived, stationID: StationSuccessors.resolve("chs-dodd-narrows")),
                       stationCalendarTitle(name: "Dodd Narrows", kind: .current))
    }

    // MARK: calendars are Premium

    func testAFreeUsersFirstStationOpensTheTierSheet() {
        XCTAssertEqual(calendarSubscriptionChange([], stationID: "a", premium: false), .upsell)
    }

    func testALapsedPremiumKeepsWhatItPublishedAndCannotAdd() {
        // What a lapsed Premium published stays on and can still be taken down (spec §5.1);
        // adding to it is what the tier buys.
        let on = (1...3).map { StationCalendar(stationID: "s\($0)", calendarID: "cal-\($0)") }

        XCTAssertEqual(calendarSubscriptionChange(on, stationID: "new", premium: false), .upsell)
        XCTAssertEqual(calendarSubscriptionChange(on, stationID: "s2", premium: false), .remove,
                       "turning one of them off is still allowed")
    }

    func testPremiumAddsAlongsideWhatIsAlreadyOn() {
        let on = [StationCalendar(stationID: "a", calendarID: "cal-a")]
        XCTAssertEqual(calendarSubscriptionChange(on, stationID: "b", premium: true), .add)
    }

    func testTurningOffTheStationThatIsOnRemovesIt() {
        let on = [StationCalendar(stationID: "a", calendarID: "cal-a")]
        XCTAssertEqual(calendarSubscriptionChange(on, stationID: "a", premium: false), .remove)
        XCTAssertEqual(calendarSubscriptionChange(on, stationID: "a", premium: true), .remove)
    }

    func testCalendarSubscriptionRequiresCalendarOrAnEmptyForecast() {
        XCTAssertTrue(calendarSubscriptionReady(calendarID: nil, noEvents: true))
        XCTAssertFalse(calendarSubscriptionReady(calendarID: nil, noEvents: false))
        XCTAssertTrue(calendarSubscriptionReady(calendarID: "calendar", noEvents: false))
        XCTAssertFalse(calendarSubscriptionReady(calendarID: nil, noEvents: false))
    }

    // MARK: the store

    @MainActor func testSubscriptionsSurviveARoundTrip() {
        let d = defaults()
        let store = StationCalendarStore(defaults: d)
        store.subscribe("a")
        store.setCalendarID("cal-a", for: "a")

        let reloaded = StationCalendarStore(defaults: d)

        XCTAssertEqual(reloaded.subscriptions, [StationCalendar(stationID: "a", calendarID: "cal-a")])
        XCTAssertEqual(reloaded.calendarID(for: "a"), "cal-a")
    }

    @MainActor func testCurrentCalendarKeepsItsOwnIdentifierAcrossOlderAppWrites() throws {
        let d = defaults()
        let id = "current:noaa/PUG1701"
        let legacy = [StationCalendar(stationID: id, calendarID: "legacy-calendar")]
        let legacyData = try JSONEncoder().encode(legacy)
        d.set(legacyData, forKey: AppGroup.stationCalendarsKey)
        let store = StationCalendarStore(defaults: d)
        XCTAssertNil(store.calendarID(for: id), "an updated app must not write to the old calendar")
        store.setCalendarID("window-calendar", for: id)
        XCTAssertEqual(try JSONDecoder().decode([StationCalendar].self,
                                                  from: XCTUnwrap(d.data(forKey: AppGroup.stationCalendarsKey))), legacy)
        d.set(legacyData, forKey: AppGroup.stationCalendarsKey)
        XCTAssertEqual(StationCalendarStore(defaults: d).calendarID(for: id), "window-calendar")
        XCTAssertNotEqual(stationCalendarTitle(name: "Race Passage", kind: .current), "Race Passage Currents")
        XCTAssertEqual(Set(store.calendarIDsForRemoval(id)), ["legacy-calendar", "window-calendar"])
        store.unsubscribe(id)
        let reloaded = StationCalendarStore(defaults: d)
        XCTAssertNil(reloaded.calendarID(for: id))
        XCTAssertEqual(reloaded.orphanedWindowCalendars[id], "window-calendar")
        reloaded.forgetWindowCalendar(for: id)
        XCTAssertTrue(reloaded.orphanedWindowCalendars.isEmpty)
    }

    @MainActor func testChsCurrentCalendarsAlsoKeepTheirOwnIdentifier() throws {
        let d = defaults()
        let id = try XCTUnwrap(ChsCurrentGateInfo.all.first?.id)
        let legacy = [StationCalendar(stationID: id, calendarID: "legacy-calendar")]
        d.set(try JSONEncoder().encode(legacy), forKey: AppGroup.stationCalendarsKey)
        let store = StationCalendarStore(defaults: d)
        XCTAssertNil(store.calendarID(for: id))
        store.setCalendarID("window-calendar", for: id)
        XCTAssertEqual(StationCalendarStore(defaults: d).calendarID(for: id), "window-calendar")
    }

    // MARK: which calendars a run rewrites

    private func entry(_ stationID: String) -> AlertEntry {
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        return AlertEntry(stationID: stationID,
                          occurrence: AlertOccurrence(ruleID: UUID(), event: t, fire: t),
                          copy: AlertCopy(title: "Slack window", body: "14:32"),
                          url: nil,
                          place: AlertPlace(name: "Race Passage", tz: .gmt))
    }

    func testASubscribedStationWithNoEventsIsStillEmptied() {
        // It resolved and genuinely has nothing in the next 90 days — an empty plan is the
        // truth, and a calendar holding last month's events must be cleared.
        let groups = calendarWriteGroups([], subscribed: ["a"], live: ["a"], skipping: [])

        XCTAssertEqual(Set(groups.keys), ["a"])
        XCTAssertEqual(groups["a"]?.count, 0)
    }

    func testAStationThatCouldNotLoadIsLeftAlone() {
        // "Nothing known yet" is not "delete the next 90 days" — a CHS station waiting on its
        // fit must not have its calendar wiped on every foreground.
        let groups = calendarWriteGroups([], subscribed: ["a", "b"], live: ["a", "b"], skipping: ["b"])

        XCTAssertEqual(Set(groups.keys), ["a"])
    }

    func testEntriesGoToTheirOwnStationsCalendar() {
        let groups = calendarWriteGroups([entry("a"), entry("b"), entry("a")],
                                         subscribed: ["a", "b"], live: ["a", "b"], skipping: [])

        XCTAssertEqual(groups["a"]?.count, 2)
        XCTAssertEqual(groups["b"]?.count, 1)
    }

    func testAStationTurnedOffDuringTheResolveIsNotWritten() {
        // The real shape of it: `subscribed` is the snapshot the 90-day resolve started from, so
        // a station turned off since is still in it, carrying a full plan. Writing that plan
        // would build a fresh calendar seconds after the user watched its own be deleted — one
        // the app holds no id for and can never remove.
        let groups = calendarWriteGroups([entry("gone"), entry("a")],
                                         subscribed: ["a", "gone"], live: ["a"], skipping: [])

        XCTAssertEqual(Set(groups.keys), ["a"])
        XCTAssertEqual(groups["a"]?.count, 1)
    }

    func testAStationTurnedOnDuringTheResolveWaitsForItsOwnPass() {
        // The other side of the intersection: the store holds it, but this run's resolve never
        // planned for it. An empty plan would read as "delete the next 90 days" on a calendar
        // another device may already have filled. Its own toggle drives the pass that fills it.
        let groups = calendarWriteGroups([entry("a")], subscribed: ["a"], live: ["a", "new"],
                                         skipping: [])

        XCTAssertEqual(Set(groups.keys), ["a"])
    }

    func testASkippedStationsEntriesCannotResurrectIt() {
        // A station's own entries must not override a skip: a plan for a station that could not
        // load is a stale leftover, not proof it resolved after all.
        let groups = calendarWriteGroups([entry("b")], subscribed: ["a", "b"], live: ["a", "b"],
                                         skipping: ["b"])

        XCTAssertEqual(Set(groups.keys), ["a"])
    }

    func testAStoppedStationIsEmptiedWithoutAPlan() {
        // A free day's calendar after the day ends: it was never resolved, and its events go.
        let groups = calendarWriteGroups([entry("b")], subscribed: ["a"], live: ["a", "b"],
                                         skipping: [], stopped: ["b"])

        XCTAssertEqual(Set(groups.keys), ["a", "b"])
        XCTAssertEqual(groups["b"]?.count, 0)
    }

    func testAStoppedStationTurnedOffIsNotWritten() {
        let groups = calendarWriteGroups([], subscribed: [], live: [], skipping: [], stopped: ["b"])

        XCTAssertTrue(groups.isEmpty, "turned off since: no calendar to empty")
    }

    // MARK: free day calendars

    func testOldSubscriptionsDecodeUnmarked() {
        let json = #"[{"stationID":"noaa/9444900","calendarID":"x"}]"#.data(using: .utf8)!
        XCTAssertEqual(try JSONDecoder().decode([StationCalendar].self, from: json).first?.freeDay, false)
    }

    func testFreeDayCalendarStopsWithoutPremium() {
        let subs = [StationCalendar(stationID: "a"), StationCalendar(stationID: "b", freeDay: true)]
        XCTAssertEqual(publishingStations(subs, premium: true), ["a", "b"])
        XCTAssertEqual(publishingStations(subs, premium: false), ["a"])
        XCTAssertTrue(calendarStopped(StationCalendar(stationID: "b", freeDay: true), premium: false))
        XCTAssertFalse(calendarStopped(StationCalendar(stationID: "b", freeDay: true), premium: true))
        XCTAssertFalse(calendarStopped(StationCalendar(stationID: "a"), premium: false))
    }

    @MainActor func testPurchaseClearsFreeDayMarks() {
        let d = defaults()
        let store = StationCalendarStore(defaults: d)
        store.subscribe("a", freeDay: true)
        XCTAssertEqual(store.subscriptions.first?.freeDay, true)

        store.clearFreeDayMarks()

        XCTAssertEqual(store.subscriptions.first?.freeDay, false)
        XCTAssertEqual(StationCalendarStore(defaults: d).subscriptions.first?.freeDay, false)
    }

    @MainActor func testAFreeDayMarkSurvivesARoundTrip() {
        let d = defaults()
        StationCalendarStore(defaults: d).subscribe("a", freeDay: true)

        XCTAssertEqual(StationCalendarStore(defaults: d).subscriptions.first?.freeDay, true)
    }

    @MainActor func testASubscribedStationWithoutACalendarYetReturnsNilID() {
        let store = StationCalendarStore(defaults: defaults())
        store.subscribe("a")

        XCTAssertNil(store.calendarID(for: "a"), "no EventKit calendar exists for it yet")
    }

    @MainActor func testSubscribingTwiceKeepsOneSubscriptionAndItsCalendar() {
        let store = StationCalendarStore(defaults: defaults())
        store.subscribe("a")
        store.setCalendarID("cal-a", for: "a")
        store.subscribe("a")

        XCTAssertEqual(store.subscriptions.count, 1)
        XCTAssertEqual(store.calendarID(for: "a"), "cal-a")
    }

    @MainActor func testUnsubscribingForgetsTheCalendar() {
        let store = StationCalendarStore(defaults: defaults())
        store.subscribe("a")
        store.setCalendarID("cal-a", for: "a")
        store.unsubscribe("a")

        XCTAssertEqual(store.subscriptions, [])
        XCTAssertNil(store.calendarID(for: "a"))
    }

    @MainActor func testSubscribeSkipsNotifyingOnlyWhenToldTo() {
        // A caller that drives its own `AlertScheduler.reschedule()` and awaits the result
        // (CalendarStationsView.subscribeAndVerify) passes `notify: false` so `onChange` doesn't
        // also fire `requestReschedule()` — that would be a second, unawaited pass over the same
        // 90-day resolve. Every other caller keeps the default.
        let store = StationCalendarStore(defaults: defaults())
        var notified = 0
        store.onChange = { notified += 1 }

        store.subscribe("a", notify: false)
        XCTAssertEqual(notified, 0)

        store.subscribe("b")
        XCTAssertEqual(notified, 1)
    }
}
