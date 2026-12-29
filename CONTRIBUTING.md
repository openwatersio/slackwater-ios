# Contributing

Slackwater is a tide and current app that runs its predictions on the device. Bug reports, data corrections, and pull requests are all welcome.

Every change follows the org-wide [rigor rules](https://github.com/openwatersio/.github/blob/main/docs/agents/rigor.md). The first of them: when something fails or looks wrong, find the cause and fix it there instead of working around it.

## Getting started

You need **Xcode 27** or later (the app targets iOS 26). Open the committed project:

```sh
open Slackwater.xcodeproj
```

If this checkout previously used XcodeGen, remove only the obsolete `Slackwater.xcodeproj/project.pbxproj` before opening it. Xcode rejects a project containing both `project.pbxproj` and `project.xcproj`. When checking a commit from before the native project was committed, run `xcodegen generate` after checkout; when returning to a current commit, remove that generated `project.pbxproj` again.

`Slackwater.xcodeproj/project.xcproj` is the source of truth for targets, package requirements, localizations, and build settings. Shared schemes and each app or extension's `Info.plist` are committed too. Xcode 27 reads the JSON format; Xcode 27.2 or later can edit its format through the project inspector. No project generator is required.

Add and remove files through Xcode, or update the JSON file's `files` tree and `target-membership` entries. A file on disk alone is not compiled or bundled. `ProjectTests` checks source and resource membership for each primary target, shared versions and plist substitutions, deployment floors, Premium compilation conditions, and Release signing profiles. Keep the shared resource lists aligned with `bundled(...)` and database accesses in sources compiled for the widgets and watch. Shared portable sources and station resources need membership in the phone, phone widget, watch, and watch widget targets; keep the widget resource lists narrow rather than bundling the entire Resources directory. The phone widget and the watch also need the station index, and the watch its own phone-shared UI sources. Preserve resource folder references and their copy behavior when adding generated bundles.

The JSON format permits trailing commas. On macOS, use `plutil -convert json -o - Slackwater.xcodeproj/project.xcproj` when a tool needs strict JSON. Commit `project.xcworkspace/xcshareddata/swiftpm/Package.resolved` with dependency changes; keep the fitting validator's engine revision aligned. User state under `xcuserdata` stays ignored.

The `SlackwaterDatabase` exact package requirement must match `@slackwater/database` in `tools/package.json`, because the app reader and generated databases must use the same format. In the phone Info.plist, keep background task identifiers derived from `$(PRODUCT_BUNDLE_IDENTIFIER)`; the complete iPad orientation set is required for multitasking validation. The launch background asset and `Palette.swift` must use the same canvas color.

Project-level `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` apply to all four shipping bundles. Each committed Info.plist substitutes those settings for its bundle version fields. Keep `MARKETING_VERSION` above 1.0 until the accidental 1.0 TestFlight train is retired, and keep `manageAppVersionAndBuildNumber` set to NO when exporting (see [TestFlight](docs/testflight.md)). Every shipping target has its own manual Release signing profile; Debug signing is automatic. The iOS and watchOS deployment floors are 26.0, and `PREMIUM_ENABLED` must be present in both Debug and Release compilation conditions.

Build and run the `Slackwater` scheme. There is no other setup — the app ships its station data, so it works offline from first launch.

All app and test targets use Swift 6 language mode. Keep UI-owned state on `MainActor` and prediction work off it. Values passed to background work should conform to `Sendable`; any `nonisolated(unsafe)` boundary needs a comment explaining the synchronization or thread-safety guarantee.

Changing the bundled data additionally needs **Node 24** (declared in `mise.toml`) and a `npm install` in `tools/`. CI reads the same file with `actions/setup-node` and `node-version-file: mise.toml`.

## Trying a first launch

Deleting the app from a simulator does not give you a first launch: the simulator keeps the location permission, the App Group defaults (favorites and recents), and iCloud. Erase a dedicated simulator instead, then build and run onto it:

```sh
./scripts/first-run.sh                            # erases and boots "SW First Run iPhone 17"
./scripts/first-run.sh "iPad Pro 11-inch (M5)"    # the same for any device type
```

An erased simulator is signed out of iCloud, so it starts with no favorites. Each of these is worth its own run: answering the location prompt both ways, Location Services switched off in Settings, and Features ▸ Location ▸ None.

For quick iteration on the first launch itself, the `Slackwater First Run` scheme relaunches into first-run state without erasing anything. It clears the launch location ask, the tour, recents, favorites, and downloaded CHS models on every launch. Location is left real, so the permission prompt only appears on a simulator that has never answered it.

## Running the watch app

Run the `SlackwaterWatch` scheme on a watch simulator; the phone schemes cannot deploy to a watch. Its UI tests run the same way, `xcodebuild test -scheme SlackwaterWatch -destination 'platform=watchOS Simulator,name=<watch>'`, under the [worktree test lock](#local-test-runs). `-locDenied` skips the location prompt, as on the phone.

Local Watch UI tests seed the scrub position for the return-to-now checks because apps in some watchOS simulator builds ignore the Digital Crown: the 27.2 beta `24S5091f` does, and the 27.2 release `24S118` does not ([#1070](https://github.com/openwatersio/slackwater-ios/issues/1070)). `xcrun simctl runtime list` shows which you have. CI and its retry exercise the Crown gesture. Set `TEST_RUNNER_SLACKWATER_WATCH_REAL_CROWN=1` on the local `xcodebuild test` command to exercise the gesture there too.

The watch targets do not extract strings (`SWIFT_EMIT_LOC_STRINGS: NO` in `Slackwater.xcodeproj/project.xcproj`), because extracting from the watch alone would drop the translator comments that only the phone's code supplies for shared keys. Building the watch scheme therefore leaves `Slackwater/Localizable.xcstrings` untouched, and a new watch string goes into the catalog by hand.

## Running on the iPhone Duo

The `iPhone Duo` simulator (iOS 27.1 and later) boots folded, on its cover screen. Only Xcode's device view can fold, half-fold, or unfold it. `simctl` has no fold control, and powering the panels on and off with `simctl io <udid> screenConfig` crashes SpringBoard. XCUITest has no fold API either, so fold behavior has no UI test; check it by hand in Xcode.

- The status bar sits in a rail on the right edge in every posture, which gives the app a trailing-only safe-area inset. Unfolded, the app runs landscape in the split layout, with the sidebar as a leading inset.
- `simctl io <udid> screenshot --display=1` captures the cover screen and `--display=3` the inner screen. The inner screen's captures are the panel's portrait framebuffer, so rotate them (`ffmpeg -vf transpose=1`) before reading them.
- `recordVideo` records one display per device at a time, so record the inner screen while someone folds it in Xcode. The recording is variable-frame-rate and writes no frames while that panel is dark, so find the folds from packet times (`ffprobe -show_entries packet=pts_time`) rather than by scrubbing through it.
- The simulator does report the hinge through `UIHingeInteraction`: the angle runs from 0 (closed) to π (flat) at about 30 Hz. Its fold control jumps between postures, though, and goes quiet for about 0.67 s at the switch to the inner screen, so judge how anything that follows the hinge feels on a device.
- `xcrun simctl launch --console-pty <udid> io.openwaters.slackwater` streams the app's `print` output while you fold.

## Screenshotting a deep-linked screen

`xcrun simctl openurl` with a `slackwater://` link (for example `slackwater://premium`, which opens the Premium sheet) raises a system "Open in “Slackwater”?" prompt that nothing on the command line can accept. The prompt stays up and covers later screenshots.

Use a throwaway UI test instead. Subclass `ScreenshotTestCase`, launch with `testArguments(["-locDenied"])`, open the link with `XCUIDevice.shared.system.open(url)`, then tap `XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]` for as long as it exists. Run only that test with `-only-testing:`, passing `TEST_RUNNER_M1_SHOT_DIR` for the screenshot, and under the [worktree test lock](#local-test-runs). Delete the file and its project membership before committing.

## User-facing copy

Use familiar terms such as tides, currents, and places in prominent headings, buttons, and permission copy. Reserve “station” for a specific data source or an example whose meaning is clear from context; new users should not need to know how predictions are measured.

Never write “scrub” in a string the reader sees — titles, coach marks, labels, accessibility labels. It is a developer word for the gesture, not a word people know. Say “swipe to see more”, “move through time”, or name the result instead. Code identifiers and these docs keep it. Before pushing copy near the timeline, grep `Slackwater/` for `scrub` inside string literals.

Use the SF Symbol `sparkles` beside Premium labels, headings, and purchase options. Keep the icon separate from localized text; compact widgets can use “Premium” alone as the label.

## Localization

The Xcode project’s supported localizations define the app’s shipping languages. Include translations in the same pull request as any new or changed copy, including accessibility labels and system notifications. Use SwiftUI's localized string APIs or `String(localized:)`; plain Swift strings passed to system APIs are not localized automatically.

Update `Slackwater/Localizable.xcstrings` with translator context and complete translations for every supported locale. Permission prompts live in `InfoPlist.xcstrings`, shared with the watch; Siri invocation phrases live in `AppShortcuts.xcstrings`. Preserve format placeholders and Siri's `${applicationName}` token, add plural variants where the wording requires them, and remove unused keys when deleting copy. Review the catalog diff for missing translations, then build and review the affected screens. Maintain language-specific UI tests for paying markets and review layouts on a best-effort basis for other markets. English fallback is not a completed translation.

Building a phone scheme in Xcode extracts strings into the catalog, which is how a new key first appears; `xcodebuild` emits the `.stringsdata` but leaves the catalog untouched, so a change made from a terminal adds its entries by hand and lets `scripts/localization.py` list what is missing. Write a hand-added entry's locales in alphabetical order, the order Xcode itself writes. An entry stored the other way round is re-sorted by the next build, and a handful of them turns an ordinary review into a thousand-line diff carrying no content change. Place the entry itself where Xcode would: keys are in byte order (plain Swift `<` on the key string), so insert the new key before the first existing key that sorts after it and leave every other entry where it is. Do not load the catalog, sort it, and write it back, even with the same separators and indent: a general-purpose sort orders some keys differently from Xcode, and the result is a thirty-thousand-line diff that moves every entry and changes none. A check that the diff holds only additions, `git diff -- '*.xcstrings' | grep '^-'`, should print nothing but the file header.

Builds also rewrite the catalogs when no copy changed. Xcode reorders fields and plural variants within an entry, drops the final newline, marks keys `"extractionState" : "stale"` when the branch is behind `main`, and a watch build sets `CFBundleName` in `InfoPlist.xcstrings` to `SlackwaterWatch`. None of that is a content change, so `scripts/localization.py` passes it and only review catches it. Before committing, run `git diff --stat -- '*.xcstrings'`. If your change adds, edits, or removes no copy, revert the catalogs with `git checkout -- '*.xcstrings'`. If it does, stage only your own entries with `git add -p`. The revert takes your hand-added entries with it, so a script that runs a build and then reverts the catalogs to clean up after it throws your own work away; stage the entries first, or add them after the last build of the run.

The macOS build lane runs `python3 scripts/localization.py` before compiling the app. It copies the current project and sources, including local edits, and exports keys for the phone, widgets, and watch using empty catalogs in that copy. Missing or stale keys, missing or unfinished translations (including plural variants), and changed format arguments or Siri app-name tokens fail the check. Only `shouldTranslate: false` exempts an entry. Translation locales come from `localizations.supported` in `Slackwater.xcodeproj/project.xcproj`, excluding `Base` and the development language. Export diagnostics are saved to `build/localization-export.log`. The small fixture check runs with `python3 scripts/localization.test.py`.

## Running the tests

One test plan, driven by `scripts/test.sh`. Fixture preparation requires Node 24;
no npm install is needed for it.

```sh
./scripts/test.sh          # offline unit + UI tests, iPhone. Use while iterating.
./scripts/test.sh --full   # offline, both reference simulators.
./scripts/test.sh --unit   # unit target only, one simulator.
./scripts/test.sh --live   # live IWLS smoke only, one simulator.
```

Routine modes validate and reuse the committed `SlackwaterTests/Fixtures/iwls-recording.json`, including on fresh CI runners. They never download test data. To update the recording explicitly, run `node scripts/iwls-fixtures.mjs refresh` and review the resulting Git diff. `SLACKWATER_FIXTURE_DIR` can supply a different recording for the offline `prepare` command to stage. Missing or corrupt recordings fail validation.

`--live` is the separate compatibility smoke for the real IWLS service. It does
not use the recording. `--full` stays offline and is the pre-release suite.

Every `xcodebuild` invocation, by hand or by script, needs `-clonedSourcePackagesDirPath build/SourcePackages`. The Studio CI jobs are the exception: they use a per-slot cache under `~/Library/Caches/slackwater-ci/`, because `build/` is cleaned every job.

Tests for the bundled data are separate and fast: `cd tools && node --test`. (`npm test` regenerates everything first, including the generator that needs network access.)

### Local test runs

Local test runs share this Mac with other worktrees and sessions, and, when CI takes the Studio path, with up to two CI jobs on devices of their own, by default (see [CI](#ci) below); the hosted path runs on GitHub-hosted runners. Runs in different worktrees run at once: each takes only its own `build/xcodebuild.lock`, and overlapped runs on their own devices do not kill each other (measured; `scripts/test.sh` has the numbers and the history). Overlap makes UI waits ~2× slower, which the script's `TEST_RUNNER_SLACKWATER_PERF_SCALE` default absorbs; if a test fails only under overlap, re-run it alone to check whether the wait budget is responsible. What the script cannot tell you:

- **Run the shard you touched, not the suite.** CI's shard variables work locally: `SLACKWATER_ONLY=SlackwaterUITests/DetailAndScrubTests ./scripts/test.sh` is ~8 minutes against 17 for the fast run. `--full` is 65 minutes and holds the worktree's lock for all of it; it is the pre-release check, and every push to `main` runs it in CI, on the Studio or the hosted runners, so it is not a local gate for a PR.
- **Compile-check before (and instead of) the suite** — a minute versus fifteen, and it takes only this worktree's lock, so another worktree's test run never blocks it:

  ```sh
  mkdir -p build && lockf -t 0 build/xcodebuild.lock xcodebuild build-for-testing \
    -project Slackwater.xcodeproj -scheme Slackwater \
    -destination 'platform=iOS Simulator,name=iPhone 17' \
    -derivedDataPath build/DerivedData \
    -clonedSourcePackagesDirPath build/SourcePackages
  ```

  `lockf -t 0` fails immediately if a test run holds this worktree — wait, never force it. `-derivedDataPath build/DerivedData` is the path `scripts/test.sh` builds into, so the suite that follows is incremental; without it the build lands in `~/Library/Developer/Xcode/DerivedData` and the suite rebuilds from scratch.

- **The first `xcodebuild` in a new worktree can hang silently.** SwiftPM downloads MapLibre's xcframework and reads github.com credentials from the login keychain, which raises a macOS permission dialog that a detached shell has nowhere to show. `sample <xcodebuild pid>` shows `SecItemCopyMatching` under `BinaryArtifactsManager.download`. Don't wait it out: hand the command to the human to run in their own terminal and choose Always Allow. Seeding `build/SourcePackages` from a sibling worktree doesn't avoid it, because `workspace-state.json` records absolute paths.
- **One package path per worktree.** Pointing `-clonedSourcePackagesDirPath` at another checkout's `build/SourcePackages` and back re-copies MapLibre's headers, and the next build fails with "MLNShapeSource.h has been modified since the module file … was built", which is not a code error. Delete that worktree's DerivedData after confirming its `info.plist` `WorkspacePath` names the worktree.

- **`scripts/test.sh` writes screenshots to the worktree’s `build/shots/`.** Set `SHOT_DIR` to override the destination. Relative paths start at the worktree root. A bare `xcodebuild` uses `/tmp` unless you set `TEST_RUNNER_M1_SHOT_DIR`. For anything visual, open the screenshot.
- **Read the result bundle, not just the exit code** — `build/results-$MODE-$sim.xcresult`. A run killed by contention reports "Test crashed with signal kill" with zero assertion failures; a bundle with no `Info.plist` means the run died mid-write.
- **A `scripts/test.sh --live` smoke that fails under load may pass alone.** Routine suites are offline; re-run the live selection before blaming your change.
- **"Timed out trying to boot simulator after waiting 60.00s" is a stale simulator viewer, not your code.** `killall DeviceHub 2>/dev/null || killall Simulator` clears it and is safe while headless tests run — the app is only a viewer.
- **Shut down every simulator you boot** (`xcrun simctl shutdown <udid>` — never `shutdown all`; another session may be mid-test on its own device).
- Local test devices now end in a 12-character worktree path hash. To reclaim an older device named `Slackwater <type> · <worktree>`, find its exact UDID with `xcrun simctl list devices` and confirm with anyone using that checkout name that the device is idle. If it is booted, run `xcrun simctl shutdown <udid>`, then remove that device with `xcrun simctl delete <udid>`.

### Source-wide checks

Several unit tests walk every app source through `appSources()` (`SlackwaterTests/TestSources.swift`) and fail on banned text, so a brand-new file under `Slackwater/` trips them while changing nothing that exists: `TimelineTests.testNoSourceFileSpellsATwentyFourHourPattern` (no `HH:mm` — one clock, use `chartTime`), `TypeScaleTests` (retired fonts; `formatHeight(`, `formatSpeed(`, `formatNm(` and `cardTime(` must sit near `monospacedDigit()`), `ColourAndFormTests` (no `Color(hex:)` outside Theme), `HeroChromeTests` (no material imitation of glass), `AppClockTests` (no `timeIntervalSinceNow`, and a default spelled `: Date = .now` or `: Date = Date()` is `appNow()` instead — one clock, which a test launch can pin; a line naming `CLLocation` is exempt, since the system stamps those on the real clock). Run those five classes alongside your own when you add a file; they are unit tests and take seconds.

Never baseline a suspected-flaky failure by stashing your changes. A scan whose offender is your new file passes the moment the file is gone, which reads as "pre-existing" and is the exact opposite of the truth. Baseline by checking out the parent commit together with its project configuration; for a commit that predates the native project, follow the XcodeGen checkout instructions above.

### UI test state

- **Every location state a UI test asserts on comes from a launch flag:** `-locDenied`, `-locAuthorizedNoFix`, or `-locUndetermined` (`LocationService.swift`). A simulator that has ever answered the prompt keeps an `Authorization` key in locationd's `clients.plist` for good, and local simulators also carry grants, a simulated fix, and App Group favorites that survive an uninstall. A flagless location test passes or fails by device.
- **No UI test can tap during momentum.** XCUITest defers every synthesized event until the app is quiescent, and a decelerating scroll view is not. A test written to tap mid-glide cannot fail, so verify that behavior on a device and say so in the PR.
- **Test state cannot ride on the map view.** `MLNMapView` answers `accessibilityValue` with its own zoom string.

## Reporting bugs

Open an issue. For a wrong prediction, include the station, the date and time, what the app showed, and what the official source (NOAA or CHS) showed — that is usually enough to tell a data problem from an engine problem. For anything else, the device and iOS version help.

## Pull requests

Work on a branch and open a pull request.

```sh
git switch -c <area>/<short-description>    # e.g. tides/ticon-licence-gate
git push -u origin HEAD
gh pr create --fill
```

Before you open it, run the relevant tests with `./scripts/test.sh` and say in the description what you changed and why. Small PRs get reviewed faster. Rebase or squash rather than merge-commit, and never force-push `main` — your own branches, freely.

When a change answers TestFlight feedback, link its issue in [openwatersio/slackwater-feedback](https://github.com/openwatersio/slackwater-feedback) in the PR description. That repository is private because its issues and screenshots can identify testers, not to hide that the feedback exists, and a public link shows that feedback is read and acted on. Describe the problem in your own words: copy no feedback text, screenshots or crash logs into this repository.

## License and CLA

Slackwater is licensed under [GPL-3.0](LICENSE.md). All contributors must sign the [Contributor License Agreement](CLA.md) before their pull request can be merged. The CLA grants Open Water Software, LLC the rights needed to distribute your contributions (including through the iOS App Store) while you retain full copyright ownership of your work — [docs/licensing.md](docs/licensing.md) explains why a GPL app on the App Store needs this.

You will be prompted to sign the CLA automatically when you open your first pull request.

## Changing bundled station data

The JSON files in `Slackwater/Resources/` are generated artifacts, not source; [their README](Slackwater/Resources/README.md) describes the inputs. Edit the generator or its upstream input, then regenerate:

```sh
cd tools && npm run build:data
```

The generators run as a chain — CHS stations, then tides, then NOAA currents, then CHS gates — and each reads the one before it, so a change anywhere means regenerating all of them and committing every changed artifact together. Full data validation regenerates every generator's output, including `stations.tcdb` and `currents.tcdb`, and fails if the committed copies differ.

Because the diff is one enormous line of JSON, say in the PR description what the counts went from and to. Nothing checks what the diff _means_, so read it: dropping a tide station can silently unpair the current stations that referenced it.

A stale `@slackwater/database` pin is a slug hazard. A bump can swap stations in the bundle, and `tools/gen-slugs.mjs` fails outright on a station with no published slug. Fix it upstream: run station-metadata's `slugs` command, release, then bump the pin here. Frequent bumps keep station swaps small.

Every bump goes to [slackwater.xyz](https://github.com/openwatersio/slackwater.xyz) too, pinned to the same release, so the site and the app name, place, and credit every station alike. slackwater-database's [CONTRIBUTING](https://github.com/openwatersio/slackwater-database/blob/main/CONTRIBUTING.md#releases) owns the rule.

A PR with a visual change must upload before and after screenshots in its
description so the reviewer can see the change without checking out the branch.
Present them side by side:

```md
| Before | After |
|---|---|
| ![Before](uploaded-image-url) | ![After](uploaded-image-url) |
```

Non-visual changes do not need screenshots.

## Implementation constraints

### Timeline windows

`anchor` is the station-local midnight of the schedule week. `today` drives Today/Tomorrow labels; `now` drives the reference dot and return-to-now. Tide, harmonic-current, and derived-gate details use `TimelineWindowStore`'s seven-calendar-day chunks for continuous scrolling. Their loaded span is independent of the schedule anchor. The online-current detail remains bounded by `Timeline.window(anchor:)`: 228 elapsed hours with an unconditional 48-hour back-pad. That function also defines when the continuous details re-anchor their schedule after a settled scrub. Do not re-derive either window.

### Calendar days

Anything meaning _a day_ goes through `Calendar` with its `timeZone` set. `addingTimeInterval` is only for durations — local days are 23 or 25 hours across a DST transition, and a 48-hour look-back can span three calendar days.

### Yearly tidal claims

Gate yearly and absolute claims about water **level** (LAT/HAT, "the lowest low of the year") on the station having a non-zero `SA` or `SSA`, never on whether it is CHS. The bundle encodes this already: `astronomicalBounds` in `tools/gen-tides.mjs` emits `latDatum`/`hatDatum` only where `@slackwater/database` publishes LAT/HAT, which it omits when Sa and Ssa are both zero. CHS on-device fits never have them (`tideFitDays` is 60 and separating Sa/Ssa needs 183; see SlackwaterKit's `ChsTideFit`), and about a fifth of NOAA's harmonic references lack them too. Fortnightly and perigean claims hold everywhere.

**The same gate is wrong for a claim about range**, and applying it there is a mistake this app has already made and reverted (#640, then #641, which hid the Range sheet's year section at every CHS station and the fifth of NOAA references without bounds). The physics, the measurements and the rule for both kinds of claim live with the engine that does the ranking — [slackwater `docs/CONTRACT.md`, "What a ranking window can claim"](https://github.com/openwatersio/slackwater/blob/main/docs/CONTRACT.md). Read it before gating anything seasonal.

What is this repo's own: `YearFigureTests.testTheSeasonalShapeDoesNotNeedAnAnnualConstituent` pins the counter-example — Chignik, which has no bounds, varies more across the year than Portland, which has them — so reintroducing the gate on the Sa/Ssa theory fails here with the evidence in hand. `docs/detail.md` §6.4 and §6.5 record which sections are gated and which are not.

A subordinate's reduced LAT/HAT is the floor of a prediction, not a datum. It belongs in `latDatum`/`hatDatum`, never in `datums`, where tide-database's datum-ordering gate rejects it.

### Astronomy belongs in Almanac

When the app needs something [Almanac](https://github.com/openwatersio/almanac) lacks, file the issue there instead of porting the math into the app.

### Launch performance

SwiftUI's `.task` runs inside UIKit's first-commit block, so synchronous work there still delays the first frame. Hop off the main actor with `Task.detached`, as `StationIndexInfo.resolveTideRecord` does. To measure launch, run `sample <pid> 4 1 -mayDie` right after `simctl launch` and look under `_firstCommitBlock`; xctrace's App Launch template hangs against the simulator.

## CI

`Required checks` in `.github/workflows/ci.yml` is the protected-branch merge gate. It requires the change filter, data checks, TestFlight intake, and lockfile checks to pass. The phone and watch jobs selected for the change must also pass. The branch rule does not require an up-to-date PR branch.

The app lane has two paths. Trusted runs go to the Mac Studio, where ephemeral self-hosted runners, two by default, each take one job and deregister. A push to `main` has three jobs, iPhone, iPad and Watch, so one of them waits for a runner, and a pull request can take both with its iPhone and Watch jobs, so later jobs queue; three ran too many simulators at once and failed UI tests that pass alone. Forks, bots, Dependabot branches, and any run while the Studio is switched off go to GitHub-hosted runners. A trusted run is a push to `main`, or a pull request opened by a person from a branch in this repository, because only people with push access can create one, and not from a `dependabot/` branch. Nobody wrote a Dependabot branch's bumped packages, including when a person rebases or edits one, so they meet the hosted path first. The `Route the app lane` job applies that rule and sets the path. It is not the guard: a pull request runs the workflow file from its own head and can delete it, so each runner's job-started hook refuses untrusted events and kills the refused job before any step runs, and the runners are registered to this repository only. The repository setting "Require approval for all outside collaborators" (Settings, Actions, General, Fork pull request workflows) must stay on, so a fork's edited workflow never starts without a maintainer's click. A trusted job runs as the Studio's user, who owns the runner directories, so a dependency pulled in by a trusted pull request could rewrite the installed hook. The "Installed runner scripts match the checkout" step does not stop that: a fork's edited workflow can leave the step out, and the step runs after the hook has already decided, so it only reports a rewritten script on the next trusted run that includes it. The fork fence rests on the fork-approval setting and on no earlier trusted job having tampered with the Studio user's files. Running the runners as a separate macOS user that cannot write those directories is the hardening that makes it a real boundary, tracked in #923. `scripts/ci-runner/README.md` covers the install, the hook, and the cleanup.

The `CI_STUDIO` repository variable is the off switch. The Studio takes the lane only while it is `on`; set it to anything else when the Studio is asleep or away and the next run goes hosted instead of queueing for a runner that is not coming back. A job waiting for a Studio runner shows as queued in the run list.

| Job             | Where         | What it does                                                  |
| --------------- | ------------- | ------------------------------------------------------------- |
| What changed    | GitHub-hosted | Compares both sides of the tested Git diff and selects the phone, Watch, and data checks                     |
| Route the app lane | GitHub-hosted | Picks the Studio or the hosted path from the trust rule and `CI_STUDIO` |
| Data generators | GitHub-hosted | Checks CI and release tools. Full data runs also regenerate and compare the committed bundles. Report-only PRs run the rotary tests. |
| TestFlight intake | GitHub-hosted | Tests and type-checks the TestFlight feedback service (`services/testflight-feedback`) |
| Lockfile        | GitHub-hosted | Checks that each `package-lock.json` regenerates unchanged and resolves only from the npm registry |
| App tests · iPhone (Studio), App tests · iPad (Studio) | Mac Studio | One job per device that builds for testing and runs `scripts/test.sh` on the same machine: iPhone only for PRs; `--full` on iPhone and iPad for pushes to `main`. The iPhone job also runs the runner-script and nightly release fixtures, the localization check, and the fitting validator tests |
| Build for testing | GitHub-hosted | The fork and fallback path: runs the runner-script and nightly release fixtures and fitting validator tests, builds the app and its test bundles once, and uploads them |
| Watch UI tests  | Mac Studio; GitHub-hosted for forks and the fallback | Boots the watchOS 27.2 Series 12 (46mm) and its paired iPhone before running the watch tests. On the Studio the job makes that pair for itself, fails unless the watch is on the `CI_WATCH_BUILD` build, and the slot's cleanup deletes the pair. Every main push that runs the iPhone and iPad suites also runs this job. On PRs, watch code, shared watch inputs, the Xcode project or CI routing select it, as does the full-validation fallback |
| App tests       | GitHub-hosted | The fork and fallback path: runs `scripts/test.sh` against that upload in six shards: iPhone only for PRs; `--full` on iPhone and iPad for pushes to `main` |

Changes confined to `docs/` or known root documentation such as the README and contributor guide skip bundle regeneration and its data checks. CI still checks release and listing metadata. A PR limited to the standalone rotary report, its tests, and documentation runs the report tests on Linux. A PR limited to registered watch UI tests and documentation runs those tests on the watch. Changes to `THIRD-PARTY-NOTICES.md` also run the phone tests because `ChartPackTests` reads the notices. An unavailable file comparison selects full validation.

Each Studio runner owns one slot, with a fixed pair of simulators named `SlackwaterCI-<slot>-iPhone` and `SlackwaterCI-<slot>-iPad` that local runs never name, so CI and local work never share a device. Every Studio job cleans its slot first and last, so a cancelled job or a killed runner leaves nothing booted for the next one. Both paths widen the UI waits and performance budgets by the same factor, 4: `scripts/test.sh`'s default of 2 was measured with two overlapped runs, and a Studio job runs four clones beside another job and local work, which cost the first full iPad run a test on a 10-second wait that passes on the hosted path with 20. The Watch job widens its UI waits by 4 too. Both phone CI paths use the same test plan and Settings selection. The fieldless alert test forces the model off with `-alertSentenceUnavailable`. Sentence-entry tests run wherever the simulator’s model can answer (`docs/alerts.md`).

The rest of this section describes the hosted path. The six shard names are offline, list, transition, detail, premium, and rest. Settings methods span the first four shards, and printable-table tests run in offline, list, and transition, using measured iPhone/iPad durations; rest skips only the selected tests and catches new classes and methods. `ruby scripts/test-shards.test.rb` checks that source test methods run exactly once. Alert popup tests run in offline; map search runs in list; accessibility audits and tour tests run in detail; `PremiumSheetTests` runs alone in premium; the unit tests run only in rest. Each hosted runner uses one simulator worker, on a device that [simslim](https://github.com/MobAI-App/simslim) slims before its first boot with `scripts/simslim-profile.json`. The profile switches off the background daemons the tests don't use, keeping the `store` category for the StoreKit configuration and `com.apple.calaccessd` for EventKit; a test that needs another simulator service needs it kept there. The `siri` category, which carries Apple Intelligence, is off: the on-device model tests skip on hosted runners either way, and with it on, three iPhone shards hung or ran past the job's time limit in one hosted run. The Studio and local runs use stock devices, so only a hosted run exercises the profile.

New app PR commits cancel obsolete build, shard, and Studio jobs. The Studio's iPhone job shares the hosted build job's concurrency group, which covers a PR push that changes path because `CI_STUDIO` flipped between pushes, but only in part. A push that goes hosted after one that went to the Studio cancels the earlier Studio job. A push that goes to the Studio after one that went hosted cancels the earlier build job only while it is still pending or running; once that build has finished, its shards sit in their own `ci-app-*` groups, and they run to the end beside the new Studio job. Main jobs use a separate concurrency group for each workflow run, so newer pushes cannot replace pending siblings of a full validation attempt. This preserves complete results for each SHA and can queue more main work, within the five hosted macOS slots or behind the Studio's runners. Docs-only changes never enter those concurrency groups. Full main validation remains exhaustive on both devices. The Settings UI walks cover English, Canadian French, and Spanish for the US and Canadian markets. The catalog check validates every configured language. iPad-specific failures therefore still require main validation or a targeted local check before merge.

Closing or merging a PR cancels its unfinished CI runs for the closing head commit. Cleanup matches the CI workflow, PR number, head repository, branch, and commit; it leaves main runs and attempts started after closure untouched. Reopened PRs are checked again before cancellation. CI runs without a PR number in their run name are left alone.

Nightly searches main CI runs newest first, following API pagination. It selects the latest completed success in the triggering commit's history in which either the hosted build and all twelve iPhone/iPad app jobs, or both Studio device jobs, succeeded in full, whatever else succeeded beside them; part of one set and part of the other never qualify. It skips commits without the native Xcode project and skips pending, failed, cancelled, and docs-only runs. The release checks out that immutable SHA and revalidates its CI before archiving. If no run qualifies, or the selected commit is already released, Nightly skips the release. Test summary artifacts are retained for every attempt, failure artifacts include raw logs and result bundles, and the shared build upload remains available for seven days.

Full data validation regenerates the bundles from local inputs with `npm run build:data`.

### Reading a CI failure

The watch job streams Xcode’s log and uploads it with the available result bundles in `watch-results` on a failure, cancellation or retry. Before a qualifying retry, CI restarts the watch and its paired iPhone to clear stale simulator processes while preserving app data. On a pull request, a complete suite whose only failures are XCTest launch timeouts or watch app termination errors can rerun the affected methods once on the same simulator. On main, a termination error is required. On either route, a missing watch app process ID can accompany a termination error in the same run. The job reruns the full watch suite so it can reproduce the sequence that left the app running. All selected methods must pass on retry, with existing skips allowed on main. Assertion failures and incomplete runs keep the job red. A successful main retry can qualify the commit for Nightly. XCTest’s messages can also indicate an app lifecycle fault. The underlying cause on the hosted image is unresolved, and an upstream report awaits maintainer review. [Hosted failure evidence](https://github.com/openwatersio/slackwater-ios/actions/runs/47538305573/artifacts/15950598978)

`scripts/test.sh` pipes `xcodebuild` through `tail`, so the test step's log holds only the "Failing tests:" block, where names repeat even for a single attempt. The assertion text is in the job's "Failure messages" step and its step summary; the UI hierarchy and screen recording are in the `test-evidence-studio-<device>` artifact for a Studio job or `test-evidence-<shard>` for a hosted shard. The Studio job writes its screenshots under the runner's temp directory, so they travel in the artifact like the rest. A Studio failure is one job per device, so there is no shard to map it to; the hosted shard tables matter only when a run took the hosted path. To read the evidence:

```sh
gh run download <run-id> -D <dir>
xcrun xcresulttool get test-results tests --path <bundle>                    # assertion text
xcrun xcresulttool export attachments --path <bundle> --output-path <dir>    # UI hierarchy at the failure
```

- **`gh run watch --exit-status` can exit 0 for a failed run.** Confirm with `gh run view <run-id> --json conclusion`.
- **Match a run's sha to the PR head before rerunning it.** `gh run rerun` on a run whose sha is no longer the head re-enters the concurrency group and cancels the live run for the current commit, so you lose the result you were waiting for and re-create one you no longer need. `gh pr view <n> --json headRefOid` against `gh run view <id> --json headSha`. Take a job's duration from its `started_at` and `completed_at`, never from an estimate — a 75-minute job that hit `timeout-minutes` and one cancelled at 43 minutes by a newer push look identical in the UI.
- **Check `main`'s most recent run when you open a pull request and when one merges.** A pull request runs the iPhone only; a push to `main` runs `--full` on both devices, so the iPad leg can only ever go red after a merge, and a PR that was green tells you nothing about it. `gh run list --workflow=ci.yml --branch main --limit 1`, then report what is there rather than fixing it silently — an `App tests · iPad (Studio)` or `· iPad` job may be a standing failure that is not yours.
- **A slow green lane may be a stalled one.** XCUITest waits for the app to report its animations complete before every synthesized event and every query, and spends 60 s on the wait when that report never comes — six of them in one test on run 36790016201, 494 s against 39 s locally (#556). The run still passes, so grep the job log for the line `scripts/test.sh` prints when it finds any: `warning: N XCUITest idle timeouts`. A test whose excess over its usual time is a whole multiple of 60 s is this and not a slow runner, and the dropped taps it causes report as ordinary assertion failures. The UI tests launch with `-uiTestQuiet` so the app has no animations to finish; the screenshot walks do not.
- **A job log that comes back empty is `gh` refusing colour codes, not a missing log.** xcodebuild writes terminal escape sequences, and `gh api …/jobs/<id>/logs` prints nothing (exit 0) unless given `--allow-escape-sequences`; `gh run view --job <id> --log` has the same silence. Strip them with `sed 's/\x1b\[[0-9;]*m//g'` before grepping.
- **A cancelled job with no steps never ran.** `gh run view --job <id> --log` answers "log not found", and `gh api repos/openwatersio/slackwater-ios/actions/jobs/<id>` shows `conclusion: cancelled` with an empty `steps` list. Its annotations, `gh api repos/openwatersio/slackwater-ios/check-runs/<id>/annotations`, say why. "The job was not acquired by Runner of type hosted even after multiple attempts" is GitHub's hosted macOS pool running dry, so the run needs another push or a rerun of its failed jobs, and the repository needs nothing. A Studio job that stays queued is waiting for a runner, not for a pool: check the Studio, or set `CI_STUDIO` to anything but `on` so the next run goes hosted. A Studio job that fails before any of its steps runs, with a message from the job-started hook, was refused as untrusted, which is the hook doing its work. Its log may instead show a lost-communication or system failure, because the hook kills the job's worker right after printing; the worker's diagnostic log under the runner directory, `~/actions-runner/studio-<n>/_diag/Worker_*.log`, holds the refusal line. A refusal followed by `no Runner.Worker above the hook; the job was not killed` means the hook could not find the worker, so the job's steps may still have run.
- **Classify by the message before re-running.** An assertion string is a test defect. `Failed to get screenshot`, `Failed to get matching snapshots`, and `Failed to terminate` are XCUITest's own services timing out on the runner; CI reruns just the failed tests once when every message in a shard or Studio job is one of those or a native execution timeout (`ci.yml`, "Rerun tests that timed out"), so a job that is still red has either an assertion or a second timeout, and the job log shows which. The same test failing at the same line on unrelated branches is not flake. Before blaming a branch, check whether `main` failed the same lane recently (#331, #378).
- **For a tap that did nothing,** line up the timestamps from `xcrun xcresulttool get test-results activities --test-id <id>` against frames from the screen-recording attachment. Recordings are variable-frame-rate, so list the real frame times with `ffprobe -show_entries frame=pts_time` before sampling.

## Release and device validation

A check that only a person can make goes in an issue labelled `manual testing`: anything that needs a device or a watch, or a simulator state no UI test can reach, such as a folded iPhone Duo. A pull request's checklist stops being tracked once it merges, so move any device check still open at merge into an issue, the way #610 collects the phone's. `gh issue list --label "manual testing"` is the queue.

Debug-on-simulator and Release-archive differ in signing, entitlements, StoreKit source, and version numbering. Signing and provisioning traps are documented where they live (the project settings, `docs/testflight.md`, the `releasing-to-testflight` skill). Also check these constraints:

- The `.storekit` file is wired to the scheme's `run:` action, so StoreKit works in the simulator and silently does not in an archive, where `Product.products(for:)` goes to real App Store Connect. Check `inAppPurchasesV2` and `subscriptionGroups` on the app before writing a word about a purchase.
- App Groups are not in the App Store Connect API (`/v1/appGroups` is a 404). Creating one is developer.apple.com UI work; budget a human for it.
- **The widget's station picker never applies in the simulator.** linkd cannot read a simulator process's team id, so the App Intents runtime logs "StationChoice is not a registered AppEntity identifier" and resolves the configured station to nil — every widget shows the default station. Re-signing the simulator build with a real identity does not help. Verify the picker on a device.

### App Store Connect API key

`scripts/asc.mjs` and the release scripts sign their App Store Connect requests with the team's API key, read from `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY` (the `.p8` contents). Keep your copy in Apple's default location, `~/.appstoreconnect/private_keys/`, where every developer and agent looks for it. Store the key as `AuthKey_<key id>.p8`, and the key and issuer ids in files named `ASC_KEY_ID` and `ASC_ISSUER_ID`. Keep the `.p8` readable only by you (`chmod 600`).

Export the three values from there before running a script:

```sh
k=~/.appstoreconnect/private_keys
export ASC_KEY_ID=$(tr -d '[:space:]' < $k/ASC_KEY_ID) ASC_ISSUER_ID=$(tr -d '[:space:]' < $k/ASC_ISSUER_ID)
export ASC_KEY="$(cat $k/AuthKey_$ASC_KEY_ID.p8)"
```

CI uses the same key from the `testflight` environment secrets ([TestFlight](docs/testflight.md)).

### GitHub release title and notes

Nightly builds are GitHub prereleases and stay marked that way. The hourly [App Store release sync](docs/appstore.md#automatic-github-releases) publishes missing stable `v<version>` releases from 1.15.0 onward once Apple reports them submitted for review, at the exact attached build's Nightly commit. The release appears on [openwaters.io/updates](https://openwaters.io/updates/). The `post-release` skill covers the remaining coordination. Write the title and notes for people using the app, following the [org guidance on release notes](https://github.com/openwatersio/.github/blob/main/docs/agents/releases.md#release-notes).

The notes come from [`docs/release-notes/<version>.md`](docs/release-notes/README.md) without its version line or the `Worth testing:` paragraph, so the file's one-line summary is the opening of the notes. The sync also uses that summary without closing punctuation as its headline. Write it with no version, in sentence case; patch releases get one too, and a new minimum iOS version goes in the summary. Merge reviewed notes before App Review submission. The sync preserves existing release copy; an editorial correction can use `gh release edit v<version> --repo openwatersio/slackwater-ios --title "<headline>"`.

## Documentation

Keep documentation that has an ongoing reader: product contracts, architecture constraints, operating procedures, release notes, and validation evidence. Describe the current behavior and update the existing document when it changes. [docs/README.md](docs/README.md) is the index.

Put implementation plans, task checklists, session reports, and spike scratch in ignored `.superpowers/` or `/tmp`, including when a workflow suggests `docs/superpowers/`. Use issues and PRs for proposed work and review history; a merged proposal is not evidence that the behavior ships. Do not commit completed implementation diaries or obsolete prototypes. Before removing a completed experiment, move any lasting constraints or measurements into the appropriate living document. Code imported by a maintained pipeline belongs under `tools/`, with its reproduction instructions and checks. Generated data provenance and release records remain durable evidence.

Verify claims against this repo's tests and code; sibling repos can have different conventions. A scrubber behavior change updates [docs/scrubber.md](docs/scrubber.md) in the same PR. A list or detail behavior change updates [docs/list.md](docs/list.md) or [docs/detail.md](docs/detail.md) the same way. These three are the reference contracts other platforms build from.

Review every scrubber presentation change in `TideDetailView`, `CurrentDetailView`, `DerivedGateDetailView`, `OnlineGateDetailView`, and the watch's `PlaceDetail` (`SlackwaterWatch/`), which draws the same canvas under the Digital Crown. `ChsDetailView` is a routing wrapper, not a sixth presentation.

## AI agents

This is a public, open-source repository. Source code and changes intended for public pull requests may be sent to the contributor’s configured external code reviewers as part of routine review. Verify repository visibility and the review payload before raising a private-data transfer concern; credentials and other nonpublic local data are outside that permission.

Agents work here under the same policy as everyone else, with one addition: an agent never merges its own PR. Docs-only work gets a PR like anything else — the `What changed` job keeps it off the macOS lane, and a docs PR that books one is a bug in that job, not a reason to skip review.

A subagent's backgrounded job dies when its turn ends — a `./scripts/test.sh` started that way leaves a 0-byte log and a corrupt result bundle. Implementers write code and compile-check; the coordinator runs the suite and relays results. Ask subagents for what they _observed_, not what they believe.
