# The CHS data model — what Canada gives us, and what it doesn't

Standalone reference. Everything needed to reason about Canadian tide and current
data is here, because the deeper planning material lives in a private repo most
readers cannot open. If you are scoping work that touches Canadian coverage,
start here rather than reconstructing it from the source.

Facts are cited to the file that enforces them. When this doc and the code
disagree, the code is right and this doc is stale — fix it.

---

## 1. The one-sentence version

CHS publishes **point predictions at gauged stations**, served through IWLS as
time series. There is no gridded product anywhere in this pipeline, and nothing
CHS-published ships inside the app — Canadian stations are *identities* in the
bundle whose harmonic models are fitted on each user's own device from
predictions that user fetched.

Both halves of that sentence constrain more work than people expect.

---

## 2. What IWLS actually serves

| Series | What | Used for |
|---|---|---|
| `wlp` | water-level predictions, 1-minute native | tide ports — preview samples and full-model fitting on the `ChsTideFit.sampleMinutes` grid SlackwaterIWLS fetches |
| `wlo` | measured water levels | Premium detail loads up to 96 hours. List cards, station details and Home Screen widgets estimate the current height from the smoothed offset. |
| `wcsp1` | current speed predictions | current gates |
| `wcdp1` | current direction predictions | current gates — projected onto the flood axis |
| `wcp1-events` | CHS's own published slack/max events | **validation only**, never shipped |
| `/metadata` | station metadata incl. the flood/ebb axis | the gate's axis, fetched at fit time |

The app and its widgets look up the public tide station code and verify that the IWLS station and observation series match before using a reading. A saved fit for a different IWLS station shows predictions until the station is fitted again. List cards, the live chart, the headline and Home Screen widgets estimate the height after the last observation by adding the latest smoothed offset to the changing prediction. Settings → About → Data & attribution credits the Canadian Hydrographic Service. The app and its widgets accept good and unevaluated rows and skip suspect rows. See the [IWLS quality flag table](https://www.tides.gc.ca/en/web-services-offered-canadian-hydrographic-service) and [CHS data licence](https://www.tides.gc.ca/en/licence-agreement).

For predictions, the phone and watch use the MIT `SlackwaterIWLS` module for station resolution, chunk planning, HTTP pacing and retries, and sample decoding. The shared [IWLS fetching contract](https://github.com/openwatersio/slackwater/blob/main/docs/iwls-fetch.md) and its synthetic fixtures define compatibility across clients. `IwlsFetcher` configures the module’s persistent chunk cache, network kill switch, and UI-test fixtures; `ChsFitService` owns queueing, progress, and model persistence.

Stations are resolved by position: the nearest IWLS station serving the required series within 3 km of the registry position. Fits end at the station's local midnight and fetch newest-first chunks on an absolute seven-day epoch grid. The app passes `ChsTideFit.sampleMinutes` for `wlp` and `ChsCurrentFit.sampleMinutes` for current series to the client's resolution and grid filter; duplicate timestamps between chunks retain their fit weight.

`SlackwaterIWLS.IwlsChunkCache` owns chunk files, atomic writes, synchronization, migration, backup exclusion, expiry, and fetch-through behavior. The app selects its Application Support directory and requests cleanup or reset. Chunk-cache identities include the sample step. Complete epoch weeks with both exact endpoints are retained indefinitely; a nonempty response missing either endpoint is fetched again. Cache reads, replacements, and purges are serialized, and a complete positive week takes precedence over a later empty answer. Shared cache entries record Unix-millisecond endpoints and receipt time and validate their week and sample step on every read. Legacy raw arrays are reusable only for 15-minute requests after filtering and endpoint validation; legacy empty arrays are misses.

Successfully decoded empty weeks are remembered for 24 elapsed hours, including after a successful fit purges its positive chunks. Fitting retries reuse them until expiry. Online current windows bypass empty entries so a manual retry reaches IWLS. Successful fits prune entries that are already expired at cleanup time; a fresh entry can remain on disk after later expiry until another read, cleanup, or reset. Orphan-model cleanup also removes empty entries when the stored model supplies its IWLS ID. The first-run test reset clears the whole cache.

All of these are point series at a gauge. None is a field.

---

## 3. The licence architecture — the load-bearing section

This section documents the app's licence architecture. Source: [CHS online design §2](https://github.com/sailingnaturali/slackwater/blob/51648731c02addef265f4839c9632145be962ad0/docs/superpowers/specs/2026-07-21-chs-online-design.md#2-the-licence-architecture), preserved as an immutable citation. Bare `chs-online-design` references are indexed in [the docs README](README.md#archived-source-citations).

Live estimates use the same on-device approach as the fit. The device requests observations directly from CHS, smooths the offsets locally and discards the history when the view closes. Slackwater distributes neither observations nor calculated estimates to other users.

Three CHS clauses interact: **clause 3** bars anyone from handing us a finished
bundle, **clause 4** bars commercial derivatives, and **clause 10** permits the
user's own derivation. That yields three options, of which only one works:

| Approach | Who holds the data | Redistributed by us | Offline |
|---|---|---|---|
| Bundle CHS predictions | us, then everyone | yes — **violates clause 3** | yes |
| Derive via `chs-constituents` | the user, from their own fit | no — clause 10 | yes |
| **Fetch CHS predictions** | the user, from CHS directly | no — nothing is derived | cached only |

> "The third row is not a loophole. It is the ordinary case the licence
> contemplates: a person requesting Canadian tide predictions from the Canadian
> agency that publishes them. We ship a *client*."

So, structurally:

- **Identity only is bundled.** `Resources/chs-stations.json` (1,059 stations)
  and `Resources/chs-current-gates.json` (23 gates) carry name, region, aliases,
  position, timezone, pairings — and **no harmonic constants**.
  `Resources/chs-tombstones.json` is the same posture for stations that have
  since left the bundle: identity we authored, for a favorite that persists a
  bare id and would otherwise have nothing left to name it (issue #91).
  `Resources/station-successors.json` is the third identity file: it maps a retired id to the
  record that replaced it (`noaa/8218617` → `chs-mill-bay`), and saved favorites, requested and
  cancelled downloads are remapped through it on load.
  `Resources/unavailable-stations.json` is the posture for the third case —
  stations that never entered the bundle and never can, because upstream
  states their predictions are non-commercial (issue #401). Written by
  `gen-tides.mjs` as the complement of the commercial-use filter below, and
  limited to the 109 that are more than 50 km from anything we do ship: where
  the app has an answer, the fact that a licensed station also sits there is
  not the user's problem. The map draws them as empty rings, which open an
  explanation rather than a forecast.
- **Models are fitted per user**, from predictions that user fetched. A fitted `ChsModel` is stored locally and can be copied privately from the user's iPhone to their paired watch. Models and source predictions are never bundled or publicly re-served.
- CHS data is **not to be used for navigation**; the app says so in Settings and
  marks *"Predictions — not for navigation"* on every detail footer.

`ChsFitter` runs Neaps's native Swift/Accelerate fit for both tide heights and signed current velocities, evaluating astronomy at every sample. Tide ports fit `ChsFitter.tideBasis`, the engine's shared CHS tide recipe `ChsTideFit.basis`: the validated 23 constituents, without SA/SSA. Current gates fit `ChsFitter.currentBasis`, the engine's shared `ChsCurrentFit.basis`, which is the same 23 constituents; its recipe stamp prevents a changed recipe from reusing evidence measured on another fit. Recorded Victoria samples check coefficient parity against `@slackwater/engine` and prediction error on held-out data, including comparison with the frozen CHS fitter; recorded Dodd samples compare the 60-day provisional fit with the 210-day full fit on held-out data. The JavaScript artifacts live under `tools/chs-reference` for offline validation and field generation; they are not bundled with the app.

On iPhone, tide ports first cache seven elapsed days of official water-level predictions, beginning 48 hours before station-local midnight. The finite preview supplies the initial reading, curve, and sampled turns while the full model downloads. It does not make yearly claims, supply derived gates, or travel to the watch as a harmonic model. Preview files survive interrupted downloads and remain useful offline inside their coverage; invalid or expired coverage never permits extrapolation.

The 60-day tide window is not a download-time knob. A 35-day fit missed held-out CHS predictions by up to 121 cm, the safe floor is about 48 days, and the in-sample `rms` cannot see the failure. `ChsFitService.tideFitDays` reads `ChsTideFit.days`, so a change to the window lands in the engine with a benchmark run. [CHS tide validation](https://github.com/openwatersio/slackwater/blob/main/docs/validation/chs-tides.md) has the bar, the sweep, and the monthly benchmark.

A tide port's fit records `ChsModel.tideRecipe`: the engine's current-recipe stamp, which changes when a shared basis line's argument or nodal correction does, with the tide recipe's own window and sampling. A port whose saved fit has another stamp, or none, is outdated.

Refits are quiet. An outdated station counts as ready and shows its stored fit. `ChsFitService.nextRefit` fits it again only when no download is pending, online gates included, and the phone isn't in Low Data Mode, and it stops before its next series request when either changes. The watch has no Low Data Mode signal, so it refits whenever nothing is pending, asking the phone for a newer model first. A refit that fails for now records nothing, and only that station waits, for its backoff or a reconnection. One whose window CHS serves only in part fails for now too, so a fit from partial data never replaces a working one: `coversWindow` asks for nine in ten of the samples and no day without one. A complete week with a gap inside it stays in the chunk cache, so its refit keeps failing, at most every 15 minutes, until the window has moved past that week, even once CHS has filled the gap: up to about 67 days at a port and 217 at a gate with a 210-day window ([#1079](https://github.com/openwatersio/slackwater-ios/issues/1079)). One that fails for good, such as at a retired gauge, isn't tried again until the next launch.

A station whose download was cancelled is not fitted again. Cancelling leaves finished downloads alone, so the ordinary way into this is a gate cancelled in version 1.17 or 1.18, which downloaded gates with an earlier recipe's fit again from scratch. Making the station a favorite, or having it in the list's first rows or the chosen radius, makes its refit due from the next launch. Opening its page or ticking all currents does not.

The watch downloads and fits its own models through the same `IwlsFetcher`, `ChsFitter`, and `ChsFitService`. It queues up to six nearby tide ports and three fitted current gates within 150 km, plus synced favorites. A derived gate's favorite queues its reference port. Downloads run while the watch scene is active; interruption preserves cached chunks and any usable model, and returning to the app resumes the queue. Model replacement is atomic and checks cancellation before writing. The watch browser and search hide places until their model is stored. The list shows download progress separately, and early current models retain the ordinary download status until their full models land. Online gates are not prefetched on the watch because its detail requires a harmonic model.

Before fetching a missing model from IWLS, the watch requests the phone's saved model through Watch Connectivity. An active watch can wake the companion phone app in the background. Requests batch up to twelve places, waiting up to two seconds for activation and reachability and five seconds per batch reply. Missing models are remembered for the active watch session; returning to the app or a newly reachable phone allows another attempt. An unavailable phone is retried after thirty seconds. Jobs added during a fit also check the phone before downloading. Unreachable phones, missing files, invalid replies, and timeouts fall back to the watch's own download. Only bundled tide ports and fitted current gates with supported, complete models are accepted; online windows and provisional current models are not transferred. An existing ready watch model is retained, and an outdated phone model never replaces a full model the watch already has. It does replace a 60-day answer. Imported models are saved atomically, mark their queue job ready, reload widgets (an outdated one is still fitted again on the watch), and refresh the list and details through the same model revision as a local fit. Scene cancellation prevents a late reply from being imported.

Watch details offer Open on iPhone through Handoff, carrying the place's station ID to the phone's existing deep-link route. The user accepts it in the iPhone app switcher; the watch cannot force the phone app into the foreground. Handoff needs the usual Apple account, proximity, and enabled-Handoff conditions.

Watch downloads attempt HTTP requests directly through `URLSession`, which waits for connectivity and bounds each resource wait to five minutes. Transient failures use the queue's retry backoff; activating the watch app clears that delay for an immediate attempt. `NWPathMonitor` cannot gate these requests: [Apple TN3135](https://developer.apple.com/documentation/technotes/tn3135-low-level-networking-on-watchos) specifies that ordinary watch apps receive an unsatisfied low-level path even when HTTP networking is available. The simulator does not enforce that restriction, so regression tests inject an unsatisfied path while serving recorded CHS responses. A visible app on the idle, always-on screen can have an inactive scene; downloads pause until the user wakes the watch and activates the app.

### This pattern does NOT generalise — the rule, and why

Fetch-don't-bundle looks like a general answer to any restrictively licensed
dataset. It is not, and the reason is precise:

> **It works because DFO operates IWLS as a public service the device can query
> directly. It is available for _services_, never for _static datasets_.**

A bulk file — a WebTide mesh, an ADCIRC tarball, a registration-gated TPXO
download — has no equivalent endpoint. Getting it onto devices means *we* host
it, which is exactly the distribution the licence covers. #99 investigated the
field question and hit this wall; see §6.

### The commercial-use gate is already enforced in the build

`tools/gen-tides.mjs` filters on `license?.commercial_use === true` and
re-asserts it on output, because this app is sold under the GPL (About: "Slackwater is open
source: this app under GPL-3.0, the prediction engine under MIT"), a copyleft structure that
holds together with paid distribution. **Non-commercial terms
are a hard stop by a rule that already ships**, not a judgement call. Unknown
terms are worse than "no" — silence is not permission.

### The other sources, and why they behave differently

- **NOAA** — public domain. 3,265 tide stations and 2,572 current stations (harmonic or
  subordinate-offset) ship with full constituents, offline from first launch.
- **TICON-4** — the CC BY 4.0 half ships, 1,383 stations; the ones in Canadian water CHS does
  not gauge are the gap-fills `tools/gen-tides.mjs` counts in its census line. Attribution is in
  Settings. **This is the precedent for bundling third-party harmonic constants** — see
  `tools/gen-tides.mjs`.
- **DMI** (216), **JMA** and **JHOD** (70 and 20), **LINZ** (56) and **Kartverket** (33) tide
  gauges ship the same way, each credited in About.

Counts are the bundle at the time of writing; `tools/gen-tides.mjs` prints the census when it
runs.

  The non-commercial half's CONSTANTS can never ship, and none do. Its
  IDENTITY does, for 109 of those stations: name, region and position, with no
  harmonic data, so the map can explain an absence instead of leaving a hole
  (issue #401, `unavailable-stations.json`). Displaying a name to say "there
  is a station here we may not serve" is not a use of the predictions the
  licence restricts — but it is an attribution obligation, paid in Settings
  beside the CC BY 4.0 line.

---

## 4. The current data sources

NOAA currents ship bundled harmonics or subordinate offsets. CHS currents use the database's curated `chs_fit` disposition; `tools/chs-current-gates.mjs` (`currentGate()`, written out by `tools/gen-chs-gates.mjs`) carries its window, bound, recipe stamp, online-miss context and magnitude note into the app. Every curated gate remains findable, including Arran Rapids. A gate without measured fit evidence and without a derived reference is online.

Fitted gates use `ChsCurrentFit.basis` and `ChsCurrentFit.project` over their measured 60- or 210-day window. Final gates show plain readings. Phone cards and details retain approximate readings for bounded gates and quote their year-round slack bound without download wording or progress. The watch detail sheet quotes the bound; watch rows, widgets, alerts and Siri keep their existing presentation, with follow-up [#852](https://github.com/openwatersio/slackwater-ios/issues/852). A 210-day gate offers a provisional 60-day answer only when its evidence explicitly supplies `provisionalSlackMinutes`; the remaining download continues while that answer is visible.

Online gates fetch official CHS predictions on demand, covering about a month per download. They retain speed and direction as well as the signed flood-axis projection: the chart uses the projection, while readings and comfort windows use the full vector. Older axis-only cached blocks cannot establish full speed or true slack. The app shows their signed-axis magnitude as an approximate axis speed on the list and detail, without using them for comfort windows or slack events. They remain in Downloads and are queued for a full-vector refresh when online until today is covered; a partial refresh keeps axis-only samples outside the new vector range. Widgets and shortcuts wait for a full-vector download. Their explanation combines a translated water-context sentence with the measured failing clause, in the user's speed unit where relevant. Only online and derived gates carry a sourced magnitude note.

Malibu Rapids derives slack timing from a reference tide port and fixed high/low lags. It has no speed, axis or current constituents.

## 5. What "validated" means here

[The engine's validation record](https://github.com/openwatersio/slackwater/blob/main/docs/validation/chs-currents.md) defines the shipping recipe and year-round measurement. [CHS current validation](https://github.com/openwatersio/chs-current-validation) publishes the evidence cited by each database disposition. Both the fit inputs and the reference events are CHS predictions; the bound measures agreement with CHS, not weather or observed water.

Final fits pass quarterly median limits of 15 minutes for slack, 20 minutes for extremum timing and 0.5 knots for peak speed, with no missed or invented slack or reversed axis, and a year-round worst slack error at most 30 minutes. Bounded fits meet the same clauses with worst slack error over 30 and at most 45 minutes, rounded up to five minutes for display. Other gates use official online predictions. Demotions follow the first failing grid point; promotions require the published margin on two consecutive grid points.

A stored current model is usable when its window is the full measured window, or the 60-day answer that gate explicitly offers, and its recipe either matches the gate's evidence or is one of the earlier recipes `supersededCurrentFitStamps` lists. A fit from an earlier recipe is outdated: it stays in use until a quiet refit replaces it, and the 60-day answer never replaces a full one. The oldest recipe's phase convention is translated on read.

An outdated gate fit is slightly less accurate than its published bound describes, so a bounded gate states a bound five minutes wider until it is fitted again (`ChsFitService.slackBound`). The exception is an outdated 60-day provisional answer, which states its usual provisional bound.

`tools/recipe-drift.mjs` measures the change. It fits synthetic water with an older `@slackwater/engine`, then predicts with both engines, translating phases as the app does. Its currents are all 109 stations near the Salish Sea with an M2 of half a knot or more, and its tides the 14 ports with the largest M2. Fits from 1.0.0-beta.11 (stamp `8f85912ce223`) and from 2.0.0-beta.0 (`bb3c78ac6991`) give the same figures under 2.0.0 (`48f95712b65b`).

On 210-day fits, which every bounded gate uses, slack moves by 0.20 minutes at the median and 2.16 at the 99th percentile. The five minutes cover all but 133 of 110,253 slacks, so they are an allowance, not a limit. Most of the rest are at stations with strong diurnal tides, and the largest moved by 19 minutes, or 65 on a 60-day fit. Over both windows, 11 of 220,620 slacks disappear and 325 appear. Tide highs and lows move by 0.21 cm at the median and 0.94 cm at most over three years, and by 3 minutes at most. None of this is measured against CHS's own predictions, and a tide fit without a stamp may come from an engine that is not measured here.

Active Pass, First Narrows and Seymour Narrows are final on a 60-day fit and state no bound, so nothing on screen shows the extra drift while their fit is outdated. On 60-day fits, slack moves by 0.20 minutes at the median and 2.23 at the 99th percentile. Of 110,356 slacks, 161 move by more than five minutes, and the largest by 65. That one is at Gig Harbor Entrance; these figures are for the 109 synthetic stations, not for the three gates.

Unstamped current models and models without a recorded fit window are never reused: they refit once (`usableModel`). The pinned stamp is checked against the measured recipe fixture by test, not inferred. A changed bound on the same recipe needs no refit. Moving online removes the fitted model and its chunk cache; moving back to fitted removes downloaded online windows.

---

## 6. Current fields and their limits

IWLS publishes predictions at stations, not a gridded velocity field. Interpolating between stations would paint calm water through unmodeled passes and spread narrow-channel currents across unrelated open water. The map must leave unsupported water without a current claim.

The app's current-field data has two sources:

- The [fill pipeline](../tools/fill-pipeline/README.md) fits SSCOFS surface u/v independently and ships only certified speed-fill elements. A station passes when its best scoreable element has median peak-speed error ≤ 0.5 kn. Extrema below 0.75 kn are unscoreable. An element's nearest scoreable station must pass and lie within 3 km; a nearer failed station masks it. Record sensitivity at 2, 3, and 5 km. Final fits require R² ≥ 0.8 on both axes. The JavaScript reference fitter decides survival; NumPy fits are prefilters and sizing estimates.
- The [patch pipeline](../tools/patch-pipeline/README.md) uses bathymetric cross-sections and a validated station to bound a local speed-and-direction field. Its committed [certification record](../tools/patch-pipeline/passes/CERTIFICATION.md) records retained geometry and rejected passes. Patch magnitude is depth-averaged and subject to the documented placement, datum, and phase limitations.

Both provide speed context. Slack timing and transitability belong to the station prediction and its validated windows. The field ramp contains no green. Missing or rejected elements remain absent, never calm, and interpolation must not paint across certification boundaries. Keep raw-source and derived-bundle provenance with the generated resources; a model refit is a release decision.

The [SSCOFS validation harness](../tools/sscofs-validation/README.md) records why speed certification is distinct from timing certification: none of the 53 scoreable stations in its 60-day box experiment passed all five current-fit bars. A fine-looking mesh is not proof of slack accuracy. Dodd Narrows is a negative control: a throat about 60–80 m wide is below the resolving scale of roughly 500 m elements. A model field cannot overrule CHS's current predictions there. The Dodd map arrow and any patch anchored to an online gate use cached CHS predictions, with no flow outside the downloaded samples. The Dodd point arrow follows the downloaded full vector; fitted gates use their published flood or ebb bearing. Patch cells use the station-axis projection and their own bearings. A zero vector has no arrow, and a patch is omitted when its anchor has no known direction.

## 7. Consequences that keep catching people

The practical list. Each of these has cost someone time.

- **Any analysis over "all stations" silently excludes Canada.** CHS carries no
  constants until a model is fitted, so a sweep over the bundled data is a sweep
  over NOAA and TICON only. `tools/ramp-domain.mjs` reports a maximum current of
  ~10 kn; Sechelt Rapids runs ~16 and is simply not in the sample.
- **Zero of the 23 gates carry a flow axis in the registry.** It arrives with the
  fit or the fetched window. Anything drawing direction has staged availability
  and must degrade honestly — `chsPinStates` (`MapPinState.swift`) already models
  this: a station the sync has not reached is absent and draws neutral.
- **Online gates never join the fit queue.** They download through their own
  serial prefetch (`prefetchOnlineGates`), one gate at a time, with their own
  fetch state and retry backoff, so the fit queue's job states do not apply. A
  gate a caller is about to fetch, from a tap or as the follow-up for today after
  another week, is held (`onlineHolds`). It counts as work until it is covered or
  the caller's work ends. It stays out of the prefetch queue meanwhile, and goes
  back in when the hold ends if the prefetch wanted it, unless it is waiting out
  a retry backoff, whose timer queues it.
- **A derived gate resolves only when its reference port is fitted** — it has no
  model of its own.
- **A fitted harmonic model does not expire**, though a new engine recipe makes it
  outdated and due a quiet refit; a fetched online window does expire, and
  expiry there is a *coverage* question (`ChsOnlineWindow.covers`), not a
  staleness heuristic. Refresh is one too: while online, a gate whose block
  covering today reaches less than a full fetch ahead refreshes at most once a
  station-local day while the app runs (`ChsOnlineStore.needsRefresh`,
  `ChsFitService.onlineRefreshDue`; the marker is in memory, so a relaunch can
  try once more). That refresh is quiet: it counts as ready, requests no
  background processing, and a failure records nothing and waits for the next
  day. In Low Data Mode the daily refresh is skipped; a station with no block
  for today still fetches. Blocks older than 60 days (`Timeline.onlineRetentionDays`)
  are pruned on save; there is no forward cap. The card and the Station details
  show how long the download lasts as a date — "Through *Mon d*", or
  "Offline through *date*" — and read "Expired" only once the whole last
  station-local day has passed ([detail.md](detail.md) §7 and `onlineDownloadValidity`).
- **Canada is roughly 4.4 hours of politely paced IWLS requests** if you fetch
  everything; the request budget is scarce and shared (`ChsFitService.swift`).
- **Fetch-don't-bundle is not a general licence workaround.** It applies to
  queryable services, never to static datasets (§3). This has already been
  mistaken for a generalisable pattern once, in #99.
- **An absent gate is honest; a wrong one isn't** (#9). Any future data source is
  a backdrop that yields to validated stations, never a source competing with
  them — and absence renders as *neutral*, never as calm (`MapScreen.swift`).

---

## 8. Where the numbers live

| Thing | File |
|---|---|
| CHS station identity (1,059) | `Slackwater/Resources/chs-stations.json` |
| Identity for stations that have LEFT the bundle (31) | `Slackwater/Resources/chs-tombstones.json` |
| Retired id → replacement record | `Slackwater/Resources/station-successors.json` |
| Identity for stations that may NEVER ship (109) | `Slackwater/Resources/unavailable-stations.json` |
| CHS current gates (23: 7 fitted, 16 online) | `Slackwater/Resources/chs-current-gates.json` |
| Derived gates (1) | `Slackwater/Resources/chs-gates.json` |
| Bundled tide stations (5,043: NOAA, TICON-4, DMI, JMA, JHOD, LINZ, Kartverket) | `Slackwater/Resources/stations.tcdb` (reviewable copy `stations.json`) |
| NOAA current stations (2,572) | `Slackwater/Resources/currents.tcdb` (reviewable copy `currents.json`) |
| Fitted models, online blocks and tide previews | App Group container, `ChsModels/{id}.json`, `-current.json`, `-online.json`, `-online-v2`, `-tide-preview.json` (moved once from Application Support) |
| Chunk cache and the 7-day IWLS station list cache | Application Support, `ChsChunks/` and `IwlsStations.json` (backup-excluded) |
| Regeneration | `cd tools && npm install && npm run build:data` |
| Fit validation criteria and evidence | `docs/validation/chs-currents.md` |
| Peak-magnitude distributions | `tools/ramp-domain.mjs` |
