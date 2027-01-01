# Slackwater station list — living product specification

Status: normative, living document

This document defines the station list, Slackwater's home surface, as a product and interaction contract. It is the source of truth for reimplementing the list on iOS, Android, and the web. Platform code may use different list, navigation, and storage APIs, but a person should see the same stations in the same order and reach the same detail from each of them.

The current iOS implementation is the reference implementation. Exact iOS values are recorded as reference tokens. Requirements use **must**, recommendations use **should**, and iOS implementation details are labelled as such. One logical unit is one iOS point, one Android dp, or one CSS pixel.

[`detail.md`](detail.md) owns everything after a station opens. [`scrubber.md`](scrubber.md) owns the detail timeline. [`alerts.md`](alerts.md) owns alerts.

Online current downloads from older app versions can contain only the station-axis component. Until a full-vector refresh, the list labels that reading as an approximate axis speed and does not draw a comfort window or slack event from it.

## 1. Scope

The list contract covers:

1. the screen's sections, their order, and when each appears;
2. the location slot and its four permission states;
3. Favorites, Near Me, and Recents, including de-duplication and persistence;
4. the station card shared by the list, search, and map preview;
5. search;
6. the download strip and footer; and
7. navigation from a card, a deep link, or first run into a detail.

The map is a separate surface reached from the list. This document covers only the handoff between the two (§10). The coach-mark tour is a separate surface; §11 covers how first run reaches it from the list.

## 2. Product idea

The list answers "what is the water doing near me, and at the places I care about?" without a tap. Every card carries a live reading, so the list is useful before anything opens.

Three ideas shape it:

- **Nearest first.** Location decides the order of everything that is not a favorite. Without a fix the list still ranks by distance from a stand-in anchor, so a first launch is never empty.
- **One station, one place on screen.** A station appears in at most one group, by a fixed priority. The stored lists stay intact; the de-duplication happens only when the list is drawn.
- **One place per name.** Neighbouring stations that share a name and a series collapse to one entry, so Near Me shows places rather than a cluster of gauges.

## 3. Screen structure

Sections appear top to bottom in this order:

| # | Section | Appears when |
|---|---|---|
| 1 | Station unavailable | A deep link named a station that is no longer published (§9.2) |
| 2 | Download strip | Canadian predictions are downloading or a download offer is open (§8) |
| 3 | My Location slot | Always; one of four states (§4) |
| 4 | Favorites | At least one favorite remains after de-duplication |
| 5 | Near Me | Always: a header row with the series filter, then 4 or 5 cards |
| 6 | Recents | At least one recent remains after de-duplication |
| 7 | Footer | Always: Downloads and Settings rows, the supporter-status row in builds that sell Premium, then the wordmark |

Favorites and Recents have no empty-state copy; their heading simply does not render. The list has no pull-to-refresh and no reordering. Visible cards recalculate their readings and curves immediately when the app becomes active and every 60 seconds while active, preserving scroll position and the selected detail. Online current cards also recheck the cached prediction window for the current day, including while offline.

Section headings are small uppercase monospaced labels in the go colour (`#88B868`). The uppercase is visual only; assistive technology must hear the heading in its written case.

A clearance spacer at the end keeps the last row above the floating action buttons (§10). Its iOS height is the action-button stack (56 + 24 + 16 units) scaled with text size, never less than 96.

### 3.1 Layout by width

At compact width (a phone, or an iPad in Slide Over) the list and the map share one navigation stack and swap in place beneath a floating button bar. The system navigation bar is hidden.

At regular width the list sits in a 320-unit sidebar beside a detail pane. The pane's root is the map or a placeholder reading "Pick a station" / "Tides and currents open here." On the first appearance only, an empty pane with the map off opens the first list item: the nearest hero card if there is a fix, else the first favorite, else the first Near Me card. That automatic opening must not be recorded in Recents.

## 4. Location slot

The slot shows exactly one of four states. It cross-fades (0.25 s ease on iOS) when the state or the fix changes.

| State | Slot content | Near Me heading and count |
|---|---|---|
| Authorized, with a fix | My Location heading row carrying the fix, then one or two hero cards | "Near Me", 4 cards |
| Authorized, no fix yet; or the launch prompt is up | My Location heading row, then a card with a spinner and "Finding your location…", at least 96 units tall | 5 cards |
| Denied or restricted | My Location heading and attention-amber card: title "Location unavailable", action "Go to Settings" opening the app's system settings, or Location Services in System Settings on a Mac | 5 cards |
| Not determined | My Location heading and go-green card: title "Location unavailable", action "Find tides near me" raising the system prompt | 5 cards |

Without a fix the My Location slot says "Showing places near [last-opened place]", or "Showing places near Chesapeake Bay" on a first launch. This names the origin of the displayed distances. The Near Me heading reads "Near Me", except on a launch where nothing has ever been opened, when it names the fallback anchor's region, "Chesapeake Bay". Keep that proper name unchanged in every language.

With a fix, the slot is one heading row and then the hero cards. The fix has no card and no line of its own. The row holds, from the leading edge, a location arrow and the heading "My Location"; at the trailing edge of the same row sits the fix as degrees to three decimals with hemisphere letters ("48.423°N, 123.371°W"), monospaced, at the heading's size and dimmer. The first hero card follows at the spacing any section's first card has from its heading. A coordinate too wide for the row wraps within it rather than truncating, and the row grows.

In the two authorized states the arrow and the heading take the foreground colour, not the go colour of the other section headings (§3). The denied and not-determined headings have no arrow and keep the go colour.

When iOS supplies reduced accuracy, "Approximate location" replaces the precise-looking coordinate. If an authorized location request fails, the slot says "Location unavailable" and names the fallback origin instead of continuing to spin.

A fix counts only while location is authorized. A cached fix is usable when it is no more than 600 seconds old and has a valid accuracy. The reference requests 100 m accuracy and refreshes the fix whenever the list appears and whenever the app returns to the foreground.

### 4.1 Hero cards

With a fix, the slot holds the nearest station of either series. If the nearest station of the other series lies within 20 km of the fix, it appears below the first as a second hero, the two stacked in one row. Heroes ignore the series filter, show their distance from the fix, and are each replaced by the person's chosen namesake (§5.3) when one exists. Hero cards have no swipe actions.

## 5. Groups

### 5.1 Ranking anchor and distance

Near Me, search, and the map's opening camera rank by distance from one anchor, chosen in this order:

1. the authorized fix;
2. the station opened most recently (the first Recent that still resolves); then
3. the first-run anchor, Annapolis on Chesapeake Bay (38.9750, −76.4550), where bundled NOAA tides and currents work on first launch.

Distance is the haversine great-circle distance with a mean Earth radius of 6371.0088 km. Equal distances keep catalog order: name alphabetically, then id. Implementations may cache the ranking per anchor; the reference rounds the anchor to 0.001° for that cache.

Without a saved height preference, tide heights use feet for the device’s US region and metres elsewhere, independently of app language. Current speed defaults to knots, and a current's direction to a compass point. Explicit choices, including iCloud-synced choices, override regional defaults across the app, watch, widgets, Siri, and alerts. Regional defaults are not saved or uploaded to iCloud.

Distances always display in nautical miles, whatever the height and speed units: one decimal below 10 nm, whole numbers from 10 nm, formatted with the locale's decimal separator ("1.2 nm", "14 nm").

### 5.2 Series filter

A row of three chips, "All", "Tides", and "Currents", sits at the right of the Near Me heading. The same filter, with the same persisted value, governs Near Me, search results, and every detail page's Nearby section. Tapping the active chip returns to All. The choice persists across launches.

The filter narrows Near Me and search. It does not hide heroes, favorites, or recents. The chips announce "Show all", "Show tides", and "Show currents" as selectable buttons with a selected state, have at least a 44-unit touch row, and wrap onto as many as three rows at large text sizes.

### 5.3 One place per name

In Near Me, stations with the same series and the same name collapse to a single entry: the person's chosen namesake when one exists, otherwise the nearest. Search does not collapse: every namesake is its own result, told apart by region. A tide and a current with the same name stay separate. Namesake choices come from the detail page's "Other locations" chooser, never from the list; they persist on the device and sync through iCloud.

Favorites and Recents are not collapsed. A station the person saved or opened stays as itself.

### 5.4 Near Me

Near Me lists the collapsed, filtered ranking with heroes and favorites removed: the first 4 with a fix, or the first 5 without one. There is no distance cap. Each card shows its distance from the anchor.

### 5.5 Favorites

- **Order:** the order in which stations were starred, oldest first. With iCloud, order is by star timestamp, then id.
- **Add:** the detail header's star, or a leading swipe "Favorite" (star, sun tint `#F0C860`) on a Near Me or Recents card.
- **Remove:** a trailing swipe "Unfavorite" on a favorite card, or the detail header's star. A full swipe must not trigger it. An unstarred station moves to the front of Recents rather than disappearing.
- **Limit:** none.
- **Storage:** an ordered list on the device, shared with widgets, and one iCloud key-value entry per station whose value is the star time. After the first merge, the iCloud key set is the list, which is how an unstar on one device reaches the others: an iCloud store emptied elsewhere empties this device too. When the iCloud account changes, the device re-seeds iCloud from its own list instead of adopting the new account's.
- **Widgets** reload their timelines on a star, an unstar and an iCloud merge; forgetting a tombstoned favorite or replacing it only refreshes the complication recommendations.

Cards show no distance in Favorites.

### 5.6 Recents

- **Order:** most recently opened first. Re-opening a station moves it to the front; an id appears at most once.
- **Limit:** 6.
- **Recorded:** when any station detail appears, including a Canadian station still waiting for its download. The regular-width automatic opening (§3.1) is not recorded.
- **Remove:** a trailing swipe "Remove" (destructive; a full swipe is allowed). A leading swipe "Favorite" stars it.
- **Storage:** on the device only, deliberately not synced.

Cards show no distance in Recents.

### 5.7 De-duplication

Each station renders in one group only, by priority: My Location, then Favorites, then Near Me, then Recents. Removal happens at render time; the stored favorites and recents never change because of it.

## 6. The station card

The list, search results, the map's preview panel, Nearby, and the station chooser draw the same card. It is one tap target. In the list, search, map preview, and Nearby, tapping opens the station's detail. In the namesake chooser, tapping saves the choice and closes the sheet; choosing a different station also opens it. When choosing a replacement for a removed favorite, tapping replaces the favorite, closes the sheet, and opens the chosen station without saving a namesake choice. Nearby puts the station kind below the card, "Tide" or "Current", with its distance and bearing (detail §11). The chooser puts the kind and provider there, such as "Tide · NOAA", which tells namesakes apart, alongside the distance when there is an origin for it: "2.1 nm from you" with an authorized fix, "2.1 nm from *Removed station*" in the replacement chooser, and no distance otherwise. The chooser also labels the displayed station "Shown" and outlines the station selected on its map.

### 6.1 Anatomy

```text
┌──────────────────────────────────────────────────┐
│ Station name                         4.2 ft      │
│ Region • 1.2 nm                      Rising ↗    │
│ [status strip, when there is one]                │
│ ~~~~~~~~~~~~ 25-hour curve with a now dot ~~~~~~ │
└──────────────────────────────────────────────────┘
```

- **Left:** the station name on one line, shrinking slightly before it truncates; below it the region, which wraps, then " • " and the distance when the group shows one.
- **Right:** the reading (§6.2), or the download status while one is active (§6.3).
- **Back:** the mini curve (§6.4), drawn behind the text from 54 units below the top and bleeding 3 units past each side.

When the width cannot hold the identity row, the distance is the first thing dropped. The card shows no station-kind glyph and announces no kind. Colour encodes the water's state, never the station type.

Reference geometry: 20 units of horizontal padding and 16 vertical; a minimum height of 96, or 168 with a curve or its loading placeholder; white fill at 5%; a 24-unit corner radius; a soft shadow (`#001432` at 24%, radius 12, 10 units down).

### 6.2 Readings

Readings describe the moment the card was built (§6.5).

| Station | Value | Below the value |
|---|---|---|
| Tide | Height: feet to one decimal or metres to two, then " ft" or " m" | "Rising" with a teal (`#2DD4BF`) up-right arrow, or "Falling" with an amber (`#FBBF24`) down-right arrow |
| Measured current | The water's full speed from SlackwaterKit to one decimal, then "kn", "km/h", or "m/s"; on a station that publishes cross-flow constants it counts the flow across the channel too | A state word, the direction as a 16-point compass direction or a three-digit true bearing (Settings), and an arrow rotated to the direction. The direction is the water's direction from SlackwaterKit, or the published flood or ebb bearing for the speed's sign on a station without cross-flow constants |
| Measured current with unknown direction | Full speed and unit | A circular rotation symbol; no inferred phase or direction |
| Derived gate | None | The phase word with a forward, back, or slack glyph |
| Canadian tide preview | Downloaded height, with the ordinary tide state | Additional download status below the identity |
| Canadian station without readings | None | The download status (§6.3) |

Tide state is Rising when the next extreme is a high and Falling when it is a low; with no later extreme loaded, by the sign of the tide's rate, from SlackwaterKit's tide reading; a Canadian preview reads the same way.

Current state is "Slack" in go green within one second of a predicted zero instant, as on the detail lead and watch complications; otherwise "Flooding" or "Ebbing" in neutral foam. The comfort current defines only the slack window, 0.5 kn by default, and never changes what counts as slack. Inside the window away from zero the water is still moving, and the state says so. A current that never reaches zero has no slack. The state word and the arrow's colour follow the major-axis speed's sign: the direction arrow is flood blue (`#4A9FD8`) or ebb amber (`#E8A33D`). At a true zero-current Slack the card shows the neutral dot and VoiceOver speaks no direction. An axis crossing with nonzero cross-flow remains moving water. When the water is known to be rotating but its direction is unknown, the card shows a circular symbol without a compass point. Below 0.05 kn of water the bearing is replaced by a neutral dot, unless the direction is unknown for a rotating current, which keeps its circular symbol. A zero vector has no direction. The home-screen widget is this card; the lock-screen widget and the watch complications print the same full speed, with their own phase word and symbol.

Changing the slack threshold refreshes already-mounted measured-current cards, including map previews and online current gates. Derived gates have no measured speed window. Settings includes an illustrative current curve labeled "Example": its slack window and duration expand or contract with the comfort-current value, drawn in blue around a short green stroke at zero, with the line outside it yellow and the dotted threshold pair at the comfort current. The comfort current steps down to Off, where the example draws only the short green stroke at zero, the dotted zero line replaces the pair, and its duration reads Off. The example is not a place prediction. A chosen comfort current syncs through iCloud like the units, to the watch as well as other phones; the 0.5 kn default is never uploaded. Off syncs as 0, which builds before 1.15 reject: they keep their own comfort current. Current-window calendars use a separate identifier during the rollout, so older and newer builds do not rewrite each other's events.

A Canadian current gate with a usable early model prefixes numbers with “~” and keeps the ordinary downloading, queued, retrying, offline, or failed status alongside its reading and progress wave. Timing uncertainty is explained in detail, separate from download status. There is no separate refining state or fast-answer badge. A usable tide preview follows the same download states. Both remain unfinished in the overall queue until their full models land.

A bounded CHS current model keeps the approximate mark and attention colour after its full download. It is downloaded in the Downloads manager and shows no additional-download status or progress; its measured slack bound lives in the detail notice.

An online Canadian gate shows an ordinary current card while its downloaded window covers today; otherwise it shows the pending shell with "Not downloaded" (never fetched) or "Expired" (fetched before).

### 6.3 Download status

| State | Label | Placement |
|---|---|---|
| Downloading | "Downloading" | Replaces the reading |
| Queued | Its place: "Next", or "3rd in line"; "Queued" when the job has no position yet | Replaces the reading |
| Retrying | "Retrying in N min", or "Retrying" | Replaces the reading |
| Not queued | none | No strip |
| Offline | "Not downloaded" | Strip below the identity |
| Expired | "Expired" | Strip below the identity |
| Not downloaded | "Not downloaded" | Strip below the identity |
| Failed | "Failed", in attention amber | Strip below the identity |

A download that loses its connection is Offline at once, before its request times out, here and on the station page; its Downloads row reads "Queued".

A Canadian tide port first downloads a finite prediction preview. While its coverage includes now, its card shows a reading and the available portion of the mini curve alongside the remaining download status. A failed or interrupted full-model download must retain that usable preview. Other tide ports without readings get their previews before the queue completes existing previews, except that opening a place promotes its download. Derived gates still require the reference port’s fitted model.

While a station has no usable predictions and is downloading, queued, retrying, not queued, or not downloaded, the curve area shows a data-free skeleton (a wave and three capsules) at full card height, so the list does not jump when data arrives. An unfitted Canadian card shows its identity at 82% opacity with no reading. A derived gate takes its status from its reference port.

Download states have spoken explanations of what will happen, for example "Queued — Canadian predictions download once, then work offline." and "Not downloaded — get back online to download predictions." Expiry is announced as "Expired."

### 6.4 Mini curve

The curve spans 1.5 tidal swings back and 2.5 ahead of the card's moment, where one swing is 6.21 hours, about 25 hours in all. It samples every 10 minutes.

- The vertical range fits the data with 25% padding; a current's range always includes zero, and the threshold pair when one draws.
- Tide highs and lows get a dot; current peaks do not. A high's dot, reading arrow and axis time are high teal (`#2DD4BF`) and a low's are low amber (`#FBBF24`), the same pair the detail strip uses, so the card and the page it opens into name a turn in one ink. Past ones fade with the past line.
- A tide reading hangs off its turn toward the plot middle. A current reading prefers below a velocity crest and above a trough, judged against velocity interpolated from the samples ten minutes before the event; a flat or missing approach falls back to the event's flood/ebb sign. A relaxation reading therefore prefers the side opposite the true maxima beside it, even when the current never reverses. The arrow sits nearest the turn and the value beyond, about 38 units out. A reading that would leave the plot hangs off the other side, clear of the region row above and the axis times below. On a short plot that flip can put neighbouring readings on the same side again. A downward reading whose ink intersects a printed axis time is hidden.
- Axis times hide within 24 units of either canvas edge and value labels within 34, so nothing is clipped. In time order, an axis time less than 48 units after the last one kept is dropped, so neighbours never print over each other. Tide times and slack times follow the same rule.
- The past fades to 45% opacity. The now dot uses paper white for live tides and currents and graph blue for predicted tides.
- A measured current's line is yellow (`#F5C96B`) outside slack windows. Its windows draw as blue runs (`#38BDF8`), each with one green axis time at its opening. A continuous merged window containing multiple slack instants prints each exact slack time instead, so an off-screen opening cannot hide all the times. Slack is a short green stroke centred on the zero instant, joined to the window's blue and separated from yellow by a small break. A window narrower than a turn's dot is not drawn. Slack has its own green time when no drawn window holds it; the green stroke's width does not represent a duration.
- A measured current whose model has no cross-flow, with the slack-window speed on, draws a dotted line at plus and minus that speed in place of the dotted zero line, in the zero line's ink; scrubber §12.3 holds the rule. With the speed off, the zero line draws instead. At a station with cross-flow neither draws unless the speed is off.
- A measured current's fill is graph blue on the flood side only, fading to clear at zero. The yellow is only the line's, so beside tide cards the card reads as blue water with a yellow line (current-charts §15.1).
- A derived gate draws a schematic shape with green dots at its slack times, each with its time under it.
- Times use the station's time zone and the locale's hour format.

The curve announces as "25-hour curve" with a value listing its extremes as "value unit at time", separated by commas.

### 6.5 Liveness

Cards compute their readings and curves when they appear. A shared clock refreshes mounted cards immediately when the app becomes active and every 60 seconds while active; the clock pauses while inactive or backgrounded. The list, search results, map previews, Nearby, and the station chooser receive the same refresh signal. A newly mounted card uses the current time, and a fresh eager map preview keeps its first frame until a later tick. Cached seeds retain their original calculation time. A Canadian tide preview outside its downloaded coverage shows no reading and returns to its pending state. Online current cards recheck coverage for the current local day without requiring a network request. Canadian cards follow their download state live, and a refined fit or a freshly downloaded online window rebuilds its card.

A hollow dot after the height unit (in the upper right on cards without a height) marks a linked gauge, including in search results and map previews. Canadian stations show it when the catalog lists observations as available. The dot alone does not mean the height is measured. Showing it makes no network request.

With Premium, tide cards in My Location and Favorites request the last two hours of readings for stations linked to a live gauge. Fitted Canadian ports use CHS observations only when the gauge matches the fitted station. Cards and detail share readings in memory for active and recently used gauges. Opening detail reuses the card’s readings while it loads older history. Each visible gauge refreshes every ten minutes while the list is visible and the app is active. A filled paper-white dot replaces the hollow dot when fetching or displaying observations. It follows the height unit and pulses while a request is in flight. With Reduce Motion, the dot stays still. Cards and Home Screen widgets use the same smoothing but refresh independently, so their estimates can differ. As soon as a fresh reading arrives, the card displays the estimated height and VoiceOver adds “live reading.” After a transient CHS failure, the card retries up to three times before returning to the ten-minute interval. It waits at least a minute between retries and honors longer numeric Retry-After delays up to ten minutes. A reading expires after 45 minutes, and if no fresh reading is available the card displays the prediction. A white line traces the latest continuous stretch of smoothed estimates to a white dot at the displayed height. The blue curve and tide direction still show the prediction. Near Me, Recents, search, the map, the chooser, Lock Screen widgets, and the watch use predictions.

With Premium, the small and medium Home Screen widgets request observations for tide stations with a live gauge. Both providers use the same smoothing as the station detail. Each entry adds the latest smoothed offset to the prediction for that time. Both widgets draw the latest continuous stretch with a white marker. Tide direction and upcoming turns use predictions. The widget asks for another timeline after 30 minutes when it gets fresh readings and after an hour when the gauge is quiet or the request fails. The timeline includes a prediction entry when the observation reaches 45 minutes old. iOS controls when it displays that entry and requests a new timeline.

Slackwater uses [Stillwell’s attribution guidance](https://github.com/openwatersio/stillwell#license) with a placement exception for My Location, Favorites and Home Screen widgets. These compact views omit the source line. Station details show every credit returned with live readings. Settings → About → Data & attribution lists the live sources, including the Canadian Hydrographic Service. Check that list when updating the station database.

## 7. Search

The Search action opens a full-screen overlay above the list, the map, and the regular-width detail pane. Each opening starts with an empty query and focuses the field. While search is open, the surface beneath it is hidden from assistive technology.

Results fill the screen. The series filter and the input float at the bottom over a fade at the end of the results. The input's placeholder is "Harbor, bay, or channel". Autocorrection is off. A clear button, "Clear search text", appears once there is text, and a 48-unit "Close search" button sits beside the field. A tap anywhere in the control area focuses the field.

### 7.1 Matching and ranking

1. Trim spaces and tabs from the query and lowercase it.
2. Match it as a plain substring against each station's lowercased name, region, and aliases. There is no word, prefix, or diacritic folding.
3. Apply the series filter during the scan, so the result cap fills with the chosen series.
4. Rank name matches first, then region, then alias; break ties by distance from the anchor (§5.1), then by id.
5. Return at most 60 results. Namesakes are not collapsed (§5.3).

An empty query returns the nearest 60, so opening search shows nearby stations at once. A non-empty query waits 120 ms after the last keystroke; ranking runs off the main thread, and a result for a superseded query is discarded.

When exactly 60 results return, "Nearest 60 — keep typing to narrow" appears above them.

When a completed search has no results, "No matches" appears above the empty grid. The input and series filters remain available. The message is hidden while a different query is still being ranked.

### 7.2 Results

Results use the station card (§6) without a distance and without swipe actions, in an adaptive grid with a 360-unit minimum column and 12-unit spacing: one column on a phone, two on a portrait iPad, three in landscape. Tapping a result closes search and opens the station.

## 8. Download strip and footer

Canadian predictions download to the device in tiers: the stations in view, then those within 25 km, then those within 150 km. The download strip reports that work at the top of the list.

- **Working:** "Downloading" with "N of M" and a progress bar. Tapping opens the Downloads sheet.
- **Waiting:** "Waiting to retry…" over the ready count and the same bar, when a download is sitting out a retry backoff and nothing else is downloading or due. The background download's Live Activity says the same thing on the same condition.

- **Offering the next tier:** "Download N more?" opens the Downloads sheet when tapped. "Not now" dismisses the offer. "Download N more" adds the next tier. Either answer or a change of download range in Downloads stops further offers for that nearest station, even after a restart, update or return visit. The selected range still applies everywhere and can be changed in Downloads. The area follows the nearest station by distance, even when the list displays a chosen namesake. With location access, the offer waits for a fix. A range chosen before that fix applies globally without marking a later location as answered. Without access, dismissal lasts only for the current group of stations in this session.
- **Neither:** the strip takes no space.

"N of M" counts fitted Canadian stations and the online currents being downloaded. M is the same total the Live Activity, the Downloads row in the footer, and the Downloads sheet's counter show. While working, N is the station downloading now, counted from one after those already ready or failed for good, so a set of ten with nothing ready yet runs from "1 of 10" to "10 of 10". Stations kept from an earlier download count as ready, so a wider tier picks up where they leave off. While waiting, nothing is in flight to number, so N is the stations ready, as on the surfaces that say "ready" ("Stations ready: 9 of 10", "9 of 10 ready"). An online current downloading on its own also shows the strip.

The footer is a rounded card with three rows: "Downloads", which opens the Downloads sheet and announces its state ("Online, all stations downloaded", "Offline, 3 still to download", and so on), "Settings", and, in builds that sell Premium, "Support Slackwater" with a sparkles icon (once Premium is purchased the icon is tinted leaf, the row reads "Slackwater supporter" and a caption adds "You have Premium — thank you."; a free day leaves it as "Support Slackwater"), each at least 48 units tall. The support row opens the Premium sheet ([premium](premium.md)). Settings orders units and the comfort-current control first, then one Slackwater Premium card, marked with sparkles, with a row per Premium feature Settings controls, each with the Premium sheet's symbol and title: Sky controls holds the "Sun, moon, stars and planets" switch, which is on by default. Turning it off requires Premium and hides those objects and the sunrise and sunset marks while keeping the sky's day and night colours ([scrubber](scrubber.md) §14). Alerts and Calendars link to their pages. On a phone, Lock screen shows the add instructions. Under the rows, "Support Slackwater" opens the Premium sheet, and once Premium is purchased a tappable "You have Premium — thank you." opens it instead. A build without `PREMIUM_ENABLED` has no lock screen row or button and shows the free widget group in Settings instead ([premium](premium.md)). A final group contains Help, the station tour, and About. Help opens `https://slackwater.xyz/support/`. About names licensing, acknowledgements, and privacy in its subtitle. The Premium sheet opens on the feature that sent you there and swipes through a card for each Premium feature, each with a live example drawn from the app's own views (an alert, calendar events, a lock screen widget, a watch complication, the chart with and without the sky), then a free vs Premium table, the free widget group ("Home screen — free" on a phone, "Desktop — free" on a Mac, nothing on TV) with its live previews and add instructions, the yearly and lifetime plans with yearly selected, the month's free day ([premium](premium.md#free-day)), a closing note that Slackwater is independent and open source, and Restore purchase, Privacy Policy and Terms of Use; the Get Premium button stays pinned at the bottom. Below the card are "Slackwater" and "by Open Waters". The Help link in Settings has a minimum 44-point tap target.

Downloads begins with "Canadian tides and currents", explains that Canadian data requirements mean predictions must be downloaded individually, and says "Station data is always free." Its checklist offers Nearby (the stations on the list, selected automatically), Within 25 km, Within 150 km, and All current stations. Automatic online-current downloads cover the places shown on the list; optional radii extend that set. Each row shows an estimated remaining download time or "Available offline". Selecting an optional row adds its work to the queue and requests continued background processing. Tapping a selected optional row unchecks it: 150 km returns to 25 km, and turning off 25 km clears both radius choices and returns to automatic Nearby. The 150 km choice covers both smaller sets, and All current stations independently includes fitted and online Canadian currents across the country. Narrowing a radius cancels unfinished work outside the remaining choices. Turning off All current stations affects only current downloads. Completed predictions, favorites, and places opened directly are retained; unfinished direct and automatic Nearby downloads persist across launches, including unfinished Nearby work from earlier places after moving to a new area. Completed online predictions do not create a persistent refresh request across launches. Cached partial predictions stay usable without restarting deselected downloads on launch. Choices persist across launches, and overlapping selections never download the same station twice. Explicit choices include the whole selected set even in Low Data Mode.

Download progress and a note about other searchable Canadian stations follow the checklist, then individual Canadian downloads in activity order. A connection symbol in the upper-left navigation bar shows the downloader’s online or offline state, with the same symbol used in an online station's Offline available card. Queued rows do not repeat the connection status. Online current rows share their "Through <date>" validity and Update now control with the station's Offline available card ([detail](detail.md) §10.1); the action appears only online and changes to progress while downloading. The station name opens its detail. Other Canadian stations download when opened. The map's Charts card follows the Canadian section. Background execution depends on iOS availability. Reopening Slackwater with unfinished selected downloads resumes the queue and requests continued background processing again, unless a task is already queued or running. The automatic Nearby set alone does not request background processing, including when All current stations remains checked but its fitted and online downloads have finished.

## 9. Opening a station

### 9.1 From a card

A tap anywhere on a card opens that station's detail, replacing whatever was shown and dismissing the keyboard. A row holding two hero cards must open only the card that was tapped.

| Station | Detail |
|---|---|
| NOAA tide | Tide detail |
| NOAA current | Current detail |
| Canadian tide port | Tide detail with a downloaded preview or fitted model; the waiting page before either |
| Canadian derived gate | Derived-gate detail once its reference port is fitted; the waiting page before that |
| Canadian current gate | The online detail for online gates; the current detail once fitted; the waiting page before that |

Opening a Canadian station moves its download to the front of the queue. At regular width a tap replaces the detail pane. Links from one detail to another push onto the stack, so Back retraces them.

### 9.2 Deep links

| Link | Result |
|---|---|
| `slackwater://station/<id>` | Opens the station. The id is percent-encoded and read whole, so ids containing `/` survive. |
| `https://slackwater.xyz/tides/<slug>[/<instant>]`, `…/currents/…` | Opens the station, centred on the instant when one is given. An instant that does not parse rejects the whole link. |
| `slackwater://premium` | Opens the Premium sheet, in builds that sell it. |

An alert notification opens through the same path.

A link to a station that is no longer published resets navigation, hides the map, closes search and every sheet (Settings, Downloads, Premium, the station chooser and the map station picker), and shows the Station unavailable section at the top of the list. A link to an id the app has never known does nothing. On a first run, a link wins over the tour's station whichever arrives first, and the tour moves to the linked station (§11).

Neither the unavailable section nor the removed-station card says *why* the station is gone, and that is deliberate. The app cannot tell a decommissioned gauge from a renumbered one from a publisher's outage, and a guess printed as a reason is worse than no reason. Do not add an explanation back.

### 9.3 Stations that leave the catalog

When the station database publishes a departed station's gauge under another bundled record, the saved id moves to that record at launch (`Resources/station-successors.json`): favorites keep their slot and iCloud star time, recents keep their order, calendar subscriptions keep their calendar, alert rules keep scheduling (a tide-height rule moves by the datum shift between the two records, or stops and asks to be set again when there is none; alerts.md §6), and widget, watch and `slackwater://station/<id>` lookups resolve the old id to the new station. Only this device's favorites move at load; iCloud's copy moves when it is reconciled, so a star removed on another device stays removed and the older of two stamps survives.

Same-name place filtering alone never establishes gauge identity. When it drops a distinct nearby gauge, the saved id gets a tombstone rather than a redirect to that other gauge. Maizuru's Japan Coast Guard and JMA gauges are separate sites about 6.9 km apart; both ship, and the Coast Guard gauge carries the database's Nishimaizuru context.

This migration is one-way across app versions. A device with an older catalog retains a migrated or restored favorite's cloud ID but shows a "Station removed" card that invites deletion. Removing that card unstars the id in iCloud and removes the favorite from updated devices too. Update every device that shares favorites before using migrated favorites; leave unfamiliar removed cards in place until then. An older build installed on an updated device also cannot schedule notifications for alert rules already moved to the new ids.

A favorite or deep-linked station with no successor stays in place as a removed-station card:

- title: the station's last known name, from its tombstone (`chs-tombstones.json` or `station-tombstones.json`), or "Station removed";
- text for a CHS port CHS withdrew: "<region> — no longer published."; then "It has been withdrawn from the hydrographic service, so it has no readings to show.", with " Swipe to remove it." added for a favorite;
- text for any other station: "<region> — no longer in Slackwater.", or "This station is no longer in Slackwater." without a tombstone; then "Slackwater no longer carries this station, so it has no readings to show.", with " Swipe to remove it." added for a favorite; and
- action: "Choose another station", which lists the five stations nearest the removed one's last position (its tombstone's, else the list's own anchor) under "Choose a replacement near the removed station." Choosing one replaces the favorite in its existing slot, keeping its iCloud star time.

The trailing swipe on a removed favorite is "Remove", which deletes it outright without adding it to Recents.

### 9.4 App Store review requests

The iOS app records visible, active loaded forecast use on three distinct local calendar days. Returning from a visit that displayed a loaded forecast may request an App Store review after a one-second settling delay. Waiting and unavailable pages do not qualify. Opening a map, search, a sheet, a removed-station notice, another destination, or leaving the active scene cancels the opportunity rather than deferring it until that surface closes.

Requests are limited to one attempt per marketing version and at least 120 elapsed 24-hour periods between attempts, persisted in local app settings, which can carry forward through device backup or migration. StoreKit controls whether a prompt appears; an attempted request consumes the allowance even if Apple suppresses it. Only verified App Store production builds consume attempts; TestFlight, Xcode and automated tests do not. TestFlight forecast days can carry forward to an App Store installation. Clock rollback keeps the cooldown closed until the stored request is at least 120 days old.

## 10. Map handoff

There are no tabs. Two floating 56-unit glass buttons sit at the bottom of the list, 16 units from the sides and 24 from the bottom:

| Position | Over the list | Over the map |
|---|---|---|
| Left | "Search" | "My Location" |
| Right | "Map" | "List" |

The right button swaps the list and the map in place. At regular width, opening the map clears the detail pane, and returning to the list shows the placeholder. Tapping a detail header's title returns to the map focused on that station.

When a pin appears on the main map, it represents the stations whose coordinates round to the same five decimal places. Tapping a shared pin opens a picker for those stations. Choosing a station opens its preview. The preview panel uses the station card (§6) without a distance. Tapping it opens the detail. A legend sits at the bottom of the map pane, under the preview panel when one is up: a circle glyph with "Tides" and the height unit, an arrow glyph with "Currents" and the speed unit, then "Not for navigation." The whole glass pill, at least 44 units tall, is one button that opens Settings (accessibility identifier `map-disclaimer`). Other pin, camera, and gesture behavior is outside this document.

## 11. First run

The app opens straight to the list. There is no gate screen. The list's first appearance asks for location once, and never again on a later launch; the Not determined card (§4) is the way back to the prompt after that.

If the coach-mark tour has not been seen and no deep link has opened a station, that same first appearance opens the nearest bundled or Canadian tide place within 150 km of the available device fix, or Friday Harbor (`noaa/9449880`) when no fix or nearby tide place is available. A Canadian place opens its waiting page and prioritizes its download. The tour begins when the initial usable prediction timeline appears while the remaining download and progress continue. The completed model preserves the tour step and selected instant. On a true first launch with no fix yet, Friday Harbor opens with the system location prompt over it. The tour draws on that detail, not on the list. The tour counts as seen once it is finished on any of the person's devices, since the flag follows them through iCloud. On a new device iCloud can answer after the tour has begun: the flag then stands it down wherever it is, leaving the person on the station it opened. An answer that comes only after the tour ends changes nothing. A replay from Settings is never stood down, and a flag seen once is kept locally. While the prompt is up, the My Location slot shows its locating state; once a fix arrives, the list re-ranks around it.

## 12. Accessibility

- Each card is one element that activates its station. Its reading must be one spoken phrase, such as "4.2 feet, rising", rather than separate number, unit, word, and arrow stops (see §15).
- Section headings are headings, heard in their written case. A label that names a group is one; a card's eyebrow, a status line, and the search truncation notice are not.
- The series chips are selectable buttons with a selected state.
- Search hides the surface beneath it from assistive technology.
- Reading order follows visual order.
- With Reduce Motion, the map preview card and the station chooser's scroll land without animation.
- At large text sizes names shrink before truncating, regions, status strips, and coordinates wrap, the distance drops first, chips wrap, the search field grows, and the action buttons stay 56 units with a clearance that scales with them.

Touch targets meet the platform minimum: 44 by 44 units on iOS and the web, 48 by 48 dp on Android.

## 13. Reference tokens

| Token | Value |
|---|---:|
| Near Me count | 4 with a fix, 5 without |
| Hero cross-series radius | 20 km |
| First-run anchor | 38.9750, −76.4550 |
| Earth radius | 6371.0088 km |
| Search result cap | 60 |
| Search debounce | 120 ms |
| Recents cap | 6 |
| Cached-fix maximum age | 600 s |
| Requested accuracy | 100 m |
| Card curve | 6.21 h swing; 1.5 back, 2.5 ahead; 10-minute samples |
| Card neutral bearing | below 0.05 kn |
| Default slack threshold | 0.5 kn |
| Card minimum height | 96, or 168 with a curve |
| Download tiers | in view, 25 km, 150 km |
| First-run tour radius | 150 km |
| Action button | 56; 16 from the side, 24 from the bottom |
| Regular-width sidebar | 320 |
| Search grid minimum column | 360 |

## 14. Conformance scenarios

### Order and grouping

1. **Group order:** With a fix, a favorite, and a recent, the list shows My Location, Favorites, Near Me, Recents, then the footer.
2. **One home:** A station that is both a hero and a favorite appears only as a hero; a favorite that is also recent appears only in Favorites. Removing the hero station's favorite later restores nothing that was not stored.
3. **Namesakes:** Two nearby tide stations named the same appear once in Near Me; after choosing the farther one on its detail, Near Me shows that one.
4. **Filter:** Choosing Currents narrows Near Me and search to currents and leaves heroes, favorites, and recents untouched. Tapping Currents again returns to All.

### Location

5. **Denied:** My Location shows the amber card and names the last-opened place used for distances; "Go to Settings" opens the app's settings (Location Services on a Mac), and Near Me shows 5 cards ranked from that place.
6. **Not determined:** With no ask in flight, the slot shows the green card; "Find tides near me" raises the system prompt.
7. **Authorized, no fix:** The slot shows "Finding your location…" and Near Me shows 5 cards.
8. **First launch, no fix:** My Location says "Showing places near Chesapeake Bay"; Near Me keeps that proper-name heading in every language and ranks from Annapolis.
9. **Second hero:** A fix within 20 km of both a tide and a current station shows both as heroes; tapping one opens only that one.

### Favorites and recents

10. **Unfavorite:** Swiping Unfavorite removes the station from Favorites and puts it at the front of Recents.
11. **Recents cap:** Opening a seventh distinct station drops the oldest recent; re-opening a recent moves it to the front without duplicating it.
12. **Removed favorite:** A favorite that leaves the catalog shows the removed card; "Choose another station" offers five nearby stations and puts the choice in the same slot; Remove deletes it without adding it to Recents.

### Search

13. **Empty query:** Opening search shows the 60 nearest stations immediately with the truncation notice.
14. **Name before region:** A query matching one station's name and another's region ranks the name match first.
15. **Superseded query:** Typing quickly shows only the results for the final query.
16. **Result tap:** Tapping a result closes search and opens the station.

### Cards and links

17. **Pending Canadian card:** A queued Canadian station shows its place in line in place of the reading, a skeleton curve, and its full card height before data arrives.
18. **Current download:** A Canadian gate with an early model keeps its reading and “~” before the speed alongside the ordinary download status and progress.
19. **Removed deep link:** A link to a withdrawn station closes search and shows the Station unavailable section.
20. **Unknown deep link:** A link to an id the app has never known leaves the list as it was.

21. **No search match:** A completed search with no match shows "No matches" and keeps the series filter visible.
22. **Approximate fix:** My Location says "Approximate location" instead of precise coordinates when iOS supplies reduced accuracy.
23. **Slack threshold:** Changing comfort current changes the example window in Settings and refreshes measured-current cards already mounted in the list or map preview.
24. **Heading navigation:** With a fix, a favorite, and a recent, the headings rotor steps through My Location, Favorites, Near Me, and Recents, and stops on nothing inside a card.
25. **Resume and live readings:** Leave the app overnight, then reopen it with the list and a selected detail visible. Mounted cards refresh immediately, keep updating every 60 seconds while active, and preserve the selection and scroll position. A map preview keeps its eager first frame until the next tick. After midnight, online current cards select the current day’s cached window without a network request.

26. **Review request timing on iOS:** After loaded forecasts on three distinct local dates, returning from a loaded forecast can request a review after one second. A waiting or unavailable visit does not qualify. Switching to another surface or backgrounding during the delay cancels rather than defers the request. TestFlight does not consume the production allowance.

## 15. Known iOS deviations from the intended contract

These are implementation gaps, not behavior to copy to another platform:

- A list card's reading is not combined into one spoken phrase; VoiceOver reads the number, unit, word, and unlabelled arrow separately. Widgets already speak the combined phrase.
- List cards are not announced as buttons; the map preview card is.
- The first-run tour reads the device location without checking authorization, unlike the ranking anchor.
Fixing one of these should update this section and add or amend a conformance scenario.

## 16. Reference implementation map

| Concern | iOS source |
|---|---|
| Screen structure, sections, location slot, search overlay, action buttons, regular-width split | `Slackwater/StationListView.swift` |
| Favorites, Recents, group de-duplication | `Slackwater/StationLists.swift`, `Slackwater/FavoritesCloud.swift` |
| Ranking, anchor, search index, station kinds | `Slackwater/CurrentStation.swift`, `Slackwater/StationIndex.swift`, `Slackwater/LocationService.swift` |
| Namesake collapse, chooser picks, series filter | `Slackwater/Theme.swift`, `Slackwater/StationChooser.swift` |
| Card shell and readings | `Slackwater/StationCardFace.swift`, `Slackwater/StationCard.swift` |
| Card refresh lifecycle | `Slackwater/CardRefresh.swift`, `SlackwaterTests/CardRefreshTests.swift` |
| Mini curve | `Slackwater/StationCardGraph.swift` |
| Download status and strip | `Slackwater/CardStatus.swift`, `Slackwater/DownloadStrip.swift`, `Slackwater/DownloadTier.swift` |
| App Store review eligibility and visit lifecycle | `Slackwater/ReviewRequestPolicy.swift`, `SlackwaterTests/ReviewRequestPolicyTests.swift`, `Slackwater/StationListView.swift`, `Slackwater/Theme.swift` |
| Deep links | `Slackwater/DeepLink.swift` |
| Distance formatting | `Slackwater/Units.swift` |
| Pure behavior checks | `SlackwaterTests/UnitsAndGroupsTests.swift`, `SlackwaterTests/NationalScaleTests.swift`, `SlackwaterTests/WorldDefaultsTests.swift`, `SlackwaterTests/StationCardLoadingTests.swift`, `SlackwaterTests/StaleStationTests.swift`, `SlackwaterTests/FavoritesCloudTests.swift` |
| End-to-end checks | `SlackwaterUITests/ListAndFavoritesTests.swift`, `SlackwaterUITests/MapSearchAndNavigationTests.swift`, `SlackwaterUITests/DeepLinkUITests.swift` |

The watch's browse list (`SlackwaterWatch/`) uses the same group de-duplication but leaves out unfitted Canadian stations and namesake picks, and shows four Nearby rows.

## 17. Maintaining this specification

Any user-visible list change updates this file in the same change as the reference implementation. When an implementation differs intentionally, record the deviation and its reason here, decide whether the platform or the shared contract is wrong, and add a conformance scenario for the decision.
