// Slackwater — GPL v3. Which stations publish a calendar of their own, and what goes in one (docs/alerts.md §5.1).
import Foundation

/// Only generated events that have not started are invalidated; personal events remain untouched.
func calendarInvalidationRemovals(_ events: [(start: Date, url: URL?)], stationID: String, now: Date) -> [Int] {
    events.indices.filter {
        events[$0].start > now && events[$0].url.map { AlertCalendar.urlNames(stationID, url: $0) } == true
    }
}

/// A missing legacy calendar can have been deleted; a missing current calendar may still sync in.
func calendarInvalidationCanProceed(windowID: String?, found: Set<String>) -> Bool {
    windowID.map { found.contains($0) } ?? true
}

/// A rejected model can disappear before Calendar access is granted, so the cleanup survives launch.
enum CurrentCalendarInvalidations {
    private static let key = "slackwater.invalidatedCurrentCalendars"
    private static let deferredKey = "slackwater.deferredCurrentCalendarInvalidations"

    static func pending(in defaults: UserDefaults = AppGroup.defaults) -> Set<String> {
        Set((defaults.stringArray(forKey: key) ?? []).map(canonicalID))
    }

    static func reset(in defaults: UserDefaults = AppGroup.defaults) {
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: deferredKey)
    }

    static func deferred(in defaults: UserDefaults = AppGroup.defaults) -> [String: [String]] {
        let saved = defaults.dictionary(forKey: deferredKey) as? [String: [String]] ?? [:]
        return Dictionary(grouping: saved) { canonicalID($0.key) }
            .mapValues { Set($0.flatMap(\.value)).sorted() }
    }

    static func recordDeferred(stationID: String, calendarIDs: Set<String>, in defaults: UserDefaults = AppGroup.defaults) {
        guard !calendarIDs.isEmpty else { return }
        let stationID = canonicalID(stationID)
        var entries = deferred(in: defaults)
        entries[stationID] = Array(Set(entries[stationID] ?? []).union(calendarIDs)).sorted()
        defaults.set(entries, forKey: deferredKey)
    }

    @MainActor static func retryDeferred(in defaults: UserDefaults = AppGroup.defaults,
                                         clear: (String, String) -> Bool) {
        var entries = deferred(in: defaults)
        for (stationID, ids) in entries {
            let remaining = ids.filter { !clear(stationID, $0) }
            entries[stationID] = remaining.isEmpty ? nil : remaining
        }
        defaults.set(entries, forKey: deferredKey)
    }

    static func forget(stationID: String, in defaults: UserDefaults = AppGroup.defaults) {
        let stationID = canonicalID(stationID)
        var entries = deferred(in: defaults)
        entries.removeValue(forKey: stationID)
        defaults.set(entries, forKey: deferredKey)
        defaults.set(pending(in: defaults).subtracting([stationID]).sorted(), forKey: key)
    }

    static func record(_ ids: Set<String>, in defaults: UserDefaults = AppGroup.defaults) {
        guard !ids.isEmpty else { return }
        defaults.set(pending(in: defaults).union(ids.map(canonicalID)).sorted(), forKey: key)
    }

    private static func canonicalID(_ id: String) -> String { ChsModelStore.rekeys[id] ?? id }

    @MainActor static func retry(in defaults: UserDefaults = AppGroup.defaults,
                                 clear: (String) -> Bool) {
        for id in pending(in: defaults).sorted() where clear(id) {
            defaults.set(pending(in: defaults).subtracting([id]).sorted(), forKey: key)
        }
    }
}

/// One station's calendar. `calendarID` is empty until EventKit has made or adopted it.
/// `freeDay` marks one turned on during a free day: it stops publishing when the day ends.
struct StationCalendar: Codable, Equatable, Identifiable {
    var stationID: String
    var calendarID: String = ""
    var freeDay: Bool = false
    var id: String { stationID }
}

extension StationCalendar {
    // Subscriptions saved before `freeDay` existed have no such key.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stationID = try c.decode(String.self, forKey: .stationID)
        calendarID = try c.decodeIfPresent(String.self, forKey: .calendarID) ?? ""
        freeDay = try c.decodeIfPresent(Bool.self, forKey: .freeDay) ?? false
    }
}

/// The stations whose calendars publish this run. A free day's calendars stop with it; one
/// turned on while Premium was bought keeps publishing after a lapse (docs/alerts.md §5.1).
func publishingStations(_ subs: [StationCalendar], premium: Bool) -> [String] {
    subs.filter { premium || !$0.freeDay }.map(\.stationID)
}

/// A calendar a free day turned on, read after that day ended: kept, but no longer publishing.
func calendarStopped(_ sub: StationCalendar, premium: Bool) -> Bool {
    sub.freeDay && !premium
}

/// Which series a station reads in — the half of its calendar's title that keeps a tide
/// station and a current station of the same name apart.
enum StationCalendarKind {
    case tide, current, derived
}

extension WidgetRecord {
    var calendarKind: StationCalendarKind {
        switch self {
        case .tide: .tide
        case .current: .current
        case .derived: .derived
        }
    }
}

/// What a station's calendar publishes (spec §5.1): the planning events, not everything the
/// station knows. A current station's maxima and bare slacks would put ~8 events a day in
/// someone's calendar and make it unreadable. Eclipses come twice a year and ride along
/// everywhere.
func calendarTriggers(for kind: StationCalendarKind) -> [AlertTrigger] {
    switch kind {
    case .tide: [.tideExtreme(high: true), .tideExtreme(high: false), .eclipse]
    case .current: [.slackWindowOpens, .eclipse]
    case .derived: [.slack, .eclipse]
    }
}

/// The calendar's name, as it reads in someone's calendar list. The series is part of it
/// because a place can have both: Friday Harbor is a tide station AND a current station, and
/// one title between the two would have each run adopt the other's calendar and rewrite its
/// events.
func stationCalendarTitle(name: String, kind: StationCalendarKind, stationID: String? = nil) -> String {
    switch kind {
    case .tide: "\(name) Tides"
    case .current: "\(name) Currents · Slackwater"
    case .derived: stationID.map(usesWindowCalendar) == true ? "\(name) Currents · Slackwater" : "\(name) Currents"
    }
}

private func usesWindowCalendar(_ stationID: String) -> Bool {
    stationID.hasPrefix("current:") || ChsCurrentGateInfo.all.contains { $0.id == stationID }
}

/// What turning a station's toggle does, given what is already on.
enum CalendarSubscriptionChange: Equatable {
    case add
    /// Nothing changes and the Premium sheet opens: station calendars are Premium (spec §2).
    case upsell
    case remove
}

func calendarSubscriptionChange(_ subscriptions: [StationCalendar], stationID: String,
                                premium: Bool) -> CalendarSubscriptionChange {
    // Turning off is never gated: a lapsed Premium keeps what it published (spec §5.1) and can
    // always take it down. Turning on is what Premium buys.
    if subscriptions.contains(where: { $0.stationID == stationID }) { return .remove }
    return premium ? .add : .upsell
}

func calendarSubscriptionReady(calendarID: String?, noEvents: Bool) -> Bool {
    calendarID != nil || noEvents
}

@MainActor final class StationCalendarStore: ObservableObject {
    static let shared = StationCalendarStore(defaults: AppGroup.defaults)

    @Published private(set) var subscriptions: [StationCalendar]
    /// Assigned once at launch (SlackwaterApp.init) to the scheduler, like AlertRuleStore's.
    var onChange: () -> Void = {}
    private let defaults: UserDefaults
    // TODO(#944): Revisit separate calendars after older builds and rollback are no longer supported.
    // Kept outside the subscription encoding so an older app cannot overwrite the new id.
    private static let windowIDsKey = "slackwater.currentWindowCalendarIDs"
    private static let preservedIDsKey = "slackwater.preservedCalendarIDs"
    private var windowIDs: [String: String]
    private let subscriptionsDecoded: Bool

    /// `successors` moves a subscription whose station left the bundle to the
    /// station that replaced it (`StationSuccessors`), keeping its calendar.
    init(defaults: UserDefaults, successors: [String: String] = StationSuccessors.bundled) {
        self.defaults = defaults
        let savedWindowIDs = defaults.dictionary(forKey: Self.windowIDsKey) as? [String: String] ?? [:]
        var migratedWindowIDs: [String: String] = [:]
        var displaced: [(String, String)] = []
        // Prefer a successor's own calendar over an older station's calendar.
        let ordered = savedWindowIDs.sorted {
            let a = StationSuccessors.resolve($0.key, in: successors) == $0.key
            let b = StationSuccessors.resolve($1.key, in: successors) == $1.key
            return a == b ? $0.key < $1.key : a
        }
        for (id, calendarID) in ordered {
            let resolved = StationSuccessors.resolve(id, in: successors)
            if migratedWindowIDs[resolved] == nil { migratedWindowIDs[resolved] = calendarID }
            else { displaced.append((id, calendarID)) }
        }
        // Keep displaced identifiers for the orphan sweep, except when both names refer
        // to the same EventKit calendar (which is still in use by the successor).
        for (id, calendarID) in displaced where !migratedWindowIDs.values.contains(calendarID) {
            migratedWindowIDs["orphaned-window:" + id] = calendarID
        }
        windowIDs = migratedWindowIDs
        if migratedWindowIDs != savedWindowIDs { defaults.set(migratedWindowIDs, forKey: Self.windowIDsKey) }
        // UI-test hook, like FavoritesStore's `-resetFavorites`: this store and the
        // EventKit calendars it names both persist across a run's separate app launches
        // (same simulator, same App Group), so a test that toggles a calendar on needs its
        // own way back to a clean slate.
        if CommandLine.arguments.contains("-resetCalendars") {
            defaults.removeObject(forKey: AppGroup.stationCalendarsKey)
            defaults.removeObject(forKey: Self.windowIDsKey)
            defaults.removeObject(forKey: Self.preservedIDsKey)
            windowIDs = [:]
        }
        let data = defaults.data(forKey: AppGroup.stationCalendarsKey)
        let decoded = data.flatMap { try? JSONDecoder().decode([StationCalendar].self, from: $0) }
        subscriptionsDecoded = data == nil || decoded != nil
        let stored = decoded ?? []
        var merged: [StationCalendar] = []
        for subscription in stored {
            let id = StationSuccessors.resolve(subscription.stationID, in: successors)
            if let i = merged.firstIndex(where: { $0.stationID == id }) {
                // Keep the successor's own calendar if it has one. A paid
                // subscription must survive a collision with a free day.
                if merged[i].calendarID.isEmpty || (subscription.stationID == id && !subscription.calendarID.isEmpty) {
                    merged[i].calendarID = subscription.calendarID
                }
                merged[i].freeDay = merged[i].freeDay && subscription.freeDay
            } else {
                var moved = subscription
                moved.stationID = id
                merged.append(moved)
            }
        }
        subscriptions = merged
        // Queue only future station-linked events for removal, never the
        // calendar itself. Record the cleanup before dropping the old ID.
        let retained = Set(merged.map(\.calendarID)).union(windowIDs.values)
        for sub in stored where !sub.calendarID.isEmpty && !retained.contains(sub.calendarID) {
            CurrentCalendarInvalidations.recordDeferred(stationID: sub.stationID,
                                                        calendarIDs: [sub.calendarID], in: defaults)
        }
        if subscriptions != stored { persist(notify: false) }
    }

    func calendarID(for stationID: String) -> String? {
        guard subscriptions.contains(where: { $0.stationID == stationID }) else { return nil }
        if usesWindowCalendar(stationID) { return windowIDs[stationID].flatMap { $0.isEmpty ? nil : $0 } }
        return subscriptions.first { $0.stationID == stationID }
            .map(\.calendarID).flatMap { $0.isEmpty ? nil : $0 }
    }

    func calendarIDsForRemoval(_ stationID: String) -> [String] {
        guard let subscription = subscriptions.first(where: { $0.stationID == stationID }) else { return [] }
        var ids: [String] = []
        for id in [calendarID(for: stationID), subscription.calendarID].compactMap({ $0 }) where !id.isEmpty && !ids.contains(id) {
            ids.append(id)
        }
        return ids
    }

    var orphanedWindowCalendars: [String: String] {
        guard subscriptionsDecoded else { return [:] }
        let active = Set(subscriptions.map(\.stationID))
        let usedIDs = Set(subscriptions.flatMap { calendarIDsForRemoval($0.stationID) })
        return windowIDs.filter { !active.contains($0.key) && !$0.value.isEmpty && !usedIDs.contains($0.value) }
    }

    func rememberOrphanCalendar(_ id: String, for stationID: String) {
        guard !id.isEmpty else { return }
        windowIDs["orphaned-window:removed:" + stationID + ":" + id] = id
        defaults.set(windowIDs, forKey: Self.windowIDsKey)
    }

    func forgetWindowCalendar(for stationID: String) {
        guard windowIDs.removeValue(forKey: stationID) != nil else { return }
        defaults.set(windowIDs, forKey: Self.windowIDsKey)
    }

    /// Idempotent: subscribing to a station already on keeps the calendar it already has.
    /// `notify: false` is for a caller that drives its own reschedule and awaits the result —
    /// firing `onChange` too would start a second, unawaited pass over the same work.
    func subscribe(_ stationID: String, notify: Bool = true, freeDay: Bool = false) {
        guard !subscriptions.contains(where: { $0.stationID == stationID }) else { return }
        var preserved = defaults.dictionary(forKey: Self.preservedIDsKey) as? [String: [String: String]] ?? [:]
        var saved = preserved.removeValue(forKey: stationID) ?? [:]
        let legacyID = ChsModelStore.legacyIDs[stationID]
        if let legacyID, let old = preserved.removeValue(forKey: legacyID) {
            saved.merge(old) { current, previous in current.isEmpty ? previous : current }
        }
        defaults.set(preserved, forKey: Self.preservedIDsKey)
        if let window = saved["window"], !window.isEmpty, windowIDs[stationID] == nil {
            windowIDs[stationID] = window
            defaults.set(windowIDs, forKey: Self.windowIDsKey)
        }
        let prefixes = [stationID, legacyID].compactMap { $0 }.map { "orphaned-window:removed:" + $0 + ":" }
        let pending = windowIDs.filter { entry in prefixes.contains { entry.key == $0 + entry.value } }
        let activeWindow = windowIDs[stationID]
        let legacy = pending.values.sorted().first { $0 != activeWindow } ?? saved["legacy"] ?? ""
        for (key, id) in pending where id == legacy || id == activeWindow { windowIDs.removeValue(forKey: key) }
        if !pending.isEmpty { defaults.set(windowIDs, forKey: Self.windowIDsKey) }
        subscriptions.append(StationCalendar(stationID: stationID, calendarID: legacy, freeDay: freeDay))
        persist(notify: notify)
    }

    /// A purchase keeps what a free day turned on, through any later lapse.
    func clearFreeDayMarks() {
        guard subscriptions.contains(where: \.freeDay) else { return }
        for i in subscriptions.indices { subscriptions[i].freeDay = false }
        persist()
    }

    func unsubscribe(_ stationID: String, preserveInvalidation: Bool = false) {
        if preserveInvalidation, let sub = subscriptions.first(where: { $0.stationID == stationID }) {
            var preserved = defaults.dictionary(forKey: Self.preservedIDsKey) as? [String: [String: String]] ?? [:]
            preserved[stationID] = ["legacy": sub.calendarID, "window": windowIDs[stationID] ?? ""]
            defaults.set(preserved, forKey: Self.preservedIDsKey)
        }
        if preserveInvalidation && CurrentCalendarInvalidations.pending(in: defaults).contains(stationID) {
            CurrentCalendarInvalidations.recordDeferred(stationID: stationID,
                calendarIDs: Set(calendarIDsForRemoval(stationID)), in: defaults)
        } else if !preserveInvalidation {
            CurrentCalendarInvalidations.forget(stationID: stationID, in: defaults)
        }
        if preserveInvalidation { forgetWindowCalendar(for: stationID) }
        subscriptions.removeAll { $0.stationID == stationID }
        persist()
    }

    func setCalendarID(_ id: String, for stationID: String) {
        guard let i = subscriptions.firstIndex(where: { $0.stationID == stationID }) else { return }
        if usesWindowCalendar(stationID) {
            windowIDs[stationID] = id
            defaults.set(windowIDs, forKey: Self.windowIDsKey)
            onChange()
            return
        }
        subscriptions[i].calendarID = id
        persist()
    }

    private func persist(notify: Bool = true) {
        defer { if notify { onChange() } }
        // An encoding failure keeps what's stored rather than overwriting it with nothing.
        guard let data = try? JSONEncoder().encode(subscriptions) else { return }
        defaults.set(data, forKey: AppGroup.stationCalendarsKey)
    }
}
