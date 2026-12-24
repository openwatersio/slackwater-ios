// Slackwater — GPL v3. Which stations publish a calendar, a Premium feature (docs/alerts.md §7.4).
import SwiftUI

struct CalendarStationsView: View {
    @ObservedObject private var calendars = StationCalendarStore.shared
    @ObservedObject private var favorites = FavoritesStore.shared
    @ObservedObject private var premium = PremiumStore.shared
    @ObservedObject private var scheduler = AlertScheduler.shared
    @State private var showPremium = false
    @State private var pending: PendingRemoval?
    @State private var denied = false
    @State private var failed = false
    @State private var failedName = ""
    @State private var revoked = false
    @State private var revokedName = ""
    /// The place a detail page opened this list from, listed first whether
    /// or not it is a favourite. Nil from Settings.
    let current: String?

    init(current: String? = nil) {
        self.current = current
    }

    /// A calendar (and its events) about to go away when the user confirms the turn-off
    /// (global constraint: nothing synced vanishes without the user reading the cost first).
    private struct PendingRemoval: Identifiable {
        let off: String
        let offName: String
        let events: Int
        var id: String { off }
    }

    private func name(_ stationID: String) -> String { StationItem.byId[stationID]?.name ?? stationID }

    var body: some View {
        ScrollView {
            // A plain VStack, not LazyVStack or List: a Toggle hosted in either of those never
            // delivers its tap to the Toggle's own Binding on this simulator's iOS build — a
            // person's tap would hit the same dead control, not just this test harness.
            // ponytail: eager layout, not lazy — unlike OfflineManagerList's queue (bounded by
            // construction), nothing in FavoritesStore caps how many stations a person can star.
            // Revisit (a capped list, or a lazy container once the Toggle-tap bug above is
            // understood) if a real favorites list ever gets long enough for this to measure.
            VStack(alignment: .leading, spacing: 10) {
                PremiumRequirement(feature: .calendars)
                    .padding(.bottom, 6)

                if stationIDs.isEmpty {
                    Text("Add a place to your favourites to create a calendar for its tides or slack-water events.")
                        .font(.footnote)
                        .foregroundStyle(SN.foam.opacity(0.62))
                        .accessibilityIdentifier("calendar-empty")
                }
                ForEach(stationIDs, id: \.self) { stationID in
                    row(stationID)
                }
                Text("See tides and slack windows alongside your plans.")
                    .font(.headline)
                    .foregroundStyle(SN.foam)
                    .padding(.top, 16)
                Text("Turning on a place creates a separate calendar in your Calendar app. It contains high and low tides or slack-water events, plus eclipses.")
                    .font(.footnote)
                    .foregroundStyle(SN.foam.opacity(0.62))
                    .padding(.top, 6)
            }
            .padding(16)
            .padding(.bottom, 30)
        }
        .background(CanvasBackground())
        .sheet(isPresented: $showPremium) { PremiumView(opening: .calendars) }
        .alert("Calendar access is off", isPresented: $denied) {
            Button("Open Settings") {
                if let url = SettingsPlatform.current.settingsURL(for: .calendars) { UIApplication.shared.open(url) }
            }
            Button("OK", role: .cancel) {}
        } message: {
            if SettingsPlatform.current == .mac {
                Text("Slackwater needs calendar access to publish a station's events. Turn it on in System Settings → Privacy & Security → Calendars.",
                     comment: "Shown on a Mac when calendar access is off. The path names macOS System Settings panes.")
            } else {
                Text("Slackwater needs calendar access to publish a station's events. Turn it on in Settings → Slackwater.")
            }
        }
        .alert("Couldn't publish \(failedName)", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Slackwater couldn't create a calendar for it. Some calendar accounts — Google, Exchange — don't allow new calendars.")
        }
        .alert("\(revokedName) is off", isPresented: $revoked) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Slackwater will stop publishing to this calendar, but calendar access is off, so it can't remove the calendar itself. Delete it by hand in Calendar if you don't want it anymore.")
        }
        .confirmationDialog(pendingTitle, isPresented: pendingPrompt, presenting: pending) { removal in
            Button("Turn Off", role: .destructive) { Task { await apply(removal) } }
            Button("Cancel", role: .cancel) {}
        } message: { removal in
            Text(removalMessage(removal))
        }
    }

    /// Saved stations, then any station still publishing after it was unsaved: a
    /// subscription outlives the favorite, and the toggle is the only way to end it.
    /// The current place, when there is one, goes first.
    private var stationIDs: [String] {
        var seen = Set<String>()
        return ([current].compactMap { $0 } + favorites.ids + calendars.subscriptions.map(\.stationID))
            .filter { seen.insert($0).inserted }
    }

    private var pendingTitle: String {
        guard let pending else { return "" }
        return "Turn off \(pending.offName)?"
    }

    private func removalMessage(_ removal: PendingRemoval) -> String {
        let events = removal.events == 0 ? "" :
            " and its \(removal.events) upcoming event\(removal.events == 1 ? "" : "s")"
        return "\(removal.offName)'s calendar\(events) will be removed."
    }

    private var pendingPrompt: Binding<Bool> {
        Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    }

    private func row(_ stationID: String) -> some View {
        let on = calendars.subscriptions.contains { $0.stationID == stationID }
        // A station can publish only what this device can predict offline. An online-only CHS
        // gate has no loader record, so it has nothing to write (spec §8). Resolved once — the
        // record is read again below for the calendar kind, and a second `loadRecord` call in
        // the same render pass would be a second catalog scan for a value already in hand.
        // An online gate's stored block can satisfy the loader, which widgets
        // rely on, but a calendar published from it would stop updating once
        // the block ends, so the calendar never treats one as publishable.
        let onlineGate = ChsCurrentGateInfo.all.first { $0.id == stationID }?.isOnline == true
        let record = onlineGate ? nil : WidgetStationLoader.loadRecord(id: stationID)
        let subtitle: String = if let record {
            if on {
                stationCalendarTitle(name: name(stationID), kind: record.calendarKind, stationID: stationID)
            } else {
                switch record.calendarKind {
                case .tide: String(localized: "Add high and low tides")
                case .current, .derived: String(localized: "Add slack-water events")
                }
            }
        } else {
            String(localized: "Needs a download before it can publish",
                   comment: "Calendar list row subtitle: this place's predictions are not on the device yet, so its calendar cannot be turned on.")
        }
        let stopped = calendars.subscriptions.contains {
            $0.stationID == stationID && calendarStopped($0, premium: premium.isPremium)
        }
        return VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { on }, set: { _ in Task { await toggle(stationID) } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name(stationID)).foregroundStyle(.white)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(SN.foam.opacity(0.62))
                }
            }
            // Off is always reachable: removing a calendar needs only its saved
            // EventKit identifiers, not the predictions that went missing.
            .disabled(record == nil && !on)
            .accessibilityIdentifier("calendar-station-\(stationID)")
            if on && !stopped && scheduler.status.calendarNoSlack.contains(stationID) {
                Text("No slack in available predictions")
                    .font(.caption)
                    .foregroundStyle(SN.foam.opacity(0.62))
            }
            if stopped {
                Button { showPremium = true } label: {
                    Label("Stopped — needs Premium", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SN.leaf)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("calendar-stopped-\(stationID)")
            }
        }
        .padding(16)
        .background(SN.cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(SN.cardStroke, lineWidth: 0.5))
    }

    private func toggle(_ stationID: String) async {
        switch calendarSubscriptionChange(calendars.subscriptions, stationID: stationID,
                                          premium: premium.isPremium) {
        case .remove:
            // `futureEventCount`/`removeCalendar` both no-op without `authorized` (Task 5's own
            // guard) — a station subscribed while permission existed and revoked since would
            // otherwise get the normal destructive confirmation promising a deletion this device
            // cannot perform, agree to it, and keep the calendar syncing everywhere else while
            // this toggle reads off. Tell the truth instead: drop the subscription, which is all
            // this device can actually do, and say so.
            guard AlertCalendar.authorized else {
                calendars.unsubscribe(stationID, preserveInvalidation: true)
                revokedName = name(stationID)
                revoked = true
                return
            }
            pending = PendingRemoval(off: stationID, offName: name(stationID),
                                     events: AlertCalendar.futureEventCount(for: stationID, now: appNow()))
        case .add:
            guard await grantedAccess() else { return }
            await subscribeAndVerify(stationID)
        case .upsell:
            // Station calendars are Premium. A lapsed Premium's calendars keep publishing and
            // can still be turned off; turning one on is what the tier buys.
            showPremium = true
        }
    }

    private func apply(_ removal: PendingRemoval) async {
        AlertCalendar.removeCalendar(for: removal.off)
        calendars.unsubscribe(removal.off)
        pending = nil
    }

    /// Subscribes — without notifying (`notify: false`): this call drives its own reschedule and
    /// awaits it directly below, so letting `subscribe` also fire `onChange` would start a
    /// second, unawaited pass over the same work — then runs that reschedule so this toggle can
    /// see the real outcome. `subscribe` first: `StationCalendarStore.setCalendarID` silently
    /// drops the id for a station not yet subscribed. EventKit's writes in `AlertCalendar` are
    /// all `try?` with no logging, so a source that refuses new calendars — Google, Exchange —
    /// would otherwise leave the toggle on with a calendar that never arrives and no explanation.
    private func subscribeAndVerify(_ stationID: String) async {
        calendars.subscribe(stationID, notify: false, freeDay: !premium.hasPurchased)
        await AlertScheduler.shared.reschedule()
        guard !calendarSubscriptionReady(calendarID: calendars.calendarID(for: stationID),
                                         noEvents: AlertScheduler.shared.status.calendarEmpty.contains(stationID)) else { return }
        calendars.unsubscribe(stationID)
        failedName = name(stationID)
        failed = true
    }

    /// Checked before every add — `AlertCalendar.calendarFor` itself has no permission
    /// guard, so this is what tells "no calendar permission" apart from "every source refused
    /// a new calendar" (the `failed` alert above).
    private func grantedAccess() async -> Bool {
        if AlertCalendar.authorized { return true }
        guard await AlertCalendar.requestAccess() else {
            denied = true
            return false
        }
        return true
    }
}
