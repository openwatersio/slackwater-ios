#!/bin/sh
# Drives reregister.sh and install.sh in dry-run mode against a fake HOME.
# Nothing here registers a runner, loads a launchd job, or touches a simulator.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
dir=$root/scripts/ci-runner
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
fail() { printf '%s\n' "$*" >&2; exit 1; }
same() {
    [ "$2" = "$3" ] || fail "$1 mismatch:
--- expected
$2
--- actual
$3"
}

# reregister.sh
home=$scratch/home
runner=$home/actions-runner/studio-2
mkdir -p "$runner"
rereg() {
    (cd "$runner" && env HOME="$home" RUNNER_DRY_RUN=1 RUNNER_TOKEN_CMD='echo tok' "$@" sh "$dir/reregister.sh")
}

if (cd "$runner" && env -u SLOT HOME="$home" RUNNER_DRY_RUN=1 RUNNER_TOKEN_CMD='echo tok' sh "$dir/reregister.sh") >"$scratch/out" 2>&1; then
    fail 'reregister.sh ran without SLOT'
fi
grep -q SLOT "$scratch/out" || fail "reregister.sh without SLOT said: $(cat "$scratch/out")"
for bad in 0 10 x; do
    if rereg SLOT="$bad" >/dev/null 2>&1; then fail "reregister.sh accepted slot $bad"; fi
done
# Slot 4 is valid now that the count is install.sh's SLOTS.
mkdir -p "$home/actions-runner/studio-4"
(cd "$home/actions-runner/studio-4" && env HOME="$home" RUNNER_DRY_RUN=1 RUNNER_TOKEN_CMD='echo tok' SLOT=4 sh "$dir/reregister.sh") >"$scratch/out" 2>/dev/null ||
    fail 'reregister.sh refused slot 4'
grep -qxF 'zsh ./cleanup-slot.sh 4' "$scratch/out" || fail "reregister.sh slot 4 printed: $(cat "$scratch/out")"

config="./config.sh --unattended --ephemeral --replace --url https://github.com/openwatersio/slackwater-ios --token tok --name studio-2 --labels studio --work _work"
out=$(rereg SLOT=2 2>"$scratch/err")
same 'reregister sequence' "$(printf '%s\n' 'zsh ./cleanup-slot.sh 2' "$config" './run.sh')" "$out"
same 'reregister .env' "$(printf '%s\n' \
    "would write $runner/.env:" \
    'SLACKWATER_CI_SLOT=2' \
    "ACTIONS_RUNNER_HOOK_JOB_STARTED=$runner/hook-job-started.sh" \
    "PATH=$home/.local/share/mise/shims:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "MISE_TRUSTED_CONFIG_PATHS=$runner/_work")" "$(cat "$scratch/err")"

# A runner killed mid-job leaves its local registration behind, which
# config.sh refuses to overwrite; it is removed first, with a removal token.
: >"$runner/.runner"
out=$(rereg SLOT=2 RUNNER_TOKEN_CMD='[ "$1" = remove-token ] && echo rm || echo tok' 2>/dev/null)
same 'reregister with a stale registration' "$(printf '%s\n' 'zsh ./cleanup-slot.sh 2' './config.sh remove --token rm' "$config" './run.sh')" "$out"
rm "$runner/.runner"

# The plist template renders to a valid property list.
sed -e 's|@SLOT@|1|g' -e "s|@RUNNER_DIR@|$home/actions-runner/studio-1|g" -e "s|@HOME@|$home|g" \
    "$dir/launchd.plist.template" >"$scratch/rendered.plist"
plutil -lint -s "$scratch/rendered.plist" || fail 'rendered plist does not lint'
[ "$(plutil -extract Label raw "$scratch/rendered.plist")" = io.openwaters.slackwater.ci-runner.1 ] || fail 'plist label'
[ "$(plutil -extract ProgramArguments.1 raw "$scratch/rendered.plist")" = "$home/actions-runner/studio-1/reregister.sh" ] || fail 'plist program'
[ "$(plutil -extract EnvironmentVariables.SLOT raw "$scratch/rendered.plist")" = 1 ] || fail 'plist slot'
[ "$(plutil -extract KeepAlive raw "$scratch/rendered.plist")" = true ] || fail 'plist KeepAlive'
# mise's shims come first, so node is mise.toml's and not Homebrew's.
[ "$(plutil -extract EnvironmentVariables.PATH raw "$scratch/rendered.plist")" = "$home/.local/share/mise/shims:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" ] || fail 'plist PATH'

# install.sh, on a machine that still has the old organisation runner, its
# launchd agent, the old simulators, and one of the new ones already.
home=$scratch/install-home
mkdir -p "$home/actions-runner/slackwater-ios" "$home/Library/LaunchAgents"
: >"$home/actions-runner/slackwater-ios/.runner"
: >"$home/Library/LaunchAgents/actions.runner.openwatersio.studio.plist"
printf '%s\n' actions.runner.openwatersio.studio com.apple.other >"$scratch/loaded"
cat >"$scratch/devices.json" <<'JSON'
{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
  {"name": "SlackwaterCI-iPhone", "udid": "AAAAAAAA-0000-0000-0000-000000000001", "state": "Shutdown", "isAvailable": true},
  {"name": "SlackwaterCI-iPad", "udid": "AAAAAAAA-0000-0000-0000-000000000002", "state": "Shutdown", "isAvailable": true},
  {"name": "Clone 1 of SlackwaterCI-iPhone", "udid": "AAAAAAAA-0000-0000-0000-000000000003", "state": "Booted", "isAvailable": true},
  {"name": "SlackwaterCI-1-iPhone", "udid": "BBBBBBBB-0000-0000-0000-000000000001", "state": "Shutdown", "isAvailable": true},
  {"name": "iPhone 17", "udid": "CCCCCCCC-0000-0000-0000-000000000001", "state": "Shutdown", "isAvailable": true}
]}}
JSON
# xcodebuild's clone set: an old clone, and a slot's clone that stays.
cat >"$scratch/xctest.json" <<'JSON'
{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
  {"name": "Clone 2 of SlackwaterCI-iPad", "udid": "DDDDDDDD-0000-0000-0000-000000000001", "state": "Booted", "isAvailable": true},
  {"name": "Clone 1 of SlackwaterCI-1-iPhone", "udid": "DDDDDDDD-0000-0000-0000-000000000002", "state": "Shutdown", "isAvailable": true}
]}}
JSON
# The beta and the release of watchOS 27.2 share an identifier.
beta='{"identifier": "com.apple.CoreSimulator.SimRuntime.watchOS-27-2", "buildversion": "24S5091f", "isAvailable": true}'
release='{"identifier": "com.apple.CoreSimulator.SimRuntime.watchOS-27-2", "buildversion": "24S118", "isAvailable": true}'
printf '{"runtimes": [%s, %s]}\n' "$beta" "$release" >"$scratch/runtimes.json"
install() {
    env HOME="$home" RUNNER_DRY_RUN=1 RUNNER_VERSION=v2.330.0 \
        RUNNER_LOADED_LABELS="$scratch/loaded" SIMCTL_DEVICES_JSON="$scratch/devices.json" \
        SIMCTL_XCTEST_DEVICES_JSON="$scratch/xctest.json" SIMCTL_RUNTIMES_JSON="$scratch/runtimes.json" \
        "$@" sh "$dir/install.sh"
}
uid=$(id -u)
url=https://github.com/actions/runner/releases/download/v2.330.0/actions-runner-osx-arm64-2.330.0.tar.gz
iphone=com.apple.CoreSimulator.SimDeviceType.iPhone-17
ipad=com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5-12GB
runtime=com.apple.CoreSimulator.SimRuntime.iOS-27-0
# What a first install prints for the slots it is given.
first_install() {
    printf '%s\n' \
        "launchctl bootout gui/$uid/actions.runner.openwatersio.studio" \
        "rm -f $home/Library/LaunchAgents/actions.runner.openwatersio.studio.plist" \
        'operator: the old runner is registered with the organisation; with an org-admin token, run:' \
        "operator:   cd $home/actions-runner/slackwater-ios && ./config.sh remove --token \"\$(gh api -X POST orgs/openwatersio/actions/runners/remove-token --jq .token)\" && cd && rm -rf $home/actions-runner/slackwater-ios" \
        "operator:   gh api -X DELETE \"orgs/openwatersio/actions/runner-groups/\$(gh api orgs/openwatersio/actions/runner-groups --jq '.runner_groups[] | select(.name == \"slackwater-nightly\") | .id')\"" \
        'xcrun simctl shutdown AAAAAAAA-0000-0000-0000-000000000001' \
        'xcrun simctl delete AAAAAAAA-0000-0000-0000-000000000001' \
        'xcrun simctl shutdown AAAAAAAA-0000-0000-0000-000000000002' \
        'xcrun simctl delete AAAAAAAA-0000-0000-0000-000000000002' \
        'xcrun simctl shutdown AAAAAAAA-0000-0000-0000-000000000003' \
        'xcrun simctl delete AAAAAAAA-0000-0000-0000-000000000003' \
        "xcrun simctl --set $home/Library/Developer/XCTestDevices shutdown DDDDDDDD-0000-0000-0000-000000000001" \
        "xcrun simctl --set $home/Library/Developer/XCTestDevices delete DDDDDDDD-0000-0000-0000-000000000001" \
        "mkdir -p $home/Library/LaunchAgents $home/Library/Logs"
    for n in "$@"; do
        r=$home/actions-runner/studio-$n
        plist=$home/Library/LaunchAgents/io.openwaters.slackwater.ci-runner.$n.plist
        printf '%s\n' \
            "mkdir -p $r" \
            "curl -fsSL -o $r/runner.tar.gz $url" \
            "tar -xzf $r/runner.tar.gz -C $r" \
            "rm $r/runner.tar.gz" \
            "cp $dir/hook-job-started.sh $r/.hook-job-started.sh.new" "mv -f $r/.hook-job-started.sh.new $r/hook-job-started.sh" \
            "cp $dir/cleanup-slot.sh $r/.cleanup-slot.sh.new" "mv -f $r/.cleanup-slot.sh.new $r/cleanup-slot.sh" \
            "cp $dir/reregister.sh $r/.reregister.sh.new" "mv -f $r/.reregister.sh.new $r/reregister.sh"
        [ "$n" = 1 ] || printf '%s\n' "xcrun simctl create SlackwaterCI-$n-iPhone $iphone $runtime"
        printf '%s\n' \
            "xcrun simctl create SlackwaterCI-$n-iPad $ipad $runtime" \
            "write $plist" \
            "launchctl bootstrap gui/$uid $plist"
    done
}
# Two slots unless SLOTS says otherwise.
expected=$(first_install 1 2)
out=$(install)
same 'install, first run' "$expected" "$out"
# Dry-run changes nothing, so a second run must decide the same way.
out=$(install)
same 'install, second run' "$expected" "$out"
out=$(install SLOTS=3)
same 'install, first run with SLOTS=3' "$(first_install 1 2 3)" "$out"
for bad in 0 10 x -1; do
    if install SLOTS="$bad" >"$scratch/out" 2>"$scratch/err"; then fail "install.sh accepted SLOTS=\"$bad\""; fi
    [ -s "$scratch/out" ] && fail "install.sh with SLOTS=\"$bad\" printed: $(cat "$scratch/out")"
    grep -q 'SLOTS must be a whole number from 1 to 9' "$scratch/err" || fail "install.sh with SLOTS=\"$bad\" said: $(cat "$scratch/err")"
done

# Once everything is in place, a run does nothing.
for n in 1 2; do
    r=$home/actions-runner/studio-$n
    mkdir -p "$r"
    : >"$r/config.sh"
    cp "$dir/hook-job-started.sh" "$dir/cleanup-slot.sh" "$dir/reregister.sh" "$r/"
    sed -e "s|@SLOT@|$n|g" -e "s|@RUNNER_DIR@|$r|g" -e "s|@HOME@|$home|g" "$dir/launchd.plist.template" \
        >"$home/Library/LaunchAgents/io.openwaters.slackwater.ci-runner.$n.plist"
    printf '%s\n' "io.openwaters.slackwater.ci-runner.$n" >>"$scratch/loaded"
done
mkdir -p "$home/Library/Logs"
rm -rf "$home/actions-runner/slackwater-ios" "$home/Library/LaunchAgents/actions.runner.openwatersio.studio.plist"
grep ci-runner "$scratch/loaded" >"$scratch/loaded.new"
mv "$scratch/loaded.new" "$scratch/loaded"
cat >"$scratch/devices.json" <<'JSON'
{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
  {"name": "SlackwaterCI-1-iPhone", "udid": "1", "isAvailable": true}, {"name": "SlackwaterCI-1-iPad", "udid": "2", "isAvailable": true},
  {"name": "SlackwaterCI-2-iPhone", "udid": "3", "isAvailable": true}, {"name": "SlackwaterCI-2-iPad", "udid": "4", "isAvailable": true}
]}}
JSON
printf '%s\n' '{"devices": {}}' >"$scratch/xctest.json"
out=$(install)
same 'install when installed' '' "$out"

# A device left on another runtime, or one whose runtime is gone, is not
# there: install.sh deletes it, then creates the slot's on the pinned one.
cp "$scratch/devices.json" "$scratch/installed.json"
cat >"$scratch/devices.json" <<'JSON'
{"devices": {
  "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
    {"name": "SlackwaterCI-1-iPhone", "udid": "1", "isAvailable": true},
    {"name": "SlackwaterCI-2-iPhone", "udid": "3", "isAvailable": false}, {"name": "SlackwaterCI-2-iPad", "udid": "4", "isAvailable": true}
  ],
  "com.apple.CoreSimulator.SimRuntime.iOS-26-0": [
    {"name": "SlackwaterCI-1-iPad", "udid": "2", "isAvailable": true}
  ]
}}
JSON
out=$(install)
same 'install with devices off the pinned runtime' "$(printf '%s\n' \
    'xcrun simctl shutdown 2' \
    'xcrun simctl delete 2' \
    "xcrun simctl create SlackwaterCI-1-iPad $ipad $runtime" \
    'xcrun simctl shutdown 3' \
    'xcrun simctl delete 3' \
    "xcrun simctl create SlackwaterCI-2-iPhone $iphone $runtime")" "$out"
mv "$scratch/installed.json" "$scratch/devices.json"

# A listing that is not a device list stops the install before any simulator
# is created: read as empty, it would put new devices beside the old ones.
cp "$scratch/devices.json" "$scratch/installed.json"
printf '%s\n' '{"error": "CoreSimulatorService connection became invalid"}' >"$scratch/devices.json"
if install >"$scratch/out" 2>"$scratch/err"; then fail 'install.sh accepted a malformed device listing'; fi
grep -q 'create' "$scratch/out" && fail "install.sh created a device from a malformed listing: $(cat "$scratch/out")"
grep -q 'did not print a device list' "$scratch/err" || fail "install.sh on a malformed listing said: $(cat "$scratch/err")"
mv "$scratch/installed.json" "$scratch/devices.json"
printf '%s\n' 'not json' >"$scratch/xctest.json"
if install >"$scratch/out" 2>"$scratch/err"; then fail 'install.sh accepted a malformed XCTestDevices listing'; fi
grep -q 'create' "$scratch/out" && fail "install.sh created a device beside a malformed XCTestDevices listing: $(cat "$scratch/out")"
grep -q 'is not a device list' "$scratch/err" || fail "install.sh on a malformed XCTestDevices listing said: $(cat "$scratch/err")"
printf '%s\n' '{"devices": {}}' >"$scratch/xctest.json"

# Two available devices of one slot name on the pinned runtime: install.sh
# names both and stops before changing anything, rather than pick one.
cp "$scratch/devices.json" "$scratch/installed.json"
cat >"$scratch/devices.json" <<'JSON'
{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
  {"name": "SlackwaterCI-1-iPhone", "udid": "1", "isAvailable": true}, {"name": "SlackwaterCI-1-iPad", "udid": "2", "isAvailable": true},
  {"name": "SlackwaterCI-2-iPhone", "udid": "3", "isAvailable": true}, {"name": "SlackwaterCI-2-iPad", "udid": "4", "isAvailable": true},
  {"name": "SlackwaterCI-2-iPhone", "udid": "7", "isAvailable": true}
]}}
JSON
if install >"$scratch/out" 2>"$scratch/err"; then fail 'install.sh accepted two SlackwaterCI-2-iPhone devices'; fi
same 'install with a duplicate device' '' "$(cat "$scratch/out")"
grep -q 'SlackwaterCI-2-iPhone on iOS-27-0: 3 7$' "$scratch/err" || fail "install.sh on a duplicate device said: $(cat "$scratch/err")"
grep -q 'xcrun simctl delete <udid>' "$scratch/err" || fail "install.sh did not say how to delete a duplicate: $(cat "$scratch/err")"
mv "$scratch/installed.json" "$scratch/devices.json"

# Without the pinned watchOS build, or with it unusable, the slots are still
# installed and the run fails.
cp "$scratch/runtimes.json" "$scratch/runtimes.ok"
slot3=$(install SLOTS=3)
[ -n "$slot3" ] || fail 'install.sh with SLOTS=3 printed nothing to compare with'
for listed in "$beta" "$(printf '%s' "$release" | sed 's/true/false/')" "$(printf '%s' "$release" | sed 's/watchOS-27-2/watchOS-27-3/')"; do
    printf '{"runtimes": [%s]}\n' "$listed" >"$scratch/runtimes.json"
    if install SLOTS=3 >"$scratch/out" 2>"$scratch/err"; then fail "install.sh accepted only $listed"; fi
    same 'install without the watchOS build' "$slot3" "$(cat "$scratch/out")"
    grep -q 'build 24S118, which is not installed or not available' "$scratch/err" || fail "install.sh without the watchOS build said: $(cat "$scratch/err")"
done
for listed in '{"error": "CoreSimulatorService connection became invalid"}' "{\"runtimes\": {\"x\": $release}}" 'not json'; do
    printf '%s\n' "$listed" >"$scratch/runtimes.json"
    if install >"$scratch/out" 2>"$scratch/err"; then fail "install.sh accepted the runtime listing $listed"; fi
    grep -q 'did not print a runtime list' "$scratch/err" || fail "install.sh on a malformed runtime listing said: $(cat "$scratch/err")"
done
mv "$scratch/runtimes.ok" "$scratch/runtimes.json"

# A changed plist reloads its job.
printf '<!-- old -->\n' >>"$home/Library/LaunchAgents/io.openwaters.slackwater.ci-runner.2.plist"
plist=$home/Library/LaunchAgents/io.openwaters.slackwater.ci-runner.2.plist
out=$(install)
same 'install with a changed plist' "$(printf '%s\n' \
    "launchctl bootout gui/$uid/io.openwaters.slackwater.ci-runner.2" \
    "write $plist" \
    "launchctl bootstrap gui/$uid $plist")" "$out"

# A machine with three slots installed and SLOTS=2: slot 3 is retired, its
# runner deregistered with a removal token, and slots 1 and 2 left alone.
home=$scratch/retire-home
: >"$scratch/loaded"
for n in 1 2 3; do
    r=$home/actions-runner/studio-$n
    mkdir -p "$r" "$home/Library/LaunchAgents"
    : >"$r/config.sh"
    : >"$r/.runner"
    cp "$dir/hook-job-started.sh" "$dir/cleanup-slot.sh" "$dir/reregister.sh" "$r/"
    sed -e "s|@SLOT@|$n|g" -e "s|@RUNNER_DIR@|$r|g" -e "s|@HOME@|$home|g" "$dir/launchd.plist.template" \
        >"$home/Library/LaunchAgents/io.openwaters.slackwater.ci-runner.$n.plist"
    printf '%s\n' "io.openwaters.slackwater.ci-runner.$n" >>"$scratch/loaded"
done
mkdir -p "$home/Library/Logs"
cat >"$scratch/devices.json" <<'JSON'
{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
  {"name": "SlackwaterCI-1-iPhone", "udid": "1", "isAvailable": true}, {"name": "SlackwaterCI-1-iPad", "udid": "2", "isAvailable": true},
  {"name": "SlackwaterCI-2-iPhone", "udid": "3", "isAvailable": true}, {"name": "SlackwaterCI-2-iPad", "udid": "4", "isAvailable": true},
  {"name": "SlackwaterCI-3-iPhone", "udid": "5", "isAvailable": true}, {"name": "SlackwaterCI-3-iPad", "udid": "6", "isAvailable": true},
  {"name": "SlackwaterCI-3-iPhone-old", "udid": "7", "isAvailable": false}
]}}
JSON
cat >"$scratch/xctest.json" <<'JSON'
{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
  {"name": "Clone 1 of SlackwaterCI-3-iPad", "udid": "8", "isAvailable": true},
  {"name": "Clone 1 of SlackwaterCI-2-iPhone", "udid": "9", "isAvailable": true}
]}}
JSON
r3=$home/actions-runner/studio-3
plist3=$home/Library/LaunchAgents/io.openwaters.slackwater.ci-runner.3.plist
xctest=$home/Library/Developer/XCTestDevices
retired=$(printf '%s\n' \
    "launchctl bootout gui/$uid/io.openwaters.slackwater.ci-runner.3" \
    "rm -f $plist3" \
    "cd $r3 && ./config.sh remove --token rm" \
    'xcrun simctl shutdown 5' 'xcrun simctl delete 5' \
    'xcrun simctl shutdown 6' 'xcrun simctl delete 6' \
    'xcrun simctl shutdown 7' 'xcrun simctl delete 7' \
    "xcrun simctl --set $xctest shutdown 8" "xcrun simctl --set $xctest delete 8" \
    "rm -rf $r3")
out=$(install SLOTS=2 RUNNER_TOKEN_CMD='[ "$1" = remove-token ] && echo rm || echo tok')
same 'install retiring slot 3' "$retired" "$out"
# A slot that is retired, its plist and directory gone, gets nothing.
rm -rf "$r3" "$plist3"
grep -vxF io.openwaters.slackwater.ci-runner.3 "$scratch/loaded" >"$scratch/loaded.new"
mv "$scratch/loaded.new" "$scratch/loaded"
out=$(install SLOTS=2)
same 'install after slot 3 is retired' '' "$out"

printf 'runner install checks passed\n'
