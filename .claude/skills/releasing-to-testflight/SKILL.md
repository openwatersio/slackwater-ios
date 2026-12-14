---
name: releasing-to-testflight
description: Use when cutting a Slackwater iOS release, bumping MARKETING_VERSION or CURRENT_PROJECT_VERSION, running scripts/testflight.sh, or answering what version and build number TestFlight is actually serving.
---

# Releasing Slackwater to TestFlight

`Slackwater.xcodeproj/project.xcproj` is the source of truth for both version numbers. It has not always
been — read The rule that bites before touching either one.

One-time infrastructure (ASC key, keychain, signing identity, profile) lives in
`docs/testflight.md`. This skill is the per-release procedure only. Submitting a
beta build to the App Store is `docs/appstore.md`.

## The rule that bites

`exportArchive`'s `manageAppVersionAndBuildNumber` **defaults to YES**. With that
default, Xcode rewrites `CFBundleVersion` at upload time to the next number free
on App Store Connect, and the archive's own number is discarded.

Slackwater ran on that default through build 21. The generated `Slackwater/Info.plist`
carried XcodeGen's literal `1.0` / `1` on every one of those uploads, so:

- ASC's build numbers were **a count of uploads**, not `CURRENT_PROJECT_VERSION`
- `CURRENT_PROJECT_VERSION` was a hand-kept guess at that count, correct only
  while bumps and uploads stayed 1:1 — it drifted the first time they didn't
- `MARKETING_VERSION` reached nothing at all. Builds 1–21 all read `1.0` to
  testers; 0.3.0, 0.5.0 and 0.6.0 existed only in git

Fixed 2026-08-11 (PR #48). Each committed Info.plist maps both version keys to the
build settings, and the export sets `manageAppVersionAndBuildNumber` to `<false/>`.
**Both halves are load-bearing** — the plist keys alone are still overwritten at
upload, and the flag alone uploads build `1` and is rejected as a duplicate.

Nightly passes the build number to the archive through `BUILD_NUMBER`. A manual upload without that override uses the project's `CURRENT_PROJECT_VERSION`.

## Cutting a release

1. Merge version changes before Nightly builds the binary. Keep `MARKETING_VERSION` above 1.0. Nightly chooses a build number above the project setting and the numbers Apple has reserved.
2. Confirm the nightly workflow and the offline `--full` suite passed for the commit.
3. Run `Promote Nightly to Beta` on `main` with the nightly build number. It sets the TestFlight notes, adds the existing binary to the groups in `.github/testflight-beta-groups.txt`, and submits beta review. Commit `docs/release-notes/<version>-<build>.md` first when the release needs notes other than the collected PR titles.
4. Confirm the promotion workflow passed, then run `node scripts/asc.mjs builds`. The selected version and build must be `VALID` and list the expected groups.

Once the build is submitted, App Review's approval and the App Store release have their own steps: use the `post-release` skill.

## Known answers

Settled, so they don't get re-litigated:

| Question | Answer |
|---|---|
| Does ASC accept a *lower* pre-release train? | It accepts it and no tester can install it. Builds 22 (0.6.0) and 23 (0.7.0) both went `VALID`, both reached `IN_BETA_TESTING` on the internal group — and the TestFlight app kept offering 1.0 (21), because it offers the highest version train it holds and does not even list the lower ones under Previous Builds. Two releases went nowhere this way. **`MARKETING_VERSION` must stay above 1.0** until the accidental 1.0 train (builds 1–21) is retired. |
| Why do builds 1–21 sit under a `1.0` train? | They shipped the plist literal. The eventual real 1.0 needs a build number above 21. |
| A build is `VALID` but a tester can't see it | Beta-group attachment, not the upload. The two groups behave differently — see below. |
| Does a Nightly-only upload get a GitHub release? | **Only a prerelease.** Every Nightly upload gets a `nightly-<version>-<build>` prerelease. The hourly App Store release sync creates the stable `v<version>` release once Apple reports it shipped, using its attached build; see the `post-release` skill. |
| Why does Nightly need no promotion? | **Nightly is internal** with `hasAccessToAllBuilds`, so every upload lands there untouched. **External groups sit behind public links**, so a build reaches them only after the promotion workflow attaches it and Apple approves beta review. |
| Which external groups does a release go to? | Exactly the groups in `.github/testflight-beta-groups.txt`. The workflow compares that list with App Store Connect before preparing and promoting a release. |
| `Upload Symbols Failed … no dSYM for MapLibre.framework` | Pre-existing on every upload. MapLibre frames won't symbolicate in crash reports. Not a failed upload. |
| `promote` 422s `INVALID_QC_STATE` seconds after an upload | It promoted the *previous* build. ASC doesn't list a fresh upload for several minutes, and a bare `promote` takes the newest build it lists — build 23's release hit build 22, already reviewed. Since PR #88 `testflight.sh` passes the archive's own build number and `promote` waits for that build to appear. |
| Every UI test reports `Test crashed with signal kill`, zero assertion failures | Two test runs overlapping on this machine, not a code failure. See `docs/testflight.md`. |

## Common mistakes

- **Choosing a manual build number from the TestFlight list.** Apple reserves numbers while uploads are processing. Run `node scripts/asc.mjs highest-build` and set `BUILD_NUMBER` to the next whole number above both that result and the project's `CURRENT_PROJECT_VERSION`. Avoid uploading while Nightly is running.
- **Uploading from an unmerged branch.** The repo's contract is that a release
  reaches ASC only after its PR merges.
- **Treating a green CI run as a released build.** CI never uploads. An upload is
  `scripts/testflight.sh` on `main` and nothing else.
- **Assuming a version bump shipped.** Until it appears in `asc.mjs builds`, the
  bump is a project setting. Build 22 sat merged and unuploaded for a day.
