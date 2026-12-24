# App Store metadata

The rules the App Store listing is written against. The values themselves live in [`appstore-listing.json`](appstore-listing.json), which `scripts/asc.mjs` pushes to App Store Connect ([App Store releases](appstore.md)); the field names below are its keys. `scripts/appstore.mjs` refuses any value over Apple's limit before a request goes out.

## Coverage, as every field below states it

Tides are worldwide. Currents are the United States and Canada. Any copy that describes the app as North American is wrong; any copy that implies currents are worldwide is also wrong, and it is the more expensive mistake.

| What ships               | Count | Where it comes from                                                         |
| ------------------------ | ----- | --------------------------------------------------------------------------- |
| Bundled tide stations    | 5,039 | 3,265 NOAA, 1,379 TICON, 216 DMI, 70 JMA, 20 Japan Coast Guard, 56 LINZ, 33 Kartverket |
| Bundled current stations | 2,556 | NOAA, not every NOAA station (`tools/gen-noaa-currents.mjs` lists the filters) |
| Canadian tide stations   | 1,057 | CHS, fetched once per station, then offline for good                        |
| Canadian current passes  | 23    | CHS: seven fitted models, sixteen downloaded prediction windows; Malibu is an additional derived gate |
| Listed but blank         | 109   | Stations we cannot publish numbers for                                      |

Refresh the counts before submitting, and any time coverage changes:

```
node -e '
const bySource = (arr) => arr.reduce((c, s) => (c[s.id.split("/")[0]] = (c[s.id.split("/")[0]] || 0) + 1, c), {});
const i = require("./Slackwater/Resources/station-index.json");
console.log("bundled tide stations", i.tides.length, bySource(i.tides));
console.log("bundled current stations", i.currents.length, bySource(i.currents));
console.log("Canadian tide stations", require("./Slackwater/Resources/chs-stations.json").length);
const passes = require("./Slackwater/Resources/chs-current-gates.json");
console.log("Canadian current passes", passes.length, "online only", passes.filter((g) => g.online).length);
console.log("listed but blank", require("./Slackwater/Resources/unavailable-stations.json").length);
// country isnt in the committed data, but every TICON id embeds an ISO 3166-1 alpha-3 code
const ticonCountries = new Set(i.tides.filter((s) => s.id.startsWith("ticon/")).map((s) => s.id.match(/-([a-z]{3})-[a-z0-9_]+$/)[1]));
console.log("countries and territories", ticonCountries.size);
'
```

Round down in copy. "More than 4,700" survives a catalog change; "4,793" needs an App Store review to correct.

Every feature the copy names must be in the build attached to the version. Release builds have sold Premium since `nightly-1.14.0-57`, and the watch app, alerts, station calendars, ship alongside it. Verify the language count against the selected build before publishing it.

## Name & subtitle

`appInfoLocalization.name` and `appInfoLocalization.subtitle`, 30 characters each.

**The name leads with what people search for, and the brand comes last.** People looking for a tide app type "tide chart" or "tide times", not "Slackwater", and other tide apps on the store share the brand name. "Tide Chart & Times: Slackwater" carries both phrases: "tide chart" is the common American search, and "tide times" the British, Irish and Australian one. The app is still called Slackwater everywhere else, including the home screen and the website.

The subtitle spends its characters on words the name does not have. "Currents & slack water offline" carries three:

- **"Currents"**, the part most tide apps skip.
- **"Slack water"** as a phrase, because "Slackwater" in the name does not index as two words, and the phrase is what people searching for slack water type.
- **"Offline"**, the differentiator.

Never name a region here. Currents will outgrow one before the listing is next reviewed. Never put "worldwide" here either: beside "Currents" it reads as worldwide currents.

## Keywords

`versionLocalization.keywords`: comma-separated, 100 bytes, name and subtitle words omitted.

The rules this set follows, for whoever edits it next:

- **Never repeat a word from the name or subtitle.** Apple indexes those fields and combines across them, so `table` pairs with "tide" for free. `tide table` would waste five characters buying nothing. The one near-repeat is `tides`: the name has only the singular, and Apple does not document whether it matches plurals.
- **Activity terms travel.** Kayak, paddle, fishing, sailing, beach and marine are how a non-boater finds a tide app in any country.
- **Add what Apple does not stem.** `tidal` is not "tide", and people search "tidal currents" and "tidal chart".
- **Name what people look for by feature.** `widget`: "tide widget" is a common search, and the home-screen widgets are free.
- **Name the data source people search.** `noaa` is searched directly and reads as credibility. `chs` is rarely searched outside Canada and lost its bytes to `widget`.
- **One spelling of harbour.** Storefronts without their own localization fall back to this listing, and most harbours worldwide are spelled the British way, so `harbour` stays and `harbor` goes.
- **One regional anchor: `salish sea`.** Almost nobody targets it, it is the densest cluster of validated current gates, and it is the home audience. Drop it when currents ship outside North America and the characters are needed for a term that covers the new water, not before.

Deliberately out: `gulf islands`, `juan de fuca`, `puget sound`, `knot`, `boating` (low value; `boating` is implied by the category).

## Category

**Primary: Weather. Secondary: Navigation.** (`appInfo.primaryCategory` and `appInfo.secondaryCategory`, as App Store Connect category IDs.)

Weather is where tide apps live: 81 of the 103 tide and current apps on the US store in October 2026, and 12 of the 15 with more than 1,000 ratings, Tide Guide and Tides Near Me among them. It is where tide-app browsers and chart rankings are. Navigation carries an implication the app disclaims wherever it shows a prediction ("not for navigation"), so it stays secondary: the discovery surface without a primary shelf that contradicts the disclaimer.

## Promotional text

`versionLocalization.promotionalText`, 170 characters, editable without review.

This field sits directly above the description and is the one piece of copy that can change without a review — use it for anything time-sensitive. It leads with the one-liner slackwater.xyz uses, "The tide and currents app that works without signal", then states coverage with its limit. Lead with a station count and the field and the description read as a spec sheet twice over.

## Description

`versionLocalization.description`, 4,000 characters. In the JSON it is an array of lines: each paragraph is one line, an empty string separates paragraphs, and a section heading sits on the line directly above its paragraph.

**Angle: outcome first.** The App Store truncates after roughly three lines before "…more", so those lines are all most people ever read. They carry the one-liner and the coverage. Everything establishing _why the numbers are trustworthy_ — sources, validation, counts — sits near the end, where it reassures the people who scroll rather than gatekeeping the people who don't.

Rules that are easy to break by accident:

- **Placement beats phrasing inside the first 200 characters.** "Works without signal" and "currents across the US and Canada" both sit in the first two sentences, inside the collapsed view. A better sentence past the fold is worse than a plain one above it.
- **Currents are named as the US and Canada every time coverage is claimed.** The opening and the provenance block both say so, and neither can be trimmed for length.
- **Provenance names every source.** Tides come from NOAA, CHS, Kartverket, LINZ, DMI, Japan Coast Guard, Japan Meteorological Agency and TICON-4, a research catalogue. JMA and Japan Coast Guard tidal datums are derived from the prediction constants, so the description makes no claim of independent datum validation for them.
- **Premium is disclosed while it is on sale.** The paragraph under FREE, NO ACCOUNT, NO ADS names what Premium adds and that it is a yearly subscription or a lifetime purchase (App Review 2.3.2). Every prediction stays free, so the free claims hold either way.
- **The description ends with Terms of Use and Privacy Policy links while a subscription is on sale.** App Review 3.1.2 requires a link to the Terms of Use in the metadata. slackwater.xyz has no terms page, so it is Apple's standard licence agreement, the same link the purchase sheet carries.

## What's New

This field is the version's release notes without the beta testing instructions, so the two can never disagree. `asc.mjs localization` extracts it the same way as this line:

```sh
sed -e '1,2d' -e '/^Worth testing:/,$d' docs/release-notes/1.14.0.md
```

[`release-notes/README.md`](release-notes/README.md) documents the format. An app's first version has no What's New field. Every subsequent App Store version requires release notes that lead with what changed.

## Spanish (Mexico) and French (Canada)

`localizations` in the listing file, keyed by App Store Connect locale. Each locale writes its own `name`, `subtitle`, `promotionalText`, `description` and `keywords`, and `scripts/appstore.mjs` refuses one that leaves any out. The privacy policy, support and marketing URLs come from `en-US`. `asc.mjs app-info` and `asc.mjs localization` push every locale. Screenshots go to `en-US` only, and the other locales show that set. What's New uses a matching locale's release notes when present and the English notes otherwise.

A listing locale is independent of the app's string catalogs, so `es-MX` needs no `es-MX` translation of the app. ASO tools report that the US store indexes Spanish (Mexico) alongside English (US), and the Canadian store French (Canada) alongside English (Canada); Apple does not document this. With no English (Canada) listing, the Canadian store shows English (US).

The rules above hold, with these additions:

- **Every coverage claim names currents as the United States and Canada**, the promotional text included.
- **Keywords skip every word in the English (US) name, subtitle and keywords**, since both stores index that listing too. The one repeat is French `table`: Apple combines words across one localization's fields but does not document combining across localizations, so `table` stays to keep "table des marées" whole.
- **Spanish puts "Tabla de mareas" in the name.** "Mareas y corrientes" does not fit beside the brand in 30 characters, and "tabla de mareas" is the Spanish search for a tide app the way `tide chart` is the English one. Currents move to the subtitle.
- **Spanish and French keep the brand first.** Only the English name leads with the search phrase.
- **The French subtitle carries slack water and offline.** "Heures d’étale" is "slack water times", and "heures" pairs with "marées" in the name for "heures des marées".
- **The copy uses the app's own words**: estoa, flujo and reflujo, pleamar and bajamar in Spanish; étale, flot and jusant, marée haute and marée basse in French. Spanish says tú and French says vous, as the app does.

In the Spanish keywords, `alta` and `baja` pair with `marea` for the everyday "marea alta" and "marea baja", and `internet` pairs with the subtitle's "sin". In the French ones, `shc` is the Service hydrographique du Canada, the French name for CHS, and `fleuve` is the regional anchor the way `salish sea` is in English: Quebec calls the St. Lawrence "le fleuve", and its tide stations are the francophone home water.

## Privacy (App Store Connect "App Privacy" answers)

- **App Privacy:** Slackwater has no analytics, tracking, or accounts. Confirm Stillwell’s request-log retention below before selecting "Data Not Collected".
- **Location** is requested (When In Use, optional) to rank nearby stations. The coordinates stay on the device. The map packs below are chosen around the fix, so the tile host sees which map cells are requested, as with any map. A live-reading request for My Location or a location-based widget can identify the nearest gauge to its operator. Declining location access leaves the app fully functional.
- **Tracking (ATT): No.**
- **Network requests the app makes**, none carrying identity beyond IP:
  - `api-iwls.dfo-mpo.gc.ca` — Canadian station predictions for on-device fitting on iPhone and Apple Watch, and recent observations for eligible Premium station details, Favorites, My Location cards and Home Screen widgets on iPhone and iPad. The app sends the public station code to DFO to resolve the gauge. It then requests observations by the resolved IWLS station ID and time range.
  - `api.openwaters.io` — live tide-gauge readings from Open Waters' water levels service (Stillwell), on iPhone and iPad for Premium tide details, eligible My Location or Favorites cards, and Home Screen widgets with a linked gauge ([scrubber](scrubber.md) §13.1.1 and [list](list.md) §6.5). Each request names the gauge and the hours, with no cookies, no stored responses and no account; like any request it also carries the phone's address, the app's user agent and its language. "Data Not Collected" holds only while the service keeps no record that ties a gauge to a reader: Apple counts what our own servers retain, and the gateway and the water levels Worker both have Cloudflare observability on. Before shipping, confirm what the logs retain and for how long, including requests from background widget refreshes. The public privacy policy on slackwater.xyz describes these requests for the website; its "Online requests from the app" section has to name them for the iOS app too.
  - `tiles.openfreemap.org` — basemap style and tiles, downloaded at launch whether or not the map is opened: the world at low zoom, the area around the location fix, and the area around each favourite or downloaded station (`ChartPacks.swift`). Cached on the device afterwards.
- **In-app purchases** settle through StoreKit. Apple handles the transaction and no personal data reaches us; the answers above hold with Premium on sale.

Revisit these answers when a host, request purpose, or background request changes. `grep -rhoE "https://[a-z0-9.-]+" --include="*.swift" Slackwater/` lists every one.

- **Privacy manifests.** `Slackwater/`, `SlackwaterWidgets/`, `SlackwaterWatch/` and `SlackwaterWatchWidgets/PrivacyInfo.xcprivacy` declare no tracking, no collected data, and the required-reason APIs each target uses: `UserDefaults` (`CA92.1`, and `1C8F.1` for the App Group) and file modification dates (`C617.1`). Every target compiles `ChsCurrentGate.swift`, which reads a file's modification date, so the files are identical. A new target needs its own copy: each bundle is checked on its own. Re-check them when a target starts using another [required-reason API](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api); App Store Connect reports a gap by email (ITMS-91053), not in the upload log.

## Accessibility Nutrition Labels

App Store Connect answers these per device. Mac shows the iPhone and iPad answers and needs none of its own; Apple Watch is answered separately. `accessibility` in the listing file holds the iPhone and iPad column, one flag per label, true only where it says Yes, and `asc.mjs accessibility --yes` publishes it for both. The Apple Watch column is entered in the App Store Connect UI. A label can be published only for a device with a live version, so nothing publishes before the first version is approved; after that, changes take effect without review.

Apple's [criteria](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/overview-of-accessibility-nutrition-labels) allow a label only if every common task can be completed with the feature: for Slackwater, the first-run tour, finding a station, reading and scrubbing a detail, favouriting, Downloads, Settings, and the purchase sheet. Claim only what the app does today. A wrong label is a support burden and a trust cost, and App Review can ask for it to be corrected (guideline 2.3). An omitted label costs nothing but the label itself.

| Label                        | iPhone and iPad | Apple Watch    | Evidence |
| ---------------------------- | --------------- | -------------- | -------- |
| Dark Interface               | Yes             | Yes            | The phone is dark-only (`UIUserInterfaceStyle: Dark` in `Slackwater/Info.plist`, `.preferredColorScheme(.dark)` on the root and sheets). Every watch surface draws on the dark canvas. |
| Captions, Audio Descriptions | Not applicable  | Not applicable | No audio or video. |
| Larger Text                  | Not yet         | Not yet        | The lead, its pad and the pills scale, and chart labels stay fixed by contract (`docs/scrubber.md` § 5). Station names, Downloads rows and the eyebrows clip, the pills stop at the first accessibility size, and the iPad sidebar is a fixed 320 points; #500. On the watch, list rows are a fixed height, the reading card shrinks its text, and the detail never scrolls. |
| VoiceOver                    | Yes             | Not yet        | The scrubber is one adjustable control with a dated spoken value and Next event, Previous event and Set an alert actions; icon buttons are named and section labels are headings, and the list and search reach every station the map shows. The audit covers four screens (#674), so the rest is a hand check on a device before publishing (#610). Known gaps: #498, #671, #673. The watch's complications and reading card are unlabelled; #672. |
| Reduced Motion               | Yes             | Yes            | Honoured for the sky's stars, every scrubber landing, the scale glide and the pill settle fade (`TimelineTests` and `ReduceMotionTests` tripwires); the watch's two animations and its stars check it too. A map pin recentres with a plain pan; #673. |
| Sufficient Contrast          | Not yet         | Not yet        | `AccessibilityAuditTests` measures rendered contrast on the list, the tide and current details and the Premium sheet; secondary text clears 4.5:1 on the dark grounds, and the sheet's printed example sets dark type on paper. Caption text over the sky (the header's region line, the lead's time) cannot reach 4.5:1 on the twilight-to-day band with any single ink (`ColourAndFormTests.testLeadInkClearsLargeTextContrastOnEverySky`); a design change, tracked in #499. Nothing measures the watch. |
| Differentiate Without Color  | Yes             | Yes            | Every state has a carrier besides its colour — distinct high/low glyphs, a direction arrow with a compass word, slack named in words, speeds printed at maxima — and `ColourAndFormTests.testEveryStateHasANonColourCarrier` pins each one (`docs/scrubber.md` §17, scenario 28). Stars, bells and checkboxes change shape and carry `.isSelected`. Watch complications read by shape on single-tint faces. Minor colour-only states (filter chips, the Downloads warning, map slack pins) are in #673. |
| Voice Control                | Yes             | Not applicable | Every control has a name: the platform audit's element-description check passes on the list, the tide and current details and the Premium sheet (`AccessibilityAuditTests`), and the hand check covers the rest (#610). Three names differ from their visible text; #673. watchOS has no Voice Control. |

Each "not yet" names the issue that closes it; [`scrubber.md`](scrubber.md) § 18 lists the scrubber's own remaining deviations. `AccessibilityAuditTests` runs on iPhone for every pull request and on iPad for pushes to `main`. Re-check this table whenever one of those issues lands, and every release: Apple asks for a re-evaluation with each update.

## Review notes

`reviewDetail` in the listing file: the contact and the notes App Review reads. The notes say that predictions are computed on-device, where the app is marked not for navigation, that location is optional, that no account is needed, and which Canadian stations fit an offline model and which download predictions. While Premium is on sale they also say what it unlocks and how to reach the purchase sheet, so the reviewer can test the purchase. The contact phone number stays out of the repo (`ASC_REVIEW_PHONE`, see [App Store releases](appstore.md)).

## In-app purchases

Two products, entered by hand in App Store Connect; `asc.mjs` does not push them. `Slackwater.storekit` mirrors them for Debug runs.

| Product          | Product ID                                     | Type                                                           | Family Sharing |
| ---------------- | ---------------------------------------------- | -------------------------------------------------------------- | -------------- |
| Premium Yearly   | `io.openwaters.slackwater.premium.yearly`      | Auto-renewable, 1 year, in the subscription group "Slackwater Premium" | Yes            |
| Premium Lifetime | `io.openwaters.slackwater.premium.lifetime.v2` | Non-consumable                                                 | No             |

### Localizations

Each display name is at most 30 characters and each description at most 45, and a change to either goes through review. The purchase sheet shows the display name beside the price in the device's language, using the available product localization. Other languages show the English name. The descriptions name what Premium adds in the app's own terms ("Alerts", "Favourites calendars", "Lock screen"), so the store and the sheet agree. Chart controls are left out to fit; the sheet and the listing description name them. Spanish and Dutch leave out the Watch to fit.

| App Store Connect locale | Premium Yearly        | Premium Lifetime       | Description (both products)                   |
| ------------------------ | --------------------- | ---------------------- | --------------------------------------------- |
| `en-US`                  | Premium Yearly        | Premium Lifetime       | Alerts, calendars, lock screen and Watch      |
| `da`                     | Premium årligt        | Premium livstid        | Varsler, kalendere, låseskærm og Apple Watch  |
| `de-DE`                  | Premium jährlich      | Premium auf Lebenszeit | Meldungen, Kalender, Sperrbildschirm, Watch   |
| `es-ES`                  | Premium anual         | Premium de por vida    | Alertas, calendarios y pantalla de bloqueo    |
| `fi`                     | Premium-vuositilaus   | Elinikäinen Premium    | Hälytykset, kalenterit, lukitusnäyttö, Watch  |
| `fr-CA`                  | Premium annuel        | Premium à vie          | Alertes, calendriers, écran verrouillé, Watch |
| `it`                     | Premium annuale       | Premium a vita         | Avvisi, calendari, schermata di blocco, Watch |
| `ja`                     | Premium 年間プラン    | Premium 買い切り       | アラート、カレンダー、ロック画面、Apple Watch |
| `ko`                     | Premium 연간 구독     | Premium 평생 이용권    | 알림, 캘린더, 잠금 화면, Apple Watch          |
| `no`                     | Premium årlig         | Premium livstid        | Varsler, kalendere, låst skjerm og Watch      |
| `nl-NL`                  | Premium jaarlijks     | Premium levenslang     | Waarschuwingen, kalenders en toegangsscherm   |
| `pt-BR`                  | Premium anual         | Premium vitalício      | Alertas, calendários, Tela Bloqueada e Watch  |
| `pt-PT`                  | Premium anual         | Premium vitalício      | Alertas, calendários, ecrã bloqueado e Watch  |
| `sv`                     | Premium årsabonnemang | Premium livstid        | Aviseringar, kalendrar, låsskärm och Watch    |

Before releasing Simplified Chinese, add the product names **Premium 年度订阅** and **Premium 终身版** in App Store Connect. Both use **提醒、日历、锁定屏幕和 Apple Watch** as their description.

The subscription group needs one localization, `en-US`, with the display name "Slackwater Premium"; without any, App Store Connect holds its subscriptions at Missing Metadata. Other languages fall back to it, and a brand name needs no translation, so the group has no other localizations. Apple refuses special characters in the name. The group shows the app's own name above it on the Manage Subscriptions page.

### Review information

The same screenshot serves both products: the purchase sheet with both products, their prices and the yearly term, Restore purchase, and the Privacy Policy and Terms of Use links. Shoot it on a 6.9" iPhone, the size of the listing's own screenshots. `SLACKWATER_SIMS` must name a simulator no other device shares:

```sh
xcrun simctl create "Slackwater IAP review shot" "iPhone 18 Pro Max"
SLACKWATER_SIMS="Slackwater IAP review shot" \
  SLACKWATER_ONLY=SlackwaterUITests/SettingsLayoutTests/testSupportSheetOpensAndClosesFromTheFooter \
  ./scripts/test.sh
```

It saves `support-sheet.png` in `build/shots/`. Shoot it again whenever the purchase sheet changes, and delete the simulator afterwards.

Review notes for Premium Yearly:

> Premium Yearly is a one-year auto-renewable subscription in the Slackwater Premium group. It unlocks lock screen widgets, Apple Watch complications, alerts, station calendars, and the option to turn off “Sun, moon, stars and planets” in Settings. Every tide and current prediction, the Watch app and the home screen widgets stay free.
>
> To buy: scroll to the bottom of the station list and tap Support Slackwater. Settings → Slackwater Premium → Support Slackwater opens the same sheet. It shows both Premium products with their prices and the yearly term, Restore purchase, and links to the Privacy Policy and Terms of Use.
>
> With Premium active, turn on a saved station in Settings → Slackwater Premium → Calendars, tap Set an alert under a station's timeline, or turn off “Sun, moon, stars and planets” in the Slackwater Premium Settings card. No account is needed.

Review notes for Premium Lifetime:

> Premium Lifetime is a one-time, non-consumable purchase. It permanently unlocks lock screen widgets, Apple Watch complications, alerts, station calendars, and the option to turn off “Sun, moon, stars and planets” in Settings. It is not shared through Family Sharing. Every tide and current prediction, the Watch app and the home screen widgets stay free.
>
> To buy: scroll to the bottom of the station list and tap Support Slackwater. Settings → Slackwater Premium → Support Slackwater opens the same sheet. It shows both Premium products with their prices, Restore purchase, and links to the Privacy Policy and Terms of Use.
>
> With Premium active, turn on a saved station in Settings → Slackwater Premium → Calendars, tap Set an alert under a station's timeline, or turn off “Sun, moon, stars and planets” in the Slackwater Premium Settings card. No account is needed.

## Before submission

- [ ] Screenshots uploaded. Apple takes 1–10 per device size. The required iPhone slot is "iPhone with Dynamic Island (medium display)", which accepts only 1206×2622 or 1179×2556; the 6.9" set (1320×2868) fills the optional large-display slot and is not scaled into the required one. A universal app needs the 6.3" iPhone and 13" iPad (2064×2752) sets, and the 6.9" set is worth adding. `SlackwaterUITests/AppStoreScreenshots.swift` shoots each from a pinned clock, location fix and favorites, so a re-run reproduces them:

  ```
  WALK=AppStoreScreenshots SHOT_DIR=/tmp/slackwater-appstore-raw/iphone-6.3 \
    SLACKWATER_SIM='iPhone 18 Pro' ./scripts/screenshots.sh
  WALK=AppStoreScreenshots SHOT_DIR=/tmp/slackwater-appstore-raw/iphone-6.9 ./scripts/screenshots.sh
  WALK=AppStoreScreenshots SHOT_DIR=/tmp/slackwater-appstore-raw/ipad-13 \
    SLACKWATER_SIM='iPad Pro 13-inch (M5)' ./scripts/screenshots.sh
  ```

  The raw walk captures currents on slack, a mixed tide mid-rise, the timeline parked at night, the nearby list, the map, and a crop of the free home-screen widget previews. Follow [App Store releases](appstore.md#per-release) to export the captioned set: currents, tides, widgets and Watch, night, nearby, map. Never upload the raw widget crop as a device screenshot. Do not imply navigation use; disclose Premium whenever a screenshot shows a paid feature. The iPhone 18 Pro shoots 1206×2622; the script's default, the iPhone 18 Pro Max, shoots 1320×2868. The captioned exporter handles portrait iPhone and iPad sets; Duo and Mac captures retain their separate workflows.

  The watch app makes an Apple Watch set required too. App Store Connect takes one watch size for every localization and scales it down, so shoot the largest, Ultra (422×514), from the same pinned clock, fix and favorites as the phone:

  ```
  WALK=WatchAppStoreScreenshots SHOT_DIR=/tmp/slackwater-appstore/watch ./scripts/screenshots.sh
  ```

  Four frames: the list where the wearer is, that place's tide, the crown scrubbed off now, and Deception Pass's current.

  The iPhone Duo set is optional and takes either screen's size: the cover (1398×2034) or the inner screen (2853×2007). The inner screen is the one worth showing, unfolded in landscape with the sidebar beside the detail. Unfold the simulator in Xcode's device view first and leave it open; the `scripts/screenshots.sh` header has both commands.
- [ ] The build checked on a Mac. Macs with Apple silicon are offered the iPad app, with no separate Mac build. Until someone clicks Verify Compatibility for the app (App Store Connect → Pricing and Availability → iPhone and iPad Apps on Apple Silicon Macs), the listing says "Not verified for macOS". Click it once a version whose Mac checks pass is live.
- [ ] Mac screenshots, only for a native Mac or Mac Catalyst version. The App Store Connect record holds a macOS 1.0 draft with five of them; submitting it needs a Mac build, which this project does not have, and that build would replace the iPad app on the Mac App Store. Apple accepts 1280×800, 1440×900, 2560×1600, or 2880×1800 ([specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/)). Run the installed Mac app, then use the guided capture session:

  ```sh
  ./scripts/mac-screenshots.sh --set
  ./scripts/mac-screenshots.sh --verify
  ```

  The script prompts you to choose each screen, resizes the normal Mac window before every capture, and saves five numbered PNGs in `/tmp/slackwater-appstore/mac`. It captures the actual running app, including its Mac sidebar and title bar. It uses live app state: the clock, location, favorites, selected dates, and map camera are not seeded. On Mac, choose a local place and scroll its detail to Nearby for frame four, keeping Favorites visible in the sidebar. Choose a nighttime schedule row or scrub the graph for frame three. Double-click the map to zoom, then click empty water to clear its preview card for frame five. Wait for reading updates and map tiles before confirming each prompt. Inspect the resulting images before uploading in filename order; `app-version.txt` records the captured version and build.

  `--size` only sizes the window; `--capture 02-tide` captures the current screen without prompting. `SHOT_DIR` overrides the output directory. The default sizes the window to 1280×800 points and exports 2560×1600 pixels on Retina. `MAC_PIXELS=1280x800` supports a non-Retina display; `MAC_PIXELS=1440x900` or `2880x1800` uses a 1440×900 point window. The main display must have room for the entire window. The script refuses full screen, ambiguous windows, wrong aspect ratios, and upscaling. Exports are opaque sRGB PNGs, with rounded window corners flattened onto a dark background and no window shadow.

  macOS requires Accessibility and Screen Recording access for the terminal or app hosting the script. Enable these under System Settings → Privacy & Security if denied. Run exactly one Slackwater app; `MAC_BUNDLE_ID` can select a particular running build when both the old `org.openwaters.slackwater` and current `io.openwaters.slackwater` identities are installed. Xcode command-line tools supply the Swift compiler; no additional packages or simulator are needed. Generated screenshots and helper binaries stay outside tracked source.

  Focused export checks cover alpha removal, native-size and downsampled output, invalid dimensions, and rejection of distorted or upscaled images:

  ```sh
  xcrun swiftc -D SCREENSHOT_TEST scripts/mac-screenshot.swift scripts/mac-screenshot-tests.swift \
    -o /tmp/slackwater-mac-screenshot-checks
  /tmp/slackwater-mac-screenshot-checks
  ```
- [ ] Station counts re-derived and rounded down, in every localization.
- [ ] Support URL `https://slackwater.xyz/support/`. Marketing URL `https://slackwater.xyz`.
- [ ] Both Premium products have complete metadata. Attach any first in-app purchase to the version in App Store Connect and submit there; `asc.mjs submit` refuses a submission holding purchases.
- [ ] Description ends with the Terms of Use and Privacy Policy links, and the Privacy Policy URL field is `https://slackwater.xyz/privacy/`.
- [ ] Accessibility Nutrition Labels answered against Apple's current criteria, claiming only the rows that are yes. Complete the device checks in #610 before publishing with `asc.mjs accessibility --yes`; Apple Watch labels remain a UI step.
