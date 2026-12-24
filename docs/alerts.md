# Alerts

*A calendar per station, subscribed in Settings, and notifications set from the line under the
strip: press the moment you care about, or say what you want in a sentence. Both are Premium:
reading the app is free, being told is not. Source comments cite this document by section number.*

## 1. Goal

Tell a boater when the water will do the thing they are planning around, without opening the
app. The headline is the **slack window at a current station or gate** — "tell me when I can
get through the pass" — because it is the answer Slackwater computes and tide apps do not:
SlackwaterKit's `currentWindows` over the user's own comfort-current speed. Tide highs and lows, a tide height picked
off the curve, and lunar eclipses ride the same rails.

Two ways in, each matched to how far ahead the question is:

- **A station's calendar** answers "what is this place doing for the next three months", laid over
  the rest of the user's life in an app they already read. Subscribed once, in Settings.
- **A notification** answers "tell me before this particular moment". Set from the alert line
  under the strip (§7.1): press the moment, or type or dictate the question — "next lower low in
  daylight" — and the app turns it into a rule (§7.3).

Everything is computed on the device from the predictions the strip already draws. No server,
no account, no background execution.

## 2. The line

**Reading is free. Being told is Premium.**

- **Free:** every prediction the app shows, as it always has been.
- **Premium:** notifications, and a calendar for as many stations as the user wants — each its own
  calendar syncing to every device the user's calendar account reaches, so they turn them on and
  off per trip in whatever calendar app they already use.

Nothing Slackwater writes to a calendar ever carries an alarm, for anyone. A station calendar is a
reference layer holding around four events a day; alarms on all of them is the behaviour people
uninstall over, and iOS Default Alert Times already lets anyone add their own per calendar.

The alert sheet's Save (§7.2), premium requirement buttons, and Settings support button open the Premium sheet. It also opens when a free user tries to turn off "Sun, moon, stars and planets" in Settings. See [Premium](premium.md).
Reading an answer in the sheet is free; a free user can ask "when is the next lower low" and see
it, and is upsold only on saving the alert.
Settings' Calendars row upsells at the point a station is turned on; the list itself, and turning a
station off, never open the Premium purchase controls.

## 3. Notification alerts

```swift
struct AlertRule: Codable, Identifiable, Equatable {
    var id = UUID()
    var stationID: String        // a concrete catalog id, never a location sentinel
    var trigger: AlertTrigger
    /// Set: one occurrence near this instant; the rule expires after both have passed.
    var once: Date?
    /// Seconds before the event that the notification fires. Zero by default: the calendar's
    /// throwaway rules (§5.1) are rules with no lead, and the alert sheet starts a new rule at
    /// its own half hour (§7.2).
    var lead: TimeInterval = 0
    var sun: SunWindow?          // nil is any time; daylight, goldenHour, blueHour
    var enabled = true
    var heightNeedsReview: Bool?
    var slackNeedsReview: Bool?
    var currentWindowRule = false
    var currentWindowWasOff = false
}

enum AlertTrigger: Codable, Equatable {
    case slackWindowOpens                      // current stations and fitted current gates
    case slack                                 // derived gates: an instant, no speed series
    case currentPeak(flood: Bool)
    case tideExtreme(high: Bool, ofDay: Bool? = nil)   // ofDay: the lower low or higher high of its day
    case tideCrossing(heightM: Double, rising: Bool)
    case eclipse
}
```

- A rule is a notification. There is no delivery field: the calendar is not driven by rules (§5.1).
- A rule names a place the user chose. Rules are created from a detail view, whose station id is
  always concrete, so a rule never follows Current Location.
- **`once` is the whole difference between the sheet's repeat choices (§7.2).** Set, the rule
  watches for the window containing that instant, or the next opening within six hours when
  no window contains it. Other triggers use the nearest occurrence within six hours. A press on a current strip can be later than the window opening, and a
  press on the curve can name a minute the rounded height crosses a little before or after. If the
  selected opening has already passed, rescheduling does not retarget a later window. The
  reschedule drops the rule once the instant and its resolved event are past. Unset, the rule watches every occurrence of
  its trigger. Copy comes from `trigger` either way, so nothing stores a rendered string.
- A sentence makes the same two kinds of rule. "The next low tide" is a `once` rule on the first
  occurrence the sentence describes; "every low tide" is the rule without `once`. The sentence is
  never stored: once it has become a rule, the rule is the whole record (§7.3).
- `tideCrossing` stores metres, the engine's unit, and displays in the user's units. `rising` is
  the direction of the curve at the moment the user pressed.
- A rule made from the sheet or a sentence starts with a 30-minute lead (`alertNewRuleLead`);
  the struct's own default is 0. Lead, the sun window and `once` are edited in the alert sheet,
  from the line that made the rule or from the Alerts screen (§7.2).
- Rules are JSON in the App Group suite under `slackwater.alertRules`, device-local. They do not
  sync through iCloud the way favourites do: two devices holding one rule would buzz twice. A rule
  a build cannot decode is kept byte-for-byte and written back, so moving between builds never
  loses one.

## 4. Occurrences

One pure function turns a rule into dated events. It has no OS dependency and carries most of
the testing.

```swift
struct AlertOccurrence: Equatable, Sendable {
    let ruleID: UUID
    let event: Date          // the water event
    let fire: Date           // event − lead
    let end: Date?           // a window's close
    let noWindow: Bool       // a slack no run under the threshold covers
    let heightM: Double?
    var key: String { "\(ruleID.uuidString).\(Int(event.timeIntervalSince1970))" }
}

func alertOccurrences(_ rule: AlertRule, station: WidgetStation,
                      position: (lat: Double, lon: Double),
                      from: Date, to: Date, threshold: Double) -> [AlertOccurrence]
```

Every trigger reads a producer that exists today:

| Trigger | Source |
|---|---|
| `.slackWindowOpens` | Stable UTC-day events for harmonic currents, and the station's own events for subordinates and online windows, feed SlackwaterKit's `currentWindows` with ten-minute speed samples over the span ±6 h. One occurrence is produced at each run's opening, including a same-direction lull. An uncovered true slack remains an occurrence with `noWindow`. |
| `.slack` | `DerivedSlackStation.slacks(from:to:)` |
| `.currentPeak` | `events()` filtered to `.maxFlood` or `.maxEbb` |
| `.tideExtreme` | `TidePredicting.extremes()` filtered by kind. `ofDay`: the query reaches a day past either end and keeps the lowest low (highest high) of each station-local calendar day, so a mixed tide's lower low is judged against its whole day, not the range |
| `.tideCrossing` | `TidePredicting.heights(step: 600)`, linearly interpolated at each crossing of `heightM` in the rule's direction |
| `.eclipse` | `visibleEclipses(from:to:observer:)`, at `WindowEclipse.start` |

Every alert instant is floored to the displayed minute, which also identifies the occurrence in its `key`.

`sun` keeps an occurrence when its `event` falls inside a span of that window at the station's
position: `sunWindowSpans` (`SunWindows.swift`), which the Sun sheet's rows read too. Daylight is
sunrise to sunset; golden hour is the Sun's centre between the horizon and +6°, morning and
evening; blue hour is −4° to −8°. A night the Sun spends inside a band is one span across
midnight, and a polar day with no edge has no span, so it reads as never. Rules stored before
the field have `daylightOnly`, which decodes as daylight when true and any time when false. Any-time
and daylight rules still write `daylightOnly` so an older build reads them; a golden- or blue-hour
rule leaves it out, so that build cannot decode the rule and keeps it byte-for-byte (§3) rather
than firing it at any hour and saving it that way.

`once` filters the result to the occurrence nearest the stored minute, within six hours
(`alertOnceReach`, §3): at most one, and none at all if nothing lies within six hours, in which case
the rule quietly finds nothing until §6 removes it.

A window's opening depends on `slackThresholdKn`, which describes the user's boat, so changing the
threshold changes every `.slackWindowOpens` occurrence (§6).

## 5. Delivery

| Mechanism | What feeds it | Horizon | Tier |
|---|---|---|---|
| EventKit, one calendar per station | station subscriptions | 90 days | Premium |
| One-shot local notification | rules | 14 days, soonest 64 | Premium |
| Scheduled Live Activity, its start alert replacing the notification | rules | soonest few with a lead of 30 min or less | Premium |

Every delivered item opens the station at the event: `shareURL(forStationID:at:tz:)` with the
event instant, falling back to `deepLink(forStationID:)` for a station with no published slug.

### 5.1 Station calendars

A subscription, not a rule. Turning a station on in Settings (§7.4) publishes that station's
planning events for the next 90 days into a calendar of its own.

```swift
struct StationCalendar: Codable, Equatable {
    var stationID: String
    var calendarID: String       // EKCalendar.calendarIdentifier
}
```

Stored under `slackwater.stationCalendars` in the App Group suite.

**What lands in it**, resolved through the same `alertOccurrences` with a fixed trigger list per
station kind, `lead: 0` and no sun window:

| Station kind | Events |
|---|---|
| Tide | every high and every low, plus lunar eclipse first contact |
| Current, or a fitted current gate | each slack window, one event spanning open to close at the user's comfort speed, plus first contact; with the comfort current Off, each slack at its instant |
| Derived gate | each slack, plus first contact |
| Online gate | not offered (§8) |

Around 350 events per station over 90 days either way. Eclipses come twice a year and earn their
row. Each slack no run covers is written as a zero-length "Slack" event, the same as a notification
would say: the gate is shut, and a gap in the calendar would read as no data.

**Titles carry no place**, because the calendar is named for the place: "High tide 3.1 m",
"Slack window", "Low tide", "Lunar eclipse". A notification's title still leads with the station
(§5.2). The notes carry the time in the station's zone plus the span, threshold or height where it
matters, and the event's URL opens the app at that moment.

**Access** is full access (`requestFullAccessToEvents`), requested the first time a station is
turned on. Write-only access is authorized only "to save new items" (`EKTypes.h`): it cannot read
back or remove what it wrote, so a comfort-speed change would strand the old windows in someone's
calendar.

**Finding the calendar.** By stored identifier first. Failing that, a same-titled calendar in one
of the sources it would create in is adopted only when it already holds one of this app's own
future events for that station (`owns`); a title match alone is never adopted, because station
names collide. The title match matters because the calendar syncs: without it a second device
turning the same station on creates a duplicate calendar with the same name and the user sees every
event twice. The title carries the series: "*Name* Tides", "*Name* Currents · Slackwater" for current windows, or "*Name* Currents" for a derived gate (`stationCalendarTitle`). Current windows use a separate calendar and a separately stored identifier from the older app's "*Name* Currents" calendar, so devices on different app versions do not rewrite each other's plans. Both calendars can be visible during the rollout; the newer calendar can also become stale during a rollback while an older build continues syncing its own calendar; the older calendar is kept for older devices and remains until the subscription is turned off, even after the rollout. Its future events can reflect the older definition and remain visible until they pass or an older device refreshes them. Turning the subscription off on an updated device counts and removes both known calendars; an unavailable calendar identifier is retained for cleanup when it appears. If an older build removes the subscription, the updated build removes its orphaned window calendar when access and the calendar are available. If the user turns it off while access is revoked, the app leaves its calendars alone and remembers their identifiers for a later resubscription. If there are no events in the forecast, the subscription stays on and the app waits to create its calendar until an event exists; this lets another device identify and adopt it. The comfort speed syncs through iCloud with the units, so devices on one account
write the same slack windows when they use the same prediction rules. Two devices that do not share settings, and are set to *different* comfort
speeds, can likewise rewrite each other's slack windows on every foreground. That is a setting describing one
boat, and the events are otherwise identical on both devices.

**Creating it.** Google and Exchange accounts refuse new calendars, so the source falls back from
the default for new events to iCloud to the device. If all three refuse, the toggle reports it and
stays off rather than silently doing nothing.

**Keeping it.** An event is identified by its content: a stored event is a planned one when their
titles and alarm offsets agree and their start and end are each within 90 seconds, so an event
written by an older build with a different alarm is replaced. A reschedule fetches the
calendar's events from now forward, removes those the plan no longer contains, and adds the
missing ones, so an event already under way is left alone and two triggers that produce the same
event produce one entry.

When two subscribed tide gauges merge, the app keeps one calendar, preferring the surviving
gauge’s calendar. It removes future station-linked events from the other calendar on the
next authorized refresh. The calendar itself and unrelated events stay in place.

**Turning it off** deletes that station's calendar, and with it the events, through one
confirmation naming the station and the number of events that will disappear; nothing synced
vanishes off the user's Mac without them having read that sentence. If Calendar access has since
been revoked, the toggle drops the subscription without the confirmation and says the calendar
itself cannot be removed from here: delete it by hand in Calendar.

**A lapsed Premium keeps its calendars** — they stay subscribed, keep publishing, and can still be turned off — but turning a station on opens the Premium sheet and changes nothing. Without Premium the toggles read off and do the same.

**A free day's calendars stop when it ends.** A station turned on during a free day ([premium](premium.md#free-day)) is marked as the free day's (`StationCalendar.freeDay`). Once the day ends, the next reschedule removes the events Slackwater wrote to both known calendars and stops publishing them; the calendar and the subscription stay, and the row in Settings' Calendars list reads "Stopped — needs Premium", which opens the Premium sheet. Buying Premium clears the marks, so the calendar fills again on the next run and keeps publishing through any later lapse. Calendar events cannot expire on their own, so the removal waits for the first run after the end; what the free day wrote reaches at most 90 days ahead.

A saved CHS current fit from the immediately preceding phase convention remains usable: its stored phases are preserved for older paired devices and translated when read. A newly refitted model uses the new recipe and requires the paired device to update before it can read that model. An unrecognized or otherwise incompatible CHS current model is an explicit invalidation, rather than a temporary missing prediction. The app records the affected place when rejecting its stored model. A place that remains fitted keeps the unusable file until a replacement lands, preserving its queued refit across launches; a fitted-to-online transition removes its file and chunk cache. Once Calendar grants full access, the app removes only that place's future generated events, identified by its own station URLs. It leaves events already underway, personal events without those URLs, and the subscription itself in place. A durable pending set survives model deletion and denied Calendar access; an EventKit failure keeps the entry for retry. A missing legacy calendar has its own deferred cleanup so the new calendar can recover, and unsubscribing after removal cancels pending invalidation for that station. If access is revoked while invalidation is pending, known calendar identifiers and that cleanup are retained for when access returns. A missing online window alone never invalidates a calendar.

### 5.2 Notifications

- Interruption level `.active`. `.timeSensitive` needs the time-sensitive entitlement, which
  means regenerating the Manual-signed Release profiles.
- An interval trigger on the occurrence's absolute fire time, so it stays right when the phone
  changes time zone.
- Request identifier `alert.<key>`. Reschedule replaces pending `alert.*` requests with the
  soonest 64 across all rules, retaining an immediate request already handed to iOS. iOS holds only the soonest 64 pending requests per app, so 64 is
  the platform's ceiling, not a tuning value. A saved or changed rule whose reminder time has
  passed can send once while its event is ahead. The app records the edit and the accepted
  occurrence locally, and drops the record for a pending request it cancels. Rules from older
  builds without an edit record do not produce a second overdue notification on upgrade.
- Title "Race Passage - Slack window": the place, then the event in as few words as it takes.
  Body "14:32–15:10, under 0.5 kn · in 30 min", in the station's time zone. An immediate
  reminder omits the lead, since the remaining time is shorter. With `noWindow`:
  "Race Passage - Slack", "14:32, no window under 0.5 kn". With the comfort current Off every
  occurrence is `noWindow` and the body is the time alone.
- Never provisional: provisional delivery does not reach the Lock Screen.
- One notification per thing the user perceives: two rules agreeing on station, trigger, moment
  and fire time deliver once — a `once` rule and its repeating twin are separate rules (§3) and
  nothing stops a user holding both for the same moment. The same moment at two different leads
  stays two reminders. The `once` rule keeps the delivery, since it has no other occurrence to
  show on the Alerts screen (§7.5).

### 5.3 Live Activities

The last half hour before an occurrence, and a slack
window while it is open, live in the Dynamic Island and on the Lock Screen so the boater is not
reopening the app at the dock.

**One scheduled thing, not two.** iOS 26's
`Activity.request(attributes:content:pushType:style:alertConfiguration:start:)` schedules a Live
Activity for a date and the system starts it then, app in the background. A scheduled start
must carry an `alertConfiguration`, and that alert is the notification: it fires at `fire` with
the §5.2 title and body, less the lead's "in 30 min", because the same line stays on the face
past the event. The occurrence that gets an activity is dropped from the notification
writer, so nothing buzzes twice. Not an alarm: AlarmKit's countdown is templated, breaks through
Silent and Focus, and is where App Review looks, so it stays the opt-in transit alarm under
Next (§12).

**Budget.** Scheduled activities count toward the system's handful of simultaneous Live
Activities, shared with every other app. The plan takes the soonest N of its notification
occurrences, in the writer's order, where N is whatever the system accepts: the writer requests
in order and stops at the first `ActivityAuthorizationError`, and every occurrence it could not
place stays an ordinary notification. N is never hard-coded. A `once` rule, a repeating rule,
any trigger: whichever is soonest. No new UI decides this.

**Only the last half hour.** An activity starts at `fire` and iOS ends it at eight hours, so an
occurrence gets one only when its rule's lead is 30 minutes or less; a longer lead stays a plain
notification. An occurrence whose `fire` is already behind and whose event is ahead (set inside
its lead) is requested without a start and without an alert: it appears at once, and the person
who just saved it is looking at the app.

**Static content, system timers.** The app has no background execution (§6), so the content
state is fixed when the activity is scheduled and nothing updates it. Everything that moves is a
timer the system draws: `Text(timerInterval:)` down to `event`, then across `event…end`.
`ActivityContent.staleDate` is `event`; the widget reads `context.isStale` to turn one scheduled
start into two faces:

| | Counting down | Stale, after `event` |
|---|---|---|
| Island compact | tide or current glyph · timer to the event | glyph · timer to `end` ("open 38m"), or the event's time in the station's zone when there is no `end` |
| Island expanded, Lock Screen | "Race Passage · Slack window" · timer · a six-hour slice of the curve with the window shaded and the moment marked (`AlertCurveView`, absent on a derived gate) · "14:32–15:10, under 0.5 kn" | "Open" · timer to close · the same slice and line |
| Minimal | glyph | glyph |

The attributes carry the slice as 37 samples at ten minutes, three hours either side of the
event, in the engine's units; the face scales to the slice's own range, so a flat current reads
as a flat line, and a window longer than three hours is clamped to the slice's right edge. The
Lock Screen face draws on the app's canvas color with white foreground.

A tide extreme, a peak and a derived slack have no `end`: the stale face names the moment and
the height, and the activity is ended on the next run. `noWindow` never shows "Open". The tap
opens the station at the event through the same URL every delivery carries.

The attributes carry the notification's own title and body line, so the Island and the banner
never disagree and the widget never links the rule types (its target does not link Almanac,
which `AlertRule` needs through `SunWindow`), plus the facts the timers draw from: `event`,
`end`, `noWindow`, `heightM`, the units, the station's time zone for the stale face, the station
kind for the glyph, the rule id and the occurrence key for the sweep, and the URL.

A run from the background (a fit finishing, a tier change) may find the system refusing to
schedule; the sweep has already ended that run's pending activities, and every candidate is
delivered as a notification until the next foreground run places them again.

**Ending.** Nothing ends an activity on time while the app is closed. Past its window it sits on
the Lock Screen with a stopped timer until the user swipes it, the app next foregrounds and the
run ends it, or iOS ends it at eight hours. For a window under two hours that is acceptable and
documented here rather than worked around. A run ends every activity of ours that is
scheduled but not started, or whose window has closed, before requesting the plan's; a rule
removed takes its activity with it.

The watch Smart Stack would come with `.supplementalActivityFamilies([.small])` and is not
built.

## 6. Scheduling

```swift
struct DeliveryPlan: Equatable {
    var calendar: [AlertOccurrence]        // from station subscriptions
    var notifications: [AlertOccurrence]   // from rules, the soonest 64
    var liveActivities: [AlertOccurrence]  // candidates: the short-lead subset of `notifications` (§5.3)
    var overflow: [AlertOccurrence]        // eligible notifications past the 64th, in order
}

func deliveryPlan(rules: [AlertRule], occurrences: [AlertOccurrence],
                  calendarOccurrences: [AlertOccurrence], now: Date, premium: Bool,
                  premiumEnds: Date? = nil, immediateEligible: Set<String>? = nil) -> DeliveryPlan

@MainActor final class AlertScheduler {
    nonisolated static func requestReschedule()
}
```

`deliveryPlan` is pure. A reschedule loads rules and subscriptions, resolves stations through
`WidgetStationLoader.loadRecord(id:at:)` at the pass's `now`, builds rule and subscription occurrences from now out to the
90-day calendar horizon off the main thread (`resolveAlerts`), plans — the 14-day notification cut
happens inside `deliveryPlan` — and hands the plan to thin writers. The notification writer considers overflow after skipped or placed entries and caps accepted requests at 64. Immediate reminders are limited to one occurrence per rule edit. Besides its own triggers, a
reschedule also rides the widget-reload hook: the comfort speed slider settling, a CHS fit
finishing and the entitlement changing all call `WidgetReload.trigger()`, which the app wires to
`requestReschedule()`.

**Plan rules**

- Calendar: every subscribed station's events still ahead and within 90 days, whatever the tier. The tier gates turning a station on (§7.4), not what an existing subscription publishes, except a calendar turned on during a free day: without Premium it publishes nothing and its future events are removed (§5.1).
- Notifications, when Premium: rules with `fire` ahead and within 14 days, soonest 64. A rule set
  inside its own lead — 15 minutes before a low with the 30-minute lead — has its reminder time
  behind it and its moment ahead: `fire` is moved to now, so it is delivered now rather than
  never. The sheet says so in the When section: "The reminder time has passed; the countdown
  starts now" for a lead of 30 minutes or less, "The reminder time has passed" for a longer one.
- Live Activities: the candidates are the notification occurrences with a lead of 30 minutes or
  less, in fire order (§5.3). The writer places as many as the system takes; an activity it kept
  from the last run counts as placed and is never re-requested. The notification writer then gets
  `plannedNotifications`: the eligible list with the placed occurrences removed and cut to 64
  again, so an activity never costs a notification slot — the 65th-eligible occurrence moves up
  from `overflow`. One the writer cannot place stays a notification. Both writers filter by the
  clock at write time, not the pass start, so a slow resolve never requests an activity whose
  event has passed; an overdue notification is sent only for a qualifying saved edit. The notification writer measures each
  interval on the app clock, which a test launch can pin or shift; the Live Activity writer uses
  the real clock, because the dates it hands ActivityKit are absolute and read on that one.
- Not Premium: no notifications, so the writer clears them. Rules and calendars stay; entitlement
  returning restores delivery on the next run.
- During a free day: no notification is planned to fire at or after the day's end, and no Live Activity is a candidate unless its event falls before the end, so nothing iOS delivers with the app closed outlasts the free day. When the app next runs after the end, `isPremium` is false and the rule above clears what is left.
- Once rules are removed when their stored instant is past and no resolved event remains ahead; a selected comfort window keeps its rule until the window closes so its Live Activity can continue. An older one-time current rule is marked for review when a comfort window is on, because its original selected event cannot be reconstructed reliably. A Live Activity already counting down or showing an open window is allowed to finish before that review is applied. When Premium and notifications are active, the app notifies the user that the alert needs review; if permission or Premium is unavailable, it retries on a later scheduling pass while the rule remains available. With the setting Off, it only fires if a true slack falls within two minutes of its saved minute; an ambiguous selection waits until six hours after that minute and then expires. Future ambiguous selections stay visible for review until edited, removed, or six hours after their selected moment. The review sheet starts with the alert On; the user can switch it Off before saving. A one-time alert saved for a comfort window waits while the setting is Off instead of moving to a different slack, and any running window activity ends; it can resume if the setting is restored within six hours of its selected moment. An alert saved while the setting is Off follows true slacks while Off; if the setting is turned on before its moment, the alert is held and resumes if Off is restored; at its moment it is marked for review instead of moving to a different window opening. Older builds preserve new one-time window rules and marked rules as unreadable triggers; they cannot show, delete, or deliver them until the app is updated again, and remove their pending notifications and running activities.

**Runs on:** the scene becoming active; a rule added, edited, toggled or removed; a station
calendar turned on or off; the slack threshold changing; `PremiumStore.isPremium` changing; a CHS
model finishing its fit. One run at a time; a request during a run queues one follow-up.

**No background execution.** An app the user does not open is not launched for background
refresh either, so `BGAppRefreshTask` would miss exactly the user a top-up is for. The calendar
holds 90 days regardless. Notifications hold for 14 days past the last time the app was opened,
and the Alerts screen shows each rule's "Scheduled through" date, so the horizon is visible
rather than a silent stop.

**Rule states** (Alerts screen), in the order they are tested: Set the height again · Review or delete this alert · Off · Waiting for station data (a
CHS station not yet fitted) · Notifications are Premium (rendered as a `PremiumRequirement` link)
· Notifications are off in Settings · Your slack window is off · Review or delete this alert · No slack in available predictions (a current alert with the window Off and no true slack in the available series) · Nothing coming up · Scheduled through *date*.

**A rule's station replaced by another record** (`Resources/station-successors.json`, list.md
§9.3) moves to the new record at launch. A tide-height rule's height is measured from a chart
datum, and the new record's can sit elsewhere on the same water, so the height moves by the
datum shift the generator measured between the two records' mean sea level. Where no shift
could be measured — a CHS port, a subordinate, a record without MSL — the rule is switched off
and reads "Set the height again: this place now measures from a different chart datum." until
it is saved from the sheet again. A high- or low-tide rule has no height and just moves.

## 7. Entry points

Every rule is made in one place: the alert sheet (§7.2), opened from the alert line under the
strip (§7.1) or from the Alerts screen (§7.5). The line is what makes alerts findable — it is on
screen on every detail, on the first visit — and the sheet is where every way of describing an
alert ends up: a pressed moment, the centerline's own offer, or a sentence (§7.3).

### 7.1 The alert line

One line of caption text, centred, directly under the strip and above the summary tiles: drawn
by the scaffold between the strip card and its `links` slot, where `ChsDownloadNotice` leads on a
CHS station while its download runs. On a CHS tide station `alertOffer` is nil exactly while it
is still a preview (§8), so the notice has the space while there is nothing to alert on and the
line takes it the moment the station can alert. A CHS current gate on a provisional model can
alert (§8), so there the notice and the line both show. An online gate has neither, but its
row still exists. It carries the end-of-prediction notice at a confirmed online cutoff and shows download progress or status at a temporary edge, including a downloaded tide preview. See [scrubber §12.6](scrubber.md#126-confidence-fog-and-the-end-of-prediction).

The line lives in `ScrubDetailScaffold`, not in the detail views, so the four phone details draw
it from one place. The scaffold also resolves the moments the station's rules are for inside the
loaded window and the strip marks each with a line and a bell (docs/scrubber.md §12.5), so a set
alert is visible while scrubbing and a return from its Live Activity lands under its marker.

| State | Reads | Tap |
|---|---|---|
| Rest | "Set an alert" — `bell`, `SN.foam` at 62 % | Opens the sheet on the centerline's offer, bound to its next occurrence, with the sentence field focused |
| Pressed | "Set alert for low tide · Sat 14:32" — the resolved trigger's `alertEventName` and the parked moment in the station's zone | Opens the sheet on that moment |
| Set | "Alert set · low tide · Sat 14:32", or "Alert set · every low tide" for a repeating rule — `bell.fill` in `SN.leaf` | Opens the sheet on the existing rule, whose Delete Alert removes it |
| End | "🌫️ Slackwater can't predict beyond this point", while the selection sits at the end of the source's prediction, which only an online gate and a Canadian tide preview have (docs/scrubber.md §12.6) | Nothing; the row is a notice, and a press or the VoiceOver action resolved onto the end parks no moment |

Pressed is the strip's own state: a long press parks a moment and the line names it until the
strip moves off that moment, by scrub, fling, return-to-now or a shared link, when it drops back to
rest. While it holds, the strip's reading line runs on down through the time and day rows and
into the line itself, so the parked moment and its name read as one thing. Set wins over the
other two whenever a rule already exists for the centerline's offer: a `once` rule on that
minute, then at rest the soonest `once` rule still ahead (a Rest tap binds to the offer's next
occurrence, not the centerline's minute), then a repeating rule for its trigger —
`alertLineRule`, in that order — so a rule can be found again from the place that made it. Without Premium the line reads the same and the sheet's Save
does the upselling (§7.2); a rule left by a lapsed subscription still reads
Set.

A quiet line, not a button: no fill, no stroke, caption weight, a 44 pt tap target. It is the only
chrome under the strip that invites an action, and it is there to be found on the second visit
rather than seen on the first.

#### The long press

A `UILongPressGestureRecognizer` alongside the tap recognizer on the scroll view, with `tap.require(toFail: press)` so a press held and then lifted does not also scrub. The strip carries the press, and VoiceOver's "Set an alert" action, only while the scaffold has an `alertOffer`: an online gate and a CHS tide preview have neither, and a preview gains both when its model lands. A failure requirement cannot be withdrawn, so the strip replaces its tap recognizer whenever the press comes or goes. There is no `DragGesture` anywhere near the strip — the scrub is `UIScrollView`'s own pan, which never starts from a stationary touch — so the press needs nothing taken away from it.

On recognition: stop the intro slide, cancel any fling or magnet ride, take a haptic, **park the
pressed moment on the centerline**, and say so. Parking it is what keeps the rest simple. The
centerline is where every detail view already reads its offer from, so the line's subject is
computed by code that exists and nothing but "the strip was pressed" has to cross from UIKit into
SwiftUI — an `onLongPress()` closure alongside `openWeekPicker`, which exists because the strip is
three views deep in every detail and the layers between have nothing to say. The jump is
instant rather than the tap's animated magnet ride: a press names one moment, and a line changing
under a sliding strip would have to wait for it to land before it could say what it was about.

A press opens nothing. It turns the line to Pressed, and the line's tap opens the sheet. A press
landed by accident costs a glance, not a dismissal.

What a press resolves to, from where it landed:

| Where | Resolves to |
|---|---|
| Within `Timeline.magnetPts` (4.5 pt, 15 minutes) of a stop (`snapTimes`, without sunrise and sunset while Settings hides their marks) | that event |
| Within ±1 s of a `WindowEclipse.contacts` moment | `.eclipse` |
| Anywhere else in the plot or time row | that instant, and what the curve reads there |
| The day row | nothing — that row belongs to the week picker's tap |

At an arbitrary instant on the tide curve, a press offers a `.tideCrossing` at the displayed height with `rising` from the curve's direction. The alert line reacts as soon as the strip recognizes the press.

### 7.2 The alert sheet

One `AlertSheet` makes and edits rules. It is a `.sheet` at the medium detent on a phone, where it
reads as a card over the strip, and at the large detent in a regular-width layout, where a medium
form sheet would cut the Form off above On and Delete. It holds a draft `AlertRule`, and every
control edits that draft:

- **The sentence field**, at the top, when the parser is available (§7.3). Placeholder "Tell me
  when…", with the keyboard's own dictation button for voice. Focused when the sheet opens from
  the line's Rest state; present but empty when it opens on a pressed moment or an existing rule,
  because the draft already says what the alert is. A sentence that parses replaces the draft
  below it, and the field keeps the words until the sheet closes so the user can see what the
  app made of them.
- **The summary**, `alertRuleSummary`: "Hope Bay - Low tide". No date: the moment a `once` rule
  watches is the line's to name (§7.1) and the Alerts screen's (§7.5), and the bound minute is
  not always the event's own (§3). A sentence the words or the window rule out leaves the summary
  and the draft as they were, and a line under the field says why: "Slackwater can't alert on that
  here yet", "Nothing in the next 14 days", "Nothing that day", or "Couldn't read that. Try other
  words." (§7.3).
- **Repeat**, written the way a calendar event writes it: a menu reading "Does not repeat" or the
  trigger's `alertEveryLabel` — "Every low tide", "Every slack window", "Every time it falls past
  3.3 ft". Choosing the latter clears `once`; choosing "Does not repeat" binds the rule to the
  moment the sheet opened on, or for a sentence to the first occurrence it described. A rule
  opened from the Alerts screen that already repeats offers only "Every …": there is no moment
  left to bind back to, and the Alerts screen has no strip to pick one from.
- **Remind me**: at the time, 15 min, 30 min, 1 h, 3 h, 1 day. A new rule starts at 30 min.
- **Sun**: Any time, In daylight, Golden hour, Blue hour. "Low tide at golden hour" is a low that
  falls inside the morning or evening golden hour.
- **On**, and **Delete**, for an existing rule.
- **Save.** Without Premium it opens the Premium sheet and nothing is written.
  Notification permission is requested on the first save, never at launch, and after the rule is
  written and the sheet closed, so the prompt holds nothing up; a denial still saves the rule,
  and the Alerts screen says why it is quiet.

Reading is free here. A free user types "next lower low in daylight", sees "Hope Bay - Lower low tide"
with "Does not repeat", and is asked to support the app only when they ask to be told.

**A moment already past cannot be saved.** The strip shows 48 hours back and a press can land
there; a `once` rule bound there would be dropped by the reschedule its save triggers (§6). The
sheet says "This moment has passed" under When and disables Save. The Rest tap never meets this:
it binds to the offer's next occurrence after now, or opens a repeating draft when the
notification horizon holds none. A one-time current-window alert can still be edited after the pressed moment if its selected opening is in the future and within the selection horizon. The sheet resolves it off the main thread, disables Save while checking, and says when the opening has passed or cannot be resolved. If station data is missing, the sheet allows Save and says it is waiting for station data; the scheduler retains a one-time rule until six hours after its selected moment while it waits. Repeating rules remain available.

### 7.3 The sentence

The field is parsed on the device by the Foundation Models framework. The model is a parser, not
a predictor: it turns words into the same `AlertRule` a press makes, and the engine finds the
occurrence. It never does arithmetic, never sees a date, and never answers a question itself.

```swift
@Generable enum AlertRelativeDay { case today, tomorrow, daysAhead(Int) }
@Generable enum TideSentenceTrigger { case lowTide, highTide, lowerLow, higherHigh, lunarEclipse, risesPast(height: Double), fallsPast(height: Double) }
@Generable enum CurrentSentenceTrigger { case slackWindow, maxFlood, maxEbb, lunarEclipse }
@Generable enum DerivedSentenceTrigger { case slack, lunarEclipse }

@Generable struct TideSentenceDraft {   // and Current…, Derived…, with their own trigger enum
    var trigger: TideSentenceTrigger
    var repeats: Bool                 // "every" / "whenever" against "the next" / "tomorrow's"
    var sun: SunSentenceWindow?       // daylight, goldenHour, blueHour; nil is any time
    var leadMinutes: Int?             // "an hour before"; nil keeps the sheet's 30
    var day: AlertRelativeDay?        // nil means the first occurrence from now
}

enum AlertSentenceOutcome { case rule(AlertRule, boundMoment: Date?), nothingAhead(namedDay: Bool), notOffered, failed }
```

`alertSentenceParse` runs the model and hands back the engine's trigger; `alertSentenceOutcome`
turns that into a rule with the occurrence finder as a parameter, so the mapping is tested
without a model.

- **One `Trigger` enum per station kind**, so the model cannot propose what the station cannot
  do. A tide station's cases are low tide, high tide, rises past a height, falls past a height,
  and lunar eclipse; a current station's are slack window, max flood, max ebb and eclipse; a
  derived gate's are slack and eclipse. A height is a number in the user's units; Swift converts
  it with `displayedHeightM`, the same rounding a press gets.
- **`RelativeDay`, never a `Date`.** The model is weak at dates and knows nothing of the
  station's zone. Swift resolves the day through `Calendar` with the station's `timeZone`,
  then searches `alertOccurrences` across that day — 23, 24 or 25 hours long, and today starts
  now — or, with no day named, from now across the notification horizon (§6), for the first
  occurrence, and that minute becomes `once`. A day count from the model is clamped to 0…14. A
  singular sentence with nothing in its window reads "Nothing in the next 14 days", or "Nothing
  that day" when a day was named (`nothingAhead(namedDay:)`), and the draft is left as it was. A repeating sentence still
  binds that moment, so the Repeat menu offers both choices. A lead in the sentence lands on the
  nearest of the sheet's six.
- **Instructions are a fixed paragraph per station kind**: what the place is, what each trigger
  means in a boater's words, the user's units, and which words mean once and which mean every.
  One `LanguageModelSession` per parse, no transcript carried between parses — five parses on one
  session overflow the on-device 4K-token window — decoded greedily, so the same words make the
  same draft and the tests that run the model can hold it to that.
- **The model never refuses.** Asked for wind at a tide station it answers "low tide"; an
  "unsupported" field or enum case is never chosen (probed 2026-10-10: eleven sentences, three
  runs, as a free-text field and as a trigger case). So a short word list in Swift
  (`alertSentenceOutOfScope`) catches the obvious asks — wind, weather, slack at a tide station,
  a tide height at a current station — before the model is called, and the sheet says
  "Slackwater can't alert on that here yet". The list never holds a word that can sit inside an
  in-scope ask: "sunset" is a daylight word, "flood" names the slack before it, and a place name
  is ignored. For everything else the guard is that every parse is shown before it is saved.
- **Availability.** `SystemLanguageModel.default.availability` is read once when the sheet
  opens, so the field never vanishes mid-sentence. `.available` is not a promise the model can
  answer — GitHub's macOS runners read available and throw on every request — so a parse that
  throws reads "Couldn't read that. Try other words." and keeps the draft, and the tests that run
  the model skip there rather than fail.
  Anything but `.available` — a phone without Apple Intelligence, a device language it does not
  support, the model still downloading — hides the field, and the sheet works as it does for a
  press: the Rest tap opens it on the centerline's offer, which on an unscrubbed tide strip is the
  next low. The line's copy never mentions the field. The App Store cannot require Apple
  Intelligence, so this is the shipped experience for every phone before the iPhone 15 Pro, not a
  degraded one.
- **Nothing leaves the phone, and nothing is kept.** The words are discarded with the sheet. There
  is no log of what people asked (§14); learning what the triggers lack is a Next item (§12).
- **Every parse is shown before it is saved.** The draft is the summary, the repeat menu and the
  toggles, and the user reads it the way they would read a rule they pressed for. A model that
  misreads "slack before the flood" as "slack window" is corrected by the user in the same sheet,
  not trusted.

Two deliberate omissions. The `Speech` framework is not used: the keyboard's dictation key is
voice input with no microphone or speech-recognition usage string and no privacy review. And the
station is never parsed from the sentence: the sheet belongs to a detail view, so the place is the
one on screen. "At Race Passage" from Hope Bay's sheet is a tide alert at Hope Bay, read back as
such before Save.

### 7.4 Settings → Slackwater Premium → Calendars

The row after Alerts in Settings' Premium card, `NavigationLink` to "Favourites calendars": a list of the
user's favorite stations, plus any still-subscribed station that is not a favorite (turned on from a
detail page, or un-favorited since: the subscription outlives the favorite), with a toggle each — the
same row idiom the Alerts row uses. The hint to add a favorite shows only when the list is empty.
The section's own line says what is on: "Friday Harbor", "3 stations", or a hint when none is.

- A station this device cannot predict offline, such as an online gate (§8) or a Canadian port
  still on its online preview, reads "Needs a download before it can publish" and cannot be turned
  on. One already on can still be turned off: removing its calendar needs no predictions.
- Without Premium, turning a station on opens the Premium sheet and nothing changes; turning one off works at any tier (§5.1).
- Denied calendar access leaves the toggles off and says so, with a link to Settings.

A detail page's Add to Calendar (detail §8.6) opens the same list in a sheet titled "Add to
Calendar", with the place being viewed first, whether or not it is a favorite. Its toggle, the
Premium sheet, and the access and failure messages are the ones above. An online gate's detail
does not offer it.

### 7.5 Alerts screen

A Settings row, "Alerts", lists rules by station with their state (§6). Tap opens the alert
sheet (§7.2) on that rule; swipe deletes. A free user who has never subscribed has none to list; rules left by a lapsed
subscription stay, read "Notifications are Premium", and deliver again the moment the entitlement returns.

## 8. Station coverage

| Station kind | `WidgetStationLoader` | Triggers | Calendar |
|---|---|---|---|
| NOAA or TICON tide, harmonic or subordinate | `.tide` | `.tideExtreme`, `.tideCrossing`, `.eclipse` | yes |
| CHS tide station | `.tide` once fitted | same; waiting until fitted | once fitted |
| NOAA current, harmonic or subordinate | `.current` | `.slackWindowOpens`, `.currentPeak`, `.eclipse` | yes |
| CHS current gate, fittable | `.current` once fitted | same | once fitted |
| CHS derived gate | `.derived` once its reference port is fitted | `.slack`, `.eclipse` | once fitted |
| CHS current gate, online | nil | none | no |

Online gates predict only from a network fetch ([chs-data-model](chs-data-model.md)) and the loader returns nil for them, so nothing could be scheduled offline. Their strip has no long press and no VoiceOver "Set an alert" action, the alert line is absent, and their Settings row is unavailable, rather than offering an alert that never fires.

## 9. Technical shape

**Files**

- `Slackwater/AlertRule.swift` — `AlertRule`, `AlertTrigger`, the store, event names
- `Slackwater/AlertStationCalendar.swift` — `StationCalendar`, its store, the per-kind trigger list
- `Slackwater/AlertOccurrences.swift` — `alertOccurrences`, the crossing search, the sun-window filter
- `Slackwater/AlertPlan.swift` — `deliveryPlan`, copy, calendar event identity
- `Slackwater/AlertScheduler.swift`, `Slackwater/AlertCalendar.swift`, `Slackwater/AlertNotifications.swift` — the run and its writers
- `Slackwater/AlertLiveActivities.swift` — the sweep decision and the activity writer
- `Slackwater/AlertLiveActivityAttributes.swift` — the attributes and the face, compiled into the app and the widget
- `Slackwater/AlertOffer.swift` — what a press resolves to, and the draft a new rule starts from
- `Slackwater/AlertLine.swift` — the line under the strip, which rule it reads, its three states,
  and the next occurrence a Rest tap binds to
- `Slackwater/AlertSheet.swift` — the one sheet that makes and edits a rule
- `Slackwater/AlertSentence.swift` — the three drafts and `AlertRelativeDay`, the per-kind
  instructions, availability, the session per parse, the word list, and the pure mapping from a
  draft to an `AlertSentenceOutcome`
- `Slackwater/AlertsView.swift`, `Slackwater/CalendarStationsView.swift` — the lists
- `Slackwater/TimelineScrubber.swift` — the press recognizer and the "Set an alert" action
- `Slackwater/Theme.swift` (`ScrubDetailScaffold`) — the `stripPressed` and `stripAlertAction` closures, nil without an `alertOffer`, the line's place between the strip card and `links`, and the sheet's presentation
- `SlackwaterWidgets/AlertLiveActivity.swift` — the Lock Screen, Island and minimal presentations

Occurrences run in the app, which already links Almanac; the widget extension draws the activity
from its attributes and gains no dependency.

**`Slackwater/Info.plist`**: `NSCalendarsFullAccessUsageDescription`, plus
`NSSupportsLiveActivities`. Neither is an entitlement, so the Manual-signed Release
provisioning profiles stay as they are.

`FoundationModels` is imported by the app target only. The deployment target already carries it,
so there is no `#available` gate, no new entitlement, no usage string and no new package;
availability is a runtime question (§7.3), not a build one.

The engine pin is updated with this change; the Almanac version is unchanged.

## 10. Testing

**Unit** (`SlackwaterTests`, failing test first):

- Occurrences — one case per trigger on the fixtures `SlackWindowTests` and `TideShortcutTests`
  already use. Merged runs yield one occurrence; an uncovered true slack remains a windowless occurrence;
  the first upcoming opening agrees with `SlackWindowShortcutQuery.next` when Siri is not reporting an already-open window; crossings interpolate and respect
  direction; the sun window holds across a DST transition day and keeps only the lows inside the golden hour; an eclipse lands on
  `WindowEclipse.start`; a wider threshold opens a window earlier.
- `once` — one occurrence selected from the pressed minute; the reschedule removes the rule after
  the minute and resolved event have passed. Clearing `once` makes the same rule repeat.
- The plan — lead applied; passed events and fires dropped; the 90-day, 14-day and 64 limits; a
  free plan keeps every subscribed calendar and no notifications. The activity candidates are
  the notification list's short-lead subset in fire order, none without Premium; the sweep ends
  future pending, closed, passed or orphaned activities and keeps activities whose scheduled start has arrived while their rule and window remain current; the face
  counts down, opens a window, or names a moment, never "Open" for `noWindow`.
- Station calendars — the trigger list per station kind; a tide station's day holds its highs and
  lows and nothing else; the tier gate on turning a station on; the turn-off's event count.
- Copy — place-first notification titles against place-less calendar titles; bodies per trigger;
  lead only on notifications.
- Calendar identity — an event a second out still matches; a retitled one does not; an event under
  way is never removed.
- The line — what each press resolves to per consumer; Rest, Pressed and Set against a rule set
  that holds a `once` rule, a repeating rule, both, or neither; Set surviving a lapsed Premium.
- The sentence — the mapping from a draft to a rule is pure and tested without a model: each
  trigger case per station kind, a height in feet landing as the displayed metres, `repeats`
  deciding `once`, a relative day resolved across a DST transition in the station's zone, the
  first occurrence found and bound, an empty window reported, a lead rounded to the sheet's
  choices, the word list catching the obvious asks. What a parse does to the sheet
  (`alertSheetApply`) is pure too: a rule replaces the draft under the draft's own id; anything
  else keeps the draft and says why.
- Two tests exercise the on-device model with common trigger, repeat and sun phrases. They
  skip when the simulator cannot use the model or the model cannot answer.

**Phrasings, on a device** with Apple Intelligence: `SlackwaterTests/Fixtures/alert-phrasings.md`
lists the sentences per station kind with the rule each should make, walked by hand before a
release that touches the instructions. The bar is every sentence landing on the right trigger and
repeat choice; lead, day and the sun window may need a tap.

**A drift test** reschedules from two different 10-minute windows and requires the same instants to
within a minute, for every trigger read off a sampled series — the ones whose results could move
with the run's start time. An eclipse is searched from an absolute window rather than the sample
grid, and a derived gate's slack is skipped on a machine whose reference port isn't fitted.

Alerts and Calendars identify their Premium requirement at the top. For free users, this message opens the Premium sheet; supporters see their active tier. Settings' Premium card marks the requirement once, with the sparkles on its heading and the Support Slackwater button, not per row; a free user's refused sky switch answers with the sheet itself. Saved alerts with “Notifications are Premium” provide the same link separately from the edit button. Benefits follow each list, while the empty state explains how to add an alert or calendar.

**UI:** the line reads "Set an alert" on a tide detail and a current detail and is absent on an online gate; a long press turns it to "Set alert for …" with the right event, and its tap opens the sheet on that moment; the Rest tap opens the sheet on the next low; saving turns the line to Set; a free user's Save and calendar toggle each open the Premium sheet; with Premium, Settings' Calendars list turns a station on and asks before turning it off. The fieldless-sheet test launches with the sentence model unavailable and checks the default alert and Save button. The sentence-entry tests run when the simulator can use the model.

**On device**, because none of it is trustworthy in the simulator: a notification fires with the
app killed; two stations' calendars land separately and open the app at the event; a comfort-speed
change rewrites the windows; turning a station off takes its events with it; losing Premium clears
pending notifications and leaves the calendars alone. An activity scheduled, the app force-quit,
starts at `fire` with its alert and no second notification; each face renders in the Island and
on the Lock Screen; the window face flips at the event; a 1-day lead gets a notification and no
activity; the sixth short-lead alert stays a notification.

## 11. Spikes before the Live Activity plan

1. **Scheduled start, on device.** Whether a Live Activity scheduled with `start:` starts after
   the app is force-quit, not merely backgrounded; Apple documents only the background case.
   How many scheduled requests succeed before `ActivityAuthorizationError`, with another app's
   activity running. Whether `isStale` flips the face at `staleDate` with the app closed.
2. **Cost.** Ninety days of occurrences for every subscribed station plus every rule, measured on a
   phone. The bar: reschedule never delays the first frame.

## 12. Release scoping

**Plan 1:** rules, occurrences, the plan, station calendars, the notification writer, the long
press, the Alerts screen, Settings' Calendars list.

**Plan 2:** scheduled Live Activities for the soonest short-lead occurrences (§5.3). Landed.

**Plan 3:** the alert line, the one sheet, and the sentence (§7). Landed in two steps: first the
line and the sheet with the field hidden, which retired the popover and gave every phone the
findable entry; then the sentence, a field and a parser on top of a sheet that already worked.

**Next, same tier:**

- An AlarmKit alarm, opt-in per rule, on current and slack triggers only: it breaks through
  Silent and Focus, which is right for a 05:40 transit and wrong for anything else, and is where
  App Review looks. `AlarmManager.schedule(id:configuration:)` with
  `.alarm(schedule: .fixed(fire), attributes:)`, stopping at `maximumLimitReached`; needs
  `NSAlarmKitUsageDescription`.
- A way to learn what people ask for that the triggers cannot express. The app has no server
  (§14), so this is an opt-in share from the sheet's "can't alert on …" line into the feedback
  channel, never a log. The word list in `alertSentenceOutOfScope` is the first, hand-kept
  signal.
- `.tidePercentile` — "lowest low of the season" — on SlackwaterKit's ranking and the station
  LAT/HAT bounds. Suppressed
  where the constituent set has no Sa/Ssa amplitude.
- "Hey Siri, tell Slackwater to …": an App Intent with a free-text parameter that runs the same
  parser against the nearest station, beside `NextLowTideIntent` in `TideShortcuts.swift`.
- Eclipse stages: a week, a day and an hour before, and at the start.
- `.timeSensitive` notifications, with the entitlement and regenerated profiles.
- A station calendar's own comfort speed, so a calendar stops depending on a device-wide setting.

## 13. Launch blockers

The Premium line is [premium.md](premium.md). Every delivery in this document is Premium, so none
of it ships in a build without the SKUs on sale.

## 14. Out of scope

Server push and webcal feeds — Canadian predictions stay on the device
([chs-data-model §3](chs-data-model.md)). `BGAppRefreshTask` (§6). Wind and weather
conditions. Apple Watch. Rule sync across devices. A widget showing the next alert. A cloud model
behind the sentence for phones without Apple Intelligence: iOS 27's language-model protocol makes
it a small change, but it is a server and a key, and §1 promises neither. Logging what people
type. Parsing a station name out of a sentence.
