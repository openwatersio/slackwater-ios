# TestFlight — headless signing & upload

Slackwater ships from the Open Waters Apple team (`Z59BQLF5VQ`). The [Nightly workflow](../.github/workflows/nightly.yml) runs `scripts/nightly.sh` on a GitHub-hosted macOS runner. It chooses one above the highest number in the project (`CURRENT_PROJECT_VERSION`), Slackwater’s listed builds and its [build uploads](https://developer.apple.com/documentation/appstoreconnectapi/get-v1-apps-_id_-builduploads). For a dotted build like `109.1.3`, the next whole build number is `110`. Apple can reserve a number while the upload is still processing. Nightly skips [failed uploads](https://developer.apple.com/help/app-store-connect/reference/app-uploads/build-upload-statuses/) because Apple allows their numbers to be reused. If either lookup fails, Nightly stops before archiving.

Nightly passes the chosen number to `scripts/testflight.sh` for the archive and upload. Only that job needs macOS. A Linux job then runs `scripts/nightly-wait.sh`, which waits for App Store Connect, and another publishes the GitHub prerelease and tags the validated commit `nightly-<version>-<build>`. A commit that already has a `v*` or `nightly-*` tag is skipped before the macOS job is queued. Nightly sets `TESTFLIGHT_DEFER_NOTES=1` so the wait job owns the post-upload wait: up to 15 minutes for listing, up to 30 minutes total for processing, then a separate five minutes for automatic group assignment. Build-list polling allows three API-error retries across the wait, with a separate error if listing keeps failing. The macOS and wait jobs each have a 60-minute cap. If the wait fails after the upload, rerun only the failed jobs to check the same build without archiving again. That rerun is refused once a newer Nightly run exists; dispatch Nightly again instead. Also dispatch again, rather than rerunning, after Apple fails an upload: its number can be reused by a manual upload, and the wait identifies a build only by version and number. The wait job attaches What to Test notes as soon as the build is valid, unless the build is already in a group other than Nightly, which fails the job. Manual `testflight.sh` uploads attach their own notes. Ordinary Nightly uploads rely on main CI. Comparison builds also run the checks below. Each main push eligible for release runs `--full` on iPhone and iPad and the watch UI suite. Docs-only pushes are ineligible. Everything below is the one-time state that relies on, and how to rebuild it.

Set the `NIGHTLY_RELEASE_TOKEN` secret in the repository's `testflight` environment to a fine-grained GitHub token scoped to `openwatersio/slackwater-ios` with read and write access to Contents and Workflows. The owner gate checks that GitHub accepts the token before upload. The publishing job runs on a separate runner from the archive and upload. GitHub requires Workflows access when the validated commit's workflow files differ from the default branch. If upload succeeds and publication fails, fix the credential and rerun only the failed publishing job to reuse the existing TestFlight build. Do that before the next Nightly runs, or the commit can get a second prerelease. [GitHub release permissions](https://docs.github.com/en/rest/releases/releases#create-a-release)

## The pieces

| Piece | Where | Notes |
|---|---|---|
| ASC API key | `testflight` environment secrets `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY` (the `.p8` contents) | Signs `asc.mjs` requests and authenticates the upload. App Store Connect → Users and Access → Integrations → Team Keys, role App Manager |
| Bundle ID (app) | `io.openwaters.slackwater` | Capabilities: In-App Purchase, App Groups, iCloud (key-value storage), Associated Domains. The `apple-app-site-association` file slackwater.xyz serves for `applinks:` must list `Z59BQLF5VQ.io.openwaters.slackwater` |
| Bundle ID (appex) | `io.openwaters.slackwater.widgets` | Capabilities: App Groups. An appex needs its own bundle ID **and its own profile** — the app's covers neither |
| Bundle ID (watch app) | `io.openwaters.slackwater.watchkitapp` | Capabilities: App Groups, iCloud (key-value storage). The watch reads the phone's KVS store, so its `ubiquity-kvstore-identifier` names `io.openwaters.slackwater`, not itself |
| Bundle ID (watch complications) | `io.openwaters.slackwater.watchkitapp.widgets` | Capabilities: App Groups |
| App Group | `group.io.openwaters.slackwater` | Shared by every target above (each target's `.entitlements`); how the widget reads the fitted model and the Premium entitlement. **Not in the ASC API** — `/v1/appGroups` is a 404. Create it in Xcode or the developer.apple.com UI |
| In-app purchases | `io.openwaters.slackwater.premium.yearly` (auto-renewable, in a subscription group) and `io.openwaters.slackwater.premium.lifetime.v2` (non-consumable) | `PremiumStore.swift`. Created in the App Store Connect UI. The ID without `.v2` belongs to a one-year subscription and is not requested by the app. `Slackwater.storekit` only reaches Debug runs, so an archive with no products in ASC shows the pitch with nothing to buy |
| Distribution identity | `testflight` environment secrets `SIGNING_P12` (base64 `.p12`) and `SIGNING_P12_PASSWORD` | "Apple Distribution" certificate, minted through `asc.mjs create-cert`. `testflight.sh` imports it into a throwaway keychain per run |
| Provisioning profiles | "Slackwater App Store", "Slackwater Widgets App Store", "Slackwater Watch App Store", and "Slackwater Watch Widgets App Store" | `testflight.sh` downloads all four by name (`asc.mjs install-profiles`), so a re-mint needs no secret change. Each must post-date every capability on its bundle ID |
| Signing config | `Slackwater.xcodeproj/project.xcproj`: Release = manual signing, "Apple Distribution" + the profile; Debug stays automatic | |

## One-time setup

Run from a checkout with the ASC key exported (`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY`). [CONTRIBUTING](../CONTRIBUTING.md#app-store-connect-api-key) says where the key lives and how to export it.

1. **App IDs, capabilities, and the App Group.** Open `Slackwater.xcodeproj` signed into the team and build the `Slackwater` and `SlackwaterWatch` Debug schemes to their respective devices. Automatic signing registers all four bundle IDs and enables the capabilities in their entitlements files. Confirm on developer.apple.com → Identifiers that all four IDs list the capabilities in the table above and belong to `group.io.openwaters.slackwater`. Verify the watch app's iCloud key-value storage entitlement names the phone's store, `$(TeamIdentifierPrefix)io.openwaters.slackwater`, before creating profiles.
2. **App record.** App Store Connect → Apps → New App, bundle ID `io.openwaters.slackwater`. Records can't be created through the public API.
3. **In-app purchases.** Create the subscription group, the yearly subscription, and the lifetime purchase with the product IDs above. Reference names match `Slackwater.storekit`: group "Slackwater Premium", "Premium Yearly", "Premium Lifetime Purchase". Check `inAppPurchasesV2` and `subscriptionGroups` on the app before release notes mention a purchase.
4. **Distribution certificate.**

   ```sh
   openssl req -new -newkey rsa:2048 -nodes -keyout dist.key -subj "/CN=Slackwater Distribution" -out dist.csr
   node scripts/asc.mjs create-cert dist.csr dist.cer          # prints the certificate id
   openssl x509 -inform der -in dist.cer -out dist.pem
   openssl pkcs12 -export -inkey dist.key -in dist.pem -out dist.p12   # add -legacy with OpenSSL 3
   ```

   The `-legacy` flag matters: `security import` can't read OpenSSL 3's default `.p12` encryption. macOS's own `/usr/bin/openssl` (LibreSSL) writes the old format already.
5. **Profiles**, after step 1 so they carry every capability:

   ```sh
   node scripts/asc.mjs create-profile io.openwaters.slackwater <certId> app.mobileprovision
   node scripts/asc.mjs create-profile io.openwaters.slackwater.widgets <certId> widgets.mobileprovision "Slackwater Widgets App Store"
   node scripts/asc.mjs create-profile io.openwaters.slackwater.watchkitapp <certId> watch.mobileprovision "Slackwater Watch App Store"
   node scripts/asc.mjs create-profile io.openwaters.slackwater.watchkitapp.widgets <certId> watch-widgets.mobileprovision "Slackwater Watch Widgets App Store"
   ```

6. **Secrets**, in a `testflight` environment that only `main` can deploy to, so a workflow edited on another branch can't read them:

   ```sh
   gh api -X PUT repos/openwatersio/slackwater-ios/environments/testflight \
     -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true'
   gh api -X POST repos/openwatersio/slackwater-ios/environments/testflight/deployment-branch-policies -f name=main
   gh secret set -e testflight ASC_KEY_ID; gh secret set -e testflight ASC_ISSUER_ID
   gh secret set -e testflight ASC_KEY < AuthKey_XXXXXXXXXX.p8
   base64 -i dist.p12 | gh secret set -e testflight SIGNING_P12
   gh secret set -e testflight SIGNING_P12_PASSWORD
   ```

   Keep `dist.key`/`dist.p12` in 1Password and delete the local copies.
7. **Tester groups.** Create an internal "Nightly" group with access to all builds, and the external "Beta" group with a public link (see Tester groups).

To upload by hand from a Mac, export the same five variables and run `scripts/testflight.sh`. Promotion to Beta uses the `Promote Nightly to Beta` workflow with an existing build number; it does not build the app or open a pull request.

## Why a throwaway keychain

Non-GUI sessions (agents, launchd, ssh, CI) see the **login keychain as locked**: codesign fails with `errSecInternalComponent`, `-allowProvisioningUpdates` cloud signing dies with "User interaction is not allowed", and `set-key-partition-list` on the login keychain doesn't help, because the lock, not the ACL, is the blocker. `testflight.sh` creates a keychain with a random password, imports the identity, adds it to the search list, and removes it on exit. Holding one identity also keeps "Apple Distribution" unambiguous; a login keychain with two same-named identities picks one arbitrarily. Cloud-managed signing is never used. Certificate renewal = steps 4–6 again.

## Optional Deception Pass comparison

The manual Nightly input `stillwell` is off by default. A selected build includes both reviewed Stillwell fits in the phone binary. Scheduled uploads and ordinary builds exclude them. This is a TestFlight comparison only. Never attach a comparison build to an App Store submission.

To test with Premium or an active free day, open Deception Pass (Narrows) and tap the arrow beside the speed. The information button opens the evidence and navigation warning. Without access, check that the ordinary NOAA detail has no comparison control.

Before selecting the option, record approval of the experimental use and distribution of extractable coefficients to the intended groups. Nightly receives the upload immediately. Beta has a public link and needs a separate promotion of that same build. Record the reviewed manifest digest, commit and resulting build number. Use a green main commit before its first upload. Nightly skips tagged commits and refuses an older fallback commit for this option.

Use [Stillwell #1009 at c84e886](https://github.com/openwatersio/stillwell/tree/c84e886adcf30766de6f3b52ce3ca12e9f6c613d) with `@slackwater/engine` 2.0.0 (revision `0d97df92`, fit version 5). Changing that pin requires regenerating and reassessing the models. Run `npm ci` and `node scripts/deception-pass.ts` there. Set `PUG_DIR` to the printed observation directory.

Generate the three private files with `node scripts/deception-export.ts "$PUG_DIR" --beta-candidate`. Set `BETA_CANDIDATE` to the printed candidate directory. Run `node scripts/deception-export.ts "$PUG_DIR" --verify "$BETA_CANDIDATE"`. In Slackwater, use `node scripts/stillwell.mjs pack "$BETA_CANDIDATE"` as the value of the testflight environment secret `STILLWELL_MODELS`. Pipe the output directly into the secret store. Keep it out of git, logs and release notes. Both packaging and loading check all three digests.

The selected Nightly runs the comparison unit and UI tests on a separate runner before signing. The signing job verifies the input hashes again. Comparison builds reserve the suffix `.4.9` (for example `201.4.9`). This marker follows the binary into Beta. The App Store scripts reject that suffix. The Apple console can bypass those scripts. Reproduce that check locally from the app root.

```sh
STILLWELL_MODELS="$(node scripts/stillwell.mjs pack "$BETA_CANDIDATE")" zsh scripts/stillwell-test.sh
```

An ordinary rebuild excludes the generated Swift source even if the file remains on disk.

To remove the feature, ship an ordinary Nightly from a new green commit and promote the replacement to Beta if needed. Use TestFlight’s own expiry control for older builds where appropriate. Updating does not recall previously delivered data.

### Reproduce the accuracy figures

Use the same Stillwell checkout with engine 2.0.0 (`0d97df92`), observation directory and candidate with Stillwell’s `node scripts/deception-export.ts "$PUG_DIR" --holdout "$BETA_CANDIDATE"`. Check the full module hashes and both `refitSha256` values against `StillwellDemo.ReviewedPair`. Each record pairs a full-fit digest with its shorter refit. A change of input requires a new assessment. The producer uses IHO corrections for both Stillwell fits. NOAA uses its own catalog definitions and corrections.

The last 478 measurements were withheld from the shorter fits. At each exact UTC time compare horizontal vector magnitudes in knots. Count underestimates over 1 kn across all readings. Among predictions at or below 0.5 kn count observations over 1 kn and vectors with a negative dot product. Average absolute speed errors were 0.532 and 0.480 kn. The displayed peak errors use six paired maxima. The check covers one deployment and cannot establish safety on other dates. The evidence sheet keeps the assessment units in knots and degrees true regardless of the chart setting.

## Tester groups

| Group | Kind | Gets builds | Link |
|---|---|---|---|
| Nightly | internal (`hasAccessToAllBuilds`) | every upload, automatically, no review | — |
| Beta | external, public link | builds approved through the promotion workflow, **after Apple beta review** | <https://testflight.apple.com/join/5gwh791N> |

Beta is the only external group and is listed in `.github/testflight-beta-groups.txt`. The promotion workflow requires that file to match App Store Connect exactly. `slackwater.xyz` publishes its link as the download button
(`src/lib/links.ts`, shared by the homepage and every station page), so a release that skips
the promotion leaves the public page on the previous build. Update that file when the link
changes.

The link is written down here because it exists nowhere else in the repo — App Store Connect
mints it and `asc.mjs` never reads it back. Re-read it any time with `GET /v1/betaGroups` →
the group's `attributes.publicLink` (`publicLinkEnabled` is the on/off switch,
`publicLinkLimit` the tester cap).

Before handing the link to anyone, check what they'd actually install: `node scripts/asc.mjs
builds` shows group membership, but membership is not availability — an external build sits
in `WAITING_FOR_REVIEW` until Apple clears it, and testers keep getting the last **approved**
build meanwhile. Build 25 was in the group and pending review the day it shipped.

## Adding a capability breaks every existing profile (2026-08-23)

Build 28 was merged, approved, and dead on arrival: `xcodebuild archive` failed with
six errors, all of them App Groups. The suite had been green twice on both simulators.
It could not have helped — simulator builds sign with a wildcard development profile
and ignore entitlements the archive enforces.

The order that works, when a target gains an entitlement:

1. **Register the bundle ID** if it is new (`POST /v1/bundleIds`). An app extension
   is a separate bundle ID; the app's does not cover it.
2. **Create the App Group in the developer.apple.com UI.** There is no API —
   `/v1/appGroups` returns 404 `NOT_FOUND`, "the path provided does not match a
   defined resource type". Enable App Groups on *each* bundle ID and assign the group.
3. **Re-mint every affected profile.** Profiles are snapshots: "Slackwater App Store"
   was minted 2026-07-30, long before the entitlement existed, and adding the
   capability does not retroactively update it.
4. **Set the appex's `CODE_SIGN_STYLE[config=Release]` to `Manual` and its Release identity and profile in `Slackwater.xcodeproj/project.xcproj`.** Without these it stays on
   automatic signing and Release falls back to
   `"iOS Team Provisioning Profile: *"` — which needs a GUI session to mint, so a
   headless archive simply fails.
5. **Add the appex to `exportOptions`' `provisioningProfiles` dict** in
   `testflight.sh`. A missing entry fails the export *after* a successful archive.

The watch app and its complications went through the same order (#525): each is
a bundle ID with App Groups assigned in the developer.apple.com UI, its own
profile, Release signing settings, and an `exportOptions` entry. Watch bundle IDs register
as iOS bundle IDs, so their profiles are `IOS_APP_STORE` like the phone's, and the
watch app ships inside the phone's archive rather than as a separate upload.

Verify before archiving, rather than after:

```sh
node scripts/asc.mjs highest-build     # whole-number part, including uploads still processing
# Does the profile carry the group, and is it bound to the bundle you think?
for f in ~/Library/Developer/Xcode/UserData/Provisioning\ Profiles/*.mobileprovision; do
  security cms -D -i "$f" | plutil -p - \
    | grep -E '^  "Name"|application-identifier"|group\.'
done
```

**Check `application-identifier`, not just the name.** `filter[identifier]` on
`/v1/bundleIds` is a **prefix** match: it returns `io.openwaters.slackwater` *and*
`io.openwaters.slackwater.widgets`, appex first. `create-profile` took `data[0]`,
so the first mint after the appex was registered produced a profile **named**
"Slackwater App Store" and **bound to the widget's bundle id** — success message,
right name, wrong profile. Fixed by matching the identifier exactly; the check
above is what caught it.

**Favourites went to iCloud (#134) and the app target gained
`com.apple.developer.ubiquity-kvstore-identifier`.** Same drill, with one
difference: iCloud *does* have an API where App Groups does not. `POST
/v1/bundleIdCapabilities` with `capabilityType: ICLOUD` and `ICLOUD_VERSION:
XCODE_6` against the app's bundle id returns 201. Key-value storage needs no
iCloud *container*, so there is nothing to create and nothing to assign, and only
the app target is affected — the appex reads favourites out of the App Group,
never out of KVS. After re-minting, confirm the signed app carries
`com.apple.developer.ubiquity-kvstore-identifier => Z59BQLF5VQ.io.openwaters.slackwater`
(`codesign -d --entitlements`). That is the check the merge gate cannot do for you.

**Delete the old file when you re-mint, or the name stops identifying a profile.**
This matters on a Mac that archives locally; a hosted runner starts empty.
`PROVISIONING_PROFILE_SPECIFIER` matches on *name*, so with two same-named
profiles installed, which one an archive picks is not something this repo
controls, and the failure looks like a missing entitlement rather than a stale
file. The `security cms -D` loop above prints one line per installed profile; a
repeated name in that output is the bug.

## Cadence

Per-release procedure lives in the `releasing-to-testflight` skill (`.claude/skills/`).

- **A release goes to every checked-in external group.** Dispatch `Promote Nightly to Beta` with the nightly build number. It uses collected notes from `docs/release-notes/<version>-<build>.md` when present; otherwise it collects PR titles since the previous Beta build in App Store Connect (or the last version tag when that build has no Nightly tag), falling back to commit titles for direct commits. It updates TestFlight notes, attaches the existing build to Beta, and submits it for Apple beta review. Notes appear in the workflow summary; App Store Connect holds the Beta build history. No release PR, archive, upload, or app CI run is involved. Check the result with `node scripts/asc.mjs builds`.
- Nightly sets `BUILD_NUMBER` for the archive. For a manual upload, set it to the next whole number above both `node scripts/asc.mjs highest-build` and the project’s `CURRENT_PROJECT_VERSION`. Bump `MARKETING_VERSION` per release. Each target’s Info.plist maps the build and release settings to `CFBundleVersion` and `CFBundleShortVersionString`. Keep `manageAppVersionAndBuildNumber` off at export and check the result with `node scripts/asc.mjs builds`.
- App record + tester management stay in the App Store
  Connect UI — records can't be created via the public API.
- The App Store step after Beta — listing, screenshots, review submission, release — is
  [App Store releases](appstore.md).
- Export-only variant (signed .ipa, no upload): `build/exportOptions.plist` with
  `destination: export` — what the first proof run used.
- **Fill bundle refit is a release-time decision, not a sync** (`fill-salish.bin`,
  2026-08-21). Fitted constants do not expire; ship the committed bundle as-is
  unless SSCOFS revises its mesh/model or new stations change certification.
  Refit = re-run `tools/fill-pipeline/` end-to-end (README there; ~5 h fetch +
  hours of compute + the size gate + re-pin the real golden in
  `FillFieldTests`). The header JSON records corpus window + mesh hash — check
  those before assuming a refit is needed.

## Test runs — offline by default, full before an upload (2026-09-08)

One XCTestPlan (`TestPlans/Slackwater.xctestplan`), checked in and wired into the
scheme in `Slackwater.xcodeproj/xcshareddata/xcschemes/Slackwater.xcscheme`. `scripts/test.sh` selects targets from that plan and
prints a per-simulator wall clock. Default, full, and unit modes use only local
recordings and seeded state. Only `--live` opts into real IWLS access, with
`TEST_RUNNER_SLACKWATER_LIVE=1` reaching the UI-test runner.

The versioned recording is committed at `SlackwaterTests/Fixtures/iwls-recording.json`, so fresh checkouts and CI runners have the same input. Unit-containing modes run `node scripts/iwls-fixtures.mjs prepare` to validate it offline. `node scripts/iwls-fixtures.mjs refresh` explicitly downloads an updated recording for review in Git. `SLACKWATER_FIXTURE_DIR` can supply an alternative recording to stage; routine runs never refresh it.

```sh
./scripts/test.sh                                  # offline unit + UI, iPhone
./scripts/test.sh --full                           # offline, both sims
./scripts/test.sh --unit                           # unit target only, one simulator
./scripts/test.sh --live                           # real-IWLS smoke only, one simulator
SHOT_DIR=/tmp/shots ./scripts/test.sh              # where the UI tests save screenshots
SLACKWATER_SIMS='SimA,SimB' ./scripts/test.sh      # run on other devices
```

### One test run at a time (2026-08-02)

Two `xcodebuild test` runs on this Mac SIGKILL each other's test runner: every UI
test in the losing run reports `Test crashed with signal kill` with **zero
assertion failures**. It reads as a real failure and is not one. If you see that
signature, check whether something else was testing at the same time before you
debug the code.

Five runs died this way on 2026-08-02 — 3, 6 and 16 UI tests at a time — and the
last of them had the two runs on *different simulator devices*, so device
separation does not avoid it. The exact kill mechanism was never pinned down; the
CoreSimulator logs had already rolled off. The correlation with overlap was 5 for 5.

Those five were CI against a local run, from when the macOS lane was self-hosted on
this Mac, and every run then built into one shared `~/Library/Developer/Xcode/DerivedData`.
`scripts/test.sh` took a machine-wide `lockf(1)` lock on the strength of that correlation.

Re-tested 2026-10-01 with per-worktree DerivedData (#5152f04 made that the default):
two `xcodebuild test` runs in different worktrees, on their own devices, four clones
each, overlapped for eight minutes — no `signal kill` in either. The machine-wide lock
is gone. What remains is the per-worktree `build/xcodebuild.lock`, which keeps a bare
build out of a worktree whose tests are running (it swaps `Slackwater.app` out from
under them). Overlap costs speed, about 2× on UI waits, which `scripts/test.sh`'s
`TEST_RUNNER_SLACKWATER_PERF_SCALE` default of 2 absorbs.

The ten minutes every local run spent after its last test were something else:
`-collect-test-diagnostics on-failure` runs `simctl diagnose` on every run and
discards the result on success, and the `log collect` inside the clone hangs until
diagnose's 600 s timeout on this Mac. It is `never` now; a failing test still leaves
its screen recording and UI hierarchy, which are XCTest attachments.

Two smaller pieces of the same story:

- `SLACKWATER_SIMS` names the devices to run on, overriding the fast/full list
  outright. CI's hosted path passes the runner image's stock `iPhone 17` to keep
  that lane iPhone-only, and the Studio path passes the slot's own
  `SlackwaterCI-<slot>-<device>`; locally it is how you run on a clean device instead of the base one.
- `scripts/test.sh` writes its screenshots to the worktree’s `build/shots/`. Set `SHOT_DIR` to
  send a run's images elsewhere.

| Mode | Devices | Contents | Wall clock |
|---|---|---|---|
| **Fast** (default) | iPhone 17 | offline unit and UI tests, including the national sweep | Re-measure after migration |
| **Full** (`--full`) | iPhone 17 + iPad Pro 11-inch (M5) | offline unit and UI tests, including the national sweep | Re-measure after migration |
| **Unit** (`--unit`) | one simulator | unit target, including the national sweep | Re-measure after migration |
| **Live** (`--live`) | one simulator | `LiveFetchTests` compatibility smoke only | Network-dependent |

The old timings mixed routine behavior coverage with live downloads and do not
describe these modes. Record observed timings after the migrated suite runs.
Run fast while iterating. Before `scripts/testflight.sh`, check that CI's push run for the commit is green; it is the `--full` suite on both simulators.
Run `--live` separately when real-service compatibility needs checking; green
offline runs intentionally make no claim about current IWLS availability.

All test modes pass `-collect-test-diagnostics never`. Failed assertions,
screenshots, and the result bundle remain available, while Xcode skips the
multi-minute simulator diagnostics collection that otherwise delays routine
failure feedback.

Screenshots: `ScreenshotTestCase` reads `M1_SHOT_DIR` **inside the UI-test runner process**, so
the script exports `TEST_RUNNER_M1_SHOT_DIR` — xcodebuild strips that prefix and sets the
rest on the runner. A bare `M1_SHOT_DIR` in the invoking shell never arrives and the tests
silently fall back to `/tmp`.

## Card contrast — amber against the flat card background (2026-08-02)

**#93 deleted `ProvisionalBadge`**. Amber status text against the flat card background
measures 4.71:1 at worst, clearing AA for text as well as 1.4.11's 3:1 for icons.
The marking needs no opaque disc. `CardStatus.tint` cites this section.


Superseded by M53 (layout A): the per-station `stationGradient`/`gradientTrios` this section
used to warn about are deleted — every card background is now flat `SN.cardFill` (≈5% white)
composited over the list's `SN.canvas`/`SN.canvasGlow` radial ground, so there is no longer a
12-trio worst case to chase. The badge kept its own opaque chrome (amber on an `SN.canvas` disc
with a full-strength amber ring) for the gradients' sake; against the flat fill that measured
below, bare coloured text clears the bar on its own.

Composited card background ranges `#121E35` (deep in the list, near `SN.canvas`) to `#162C4A`
(top of list, near the brighter `SN.canvasGlow`). New amber `#EF6F4A` against that range is
**4.71:1–5.59:1** — clear of WCAG 1.4.11's 3:1 for non-text either way. The glyph-on-disc
contrast (amber icon on the `SN.canvas` disc, 6.25:1) doesn't depend on the card background and
was never the tight number. The prose the badge replaced lives on the detail view's amber card,
which has a controlled background and can afford it.

## CLI vs Xcode GUI — SPM cache isolation (2026-07-31)

CLI builds (testflight.sh and any agent-run `xcodebuild`) must pass
`-clonedSourcePackagesDirPath build/SourcePackages` — a repo-local, gitignored SPM
cache. Without it, a CLI resolve racing the Xcode GUI resolver corrupts the shared
`~/.../org.swift.swiftpm` artifact cache on the MapLibre binary zip ("already exists
in file system" → Resolving Package Graph Failed in Xcode). If the GUI shows that
error: quit Xcode, delete the artifact dir under
`~/Library/Caches/org.swift.swiftpm/artifacts/`, File → Packages → Reset Package
Caches, rebuild.
