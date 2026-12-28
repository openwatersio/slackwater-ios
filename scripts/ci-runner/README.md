# Studio CI runners

The Mac Studio runs the CI app lane as ephemeral self-hosted runners, one per slot, numbered from 1. How many is `install.sh`'s `SLOTS`, two by default. With three, the iPhone and iPad jobs of a push to `main` and one pull request put twelve simulator clones on the Studio at once, and runs that pass alone failed Settings UI tests under that load. With two, a push to `main` fills both slots with two of its iPhone, iPad and Watch jobs, the third waits for a slot, and pull requests queue behind them. The Watch job takes a slot of its own. It makes its own watch and iPhone, `SlackwaterCI-<slot>-Watch` and `SlackwaterCI-<slot>-WatchPhone`, which `cleanup-slot.sh` deletes like a clone. Each slot has its own runner directory, `~/actions-runner/studio-<slot>/`, its own two simulators, `SlackwaterCI-<slot>-iPhone` and `SlackwaterCI-<slot>-iPad`, and its own launchd job, `io.openwaters.slackwater.ci-runner.<slot>`. A runner takes one job and exits. launchd starts `reregister.sh` again, which cleans the slot's simulators, registers a fresh runner with a new token, and waits for the next job. The design is in [#923](https://github.com/openwatersio/slackwater-ios/issues/923).

| File | What it does |
| --- | --- |
| `install.sh` | Sets up `SLOTS` slots, two by default, retires any installed slot above that, and retires the old organisation runner. |
| `reregister.sh` | What each launchd job runs: clean, register, run one job. |
| `launchd.plist.template` | The launchd job, rendered once per slot. |
| `hook-job-started.sh` | Refuses any job that is not a push to main or a pull request a person opened from a branch in this repository other than `dependabot/*`. |
| `cleanup-slot.sh` | Deletes the slot's simulator clones and erases its two devices. |

`install.sh` copies `reregister.sh`, the hook and the cleanup script into each runner directory, and those copies are what run. Between jobs there is no checkout to run them from. `install.sh` is the only thing that writes them.

A failing job-started hook alone does not stop a job: the runner marks it failed, but its steps still start, and a step under `if: always()` runs. So the hook, on a refusal, kills the job's `Runner.Worker` before any step runs. The ephemeral runner exits and launchd brings up a fresh one. The hook is the second fence. The first is the repository setting "Require approval for all outside collaborators" (Settings, Actions, General, Fork pull request workflows), which must stay on, so a fork's edited workflow never even starts without a maintainer's click.

Neither fence stops a trusted job. It runs as the Studio's user, who owns the runner directories, so a dependency pulled in by a trusted pull request could rewrite the installed hook. The "Installed runner scripts match the checkout" step does not stop that: a fork's edited workflow can leave the step out, and the step runs after the hook has already decided, so it only reports a rewritten script on the next trusted run that includes it. The fork fence rests on the fork-approval setting and on no earlier trusted job having tampered with the Studio user's files. The hardening that makes it a real boundary is running the runners as a separate macOS user that cannot write those directories, tracked in [#923](https://github.com/openwatersio/slackwater-ios/issues/923).

## Install

1. Create a fine-grained personal access token at github.com, Settings, Developer settings, Fine-grained tokens. Resource owner `openwatersio`, repository access only `openwatersio/slackwater-ios`, repository permission Administration: Read and write. Nothing else. It mints the short-lived runner registration tokens and nothing more.

2. Store it in the login Keychain. The command prompts for the token, so it never lands in shell history:

   ```sh
   security add-generic-password -s slackwater-ci-runner -a runner -w
   ```

   To replace it later, add `-U`.

   A trusted job runs as your user and can read this token with `security find-generic-password -s slackwater-ci-runner -w`, so push access to this repository is effectively admin access to it. Scope the token to this repository only.

3. From a checkout of this repository, preview the install, then run it:

   ```sh
   RUNNER_DRY_RUN=1 sh scripts/ci-runner/install.sh
   sh scripts/ci-runner/install.sh
   ```

   That installs two slots. To run three, `SLOTS=3 sh scripts/ci-runner/install.sh`; any number from 1 to 9 works. To drop back to two, run `sh scripts/ci-runner/install.sh` again without `SLOTS`: each installed slot above `SLOTS` is retired on that run. Its launchd job is unloaded, which stops a job it is running, its plist deleted, its runner deregistered from GitHub with a removal token minted from the Keychain token, its simulators and their clones deleted, and its directory removed.

   It needs `gh`, `jq`, `curl` and Xcode's `xcrun` on PATH, the watchOS 27.2 simulator runtime described [below](#the-watchos-runtime), and the iOS runtime that the `runtime=` line in `install.sh` names installed; the shard test, `scripts/test-shards.test.rb`, checks that line against `CI_SIM_OS` in `.github/workflows/ci.yml`, the runtime the hosted app job tests on. Every Studio job fails before its tests if the slot's device is on another runtime; rerun `install.sh` after changing either. The selected Xcode must be the one the hosted `xcode-27` image carries, `CI_XCODE_VERSION` in `.github/workflows/ci.yml`: `xcode-select -p` shows which is selected and `xcodebuild -version` its version. Every Studio job checks it first and fails on any other, and the hosted build job checks the image against the same value. Jobs get `node` from mise, at the version in `mise.toml`, and `jq` from Homebrew, so `mise install` must have been run on the Studio. Each runner checks out into `~/actions-runner/studio-<n>/_work/`, a path mise has never trusted, so `reregister.sh` sets `MISE_TRUSTED_CONFIG_PATHS` to that directory in the runner's `.env`, and the `node` shim reads the checkout's `mise.toml` without asking. For each slot it downloads the current `actions/runner` release for `osx-arm64` if the directory has none, copies the scripts, creates the two simulators on that runtime if they are missing there, first deleting any device of the same name that is on another runtime or unavailable, writes the launchd plist into `~/Library/LaunchAgents/`, and loads it. If a slot's name has two available devices on that runtime, it changes nothing and prints their UDIDs: keep one, delete the rest with `xcrun simctl delete <udid>`, and run it again.

   Before that it retires the old runner: it unloads and deletes the `actions.runner.openwatersio.studio` agent and deletes the old `SlackwaterCI-iPhone` and `SlackwaterCI-iPad` simulators and their clones, including xcodebuild's in `~/Library/Developer/XCTestDevices`. The old runner was registered with the organisation, and its removal token can only be minted with an organisation admin token, so `install.sh` prints two commands, marked `operator:`, for you to run with one: the `config.sh remove` for `~/actions-runner/slackwater-ios`, and the `gh api` call that deletes the `slackwater-nightly` runner group. It keeps printing them while the old runner's `.runner` file is still there.

4. Resolve each slot's packages once from a Terminal. A slot's first build downloads MapLibre through SwiftPM, which reads github.com credentials from the login Keychain and raises a permission dialog that a launchd job cannot show, so the job hangs. CONTRIBUTING.md, "The first `xcodebuild` in a new worktree can hang silently", has the detail. From a checkout with the committed `Slackwater.xcodeproj`, for each slot `<n>` from 1 to `SLOTS`, run this and choose Always Allow:

   ```sh
   xcodebuild -resolvePackageDependencies -project Slackwater.xcodeproj -scheme Slackwater \
     -clonedSourcePackagesDirPath "$HOME/Library/Caches/slackwater-ci/studio-<n>/SourcePackages"
   ```

5. Turn the Studio path on. In the repository's Settings, Secrets and variables, Actions, Variables, set `CI_STUDIO` to `on`, or:

   ```sh
   gh variable set CI_STUDIO --body on --repo openwatersio/slackwater-ios
   ```

### The watchOS runtime

The Watch job runs on one build of watchOS 27.2, the one `CI_WATCH_BUILD` in `.github/workflows/ci.yml` and `watch_build=` in `install.sh` both name. The build matters because a beta and its release share a version and a runtime identifier: in the 27.2 beta, `24S5091f`, no app responds to the Digital Crown, Apple's Settings included ([#1070](https://github.com/openwatersio/slackwater-ios/issues/1070)). `install.sh` sets up the slots, then exits with an error if the build is missing. The Watch job fails if its watch booted another one.

`xcrun simctl runtime list` shows what is installed. If the build is listed but unusable, delete it with `xcrun simctl runtime delete <id>` first. To install the release:

```sh
xcodebuild -downloadPlatform watchOS -buildVersion 27.2
```

That command names a version, not a build, so check the list again afterwards. With both builds installed, a new watch got the release when this was checked. If the job reports another build, delete that runtime with `xcrun simctl runtime delete <id>`, using its id from the list. Simulators made on it stop working.

### Running it again

Every step checks before it acts, so a second run changes nothing that is in place. It does not download a runner into a directory that has one, recreate a simulator that exists, or reload a job that is loaded with the current plist. It does recopy the scripts when the checkout's copies differ, so run it after changing any of them. A plist that differs from the template is rewritten and its job reloaded, which stops that slot's runner, mid-job if it has one. In dry-run mode nothing is changed, so two dry runs print the same commands.

### After changing the scripts

Run `sh scripts/ci-runner/install.sh` on the Studio from a checkout of `main` once the change has merged. Every Studio job's "Installed runner scripts match the checkout" step compares the hook, `cleanup-slot.sh` and `reregister.sh` in the runner directory with `main`'s and fails, naming the stale file, until the copies match: a push to `main` compares with its checkout, a pull request with `main`'s copies. So a pull request that edits the scripts passes that step, but once it merges, every trusted pull request's Studio job and every push to `main` fails there until `install.sh` is rerun on the Studio. A queued or re-run `main` job for a commit older than the reinstall fails too, when that commit's copies differ from the ones installed.

Until this runner setup first lands, `main` has no `scripts/ci-runner/`, so the step fails on every Studio job and the Studio path cannot go green. `CI_STUDIO` stays off until it merges; the first proof run is the push to `main` after the merge, or a trusted pull request opened after it.

### Only while someone is logged in

The jobs are LaunchAgents in the user's GUI session, and they read the token from the login Keychain. Both exist only while the user is logged in and the Keychain is unlocked. After a reboot without automatic login the Studio serves no slots until someone logs in, and Studio runs queue until then.

## Check it

`launchctl list | grep slackwater`, in a Terminal on the Studio (over ssh it reads another launchd domain and shows nothing), shows one job per slot, two by default. The first column is the process ID while `reregister.sh` or the runner is up; the second is the last exit status, which should be 0:

```
41211	0	io.openwaters.slackwater.ci-runner.1
41215	0	io.openwaters.slackwater.ci-runner.2
```

GitHub sees one runner per slot, `studio-1` and `studio-2` by default, online and ephemeral, with labels `self-hosted`, `macOS`, `ARM64`, which `config.sh` adds, and `studio`:

```sh
gh api repos/openwatersio/slackwater-ios/actions/runners \
  --jq '.runners[] | [.name, .status, .busy, .ephemeral, ([.labels[].name] | join(","))] | @tsv'
```

```
studio-1	online	false	true	self-hosted,macOS,ARM64,studio
studio-2	online	true	true	self-hosted,macOS,ARM64,studio
```

A busy runner is running a job. When it finishes, it disappears from the list for a few seconds and comes back under the same name.

Each slot logs to `~/Library/Logs/slackwater-ci-runner-<slot>.log`. A job that stays missing from that list usually means `reregister.sh` is failing and launchd is restarting it every few seconds: the log says why, often a Keychain item that is missing or a token that has expired.

## Take the Studio away

Set `CI_STUDIO` to `off`, from any browser or with `gh variable set CI_STUDIO --body off --repo openwatersio/slackwater-ios`. The next run goes to the hosted runners. Runs that already queued for the Studio keep waiting for it. To move one, cancel it and re-run all its jobs, so the route job reads `CI_STUDIO` again.

The runners themselves can stay loaded. To stop a slot outright, `launchctl bootout gui/$(id -u)/io.openwaters.slackwater.ci-runner.<slot>`; `install.sh` loads it again.

## Tests

`sh scripts/ci-runner/install.test.sh` drives both scripts with `RUNNER_DRY_RUN=1` against a temporary `HOME`, with stand-ins for launchd's loaded jobs and the simulator and runtime lists. It never registers a runner, loads a job, or touches a simulator.
