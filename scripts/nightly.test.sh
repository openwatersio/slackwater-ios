#!/bin/zsh
set -euo pipefail

ROOT=${0:A:h:h}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
ORIGIN=$TMP/origin.git
REPO=$TMP/repo
STATE=$TMP/state
FAKEBIN=$TMP/bin
mkdir -p "$STATE" "$FAKEBIN"

# Exercise the real relative-path lock re-entry and cleanup without signing.
mkdir -p "$TMP/interrupt"/{scripts,bin}
cp "$ROOT"/scripts/{testflight,stillwell-test}.sh "$TMP/interrupt/scripts/"
cat > "$TMP/interrupt/bin/lockf" <<'EOF'
#!/bin/zsh
shift 3
exec "$@"
EOF
cat > "$TMP/interrupt/bin/node" <<'EOF'
#!/bin/zsh
[[ $2 == stage ]] || exit 1
touch build/StillwellBundle.swift
kill -TERM "$PPID"
exit 1
EOF
chmod +x "$TMP/interrupt/bin/"*
(
  cd "$TMP/interrupt/scripts"
  export PATH="$TMP/interrupt/bin:$PATH" STILLWELL_COMPARISON=1 BUILD_NUMBER=201.4.9
  export ASC_KEY_ID=test ASC_ISSUER_ID=test ASC_KEY=test SIGNING_P12=test SIGNING_P12_PASSWORD=test
  for entry in testflight.sh stillwell-test.sh; do
    result=0
    zsh "$entry" || result=$?
    [[ $result == 143 && ! -e ../build/StillwellBundle.swift ]] || exit 1
  done
)

git init --bare -q "$ORIGIN"
git init -q -b main "$REPO"
git -C "$REPO" config user.name 'Nightly Test'
git -C "$REPO" config user.email nightly@example.test
mkdir -p "$REPO/scripts" "$REPO/Slackwater.xcodeproj"
# Selection runs from the trigger revision. The candidate has no release script.
cp "$ROOT/scripts/nightly-validation.py" "$REPO/scripts/"
workflow_step() {
  ruby -ryaml -e 'puts YAML.safe_load(File.read(ARGV[0]), aliases: true).dig("jobs", ARGV[1], "steps").find { |step| step[ARGV[2]] == ARGV[3] }.fetch("run")' "$ROOT/.github/workflows/nightly.yml" "$@"
}
(cd "$ROOT" && RUNNER_TEMP=$TMP bash -e -c "$(workflow_step release name 'Preserve the release scripts')")
(cd "$ROOT" && RUNNER_TEMP=$TMP bash -e -c "$(workflow_step wait name 'Preserve the wait script')")
# Load the copied client before installing the Node stub to catch missing imports.
node "$TMP/asc.mjs" > /dev/null

cat > "$REPO/Slackwater.xcodeproj/project.xcproj" <<'EOF'
{
  "build-settings": {
    "MARKETING_VERSION": "1.13.0",
    "CURRENT_PROJECT_VERSION": "38",
  },
}
EOF
print 'base' > "$REPO/app.txt"
git -C "$REPO" add .
git -C "$REPO" commit -qm 'Release 1.13.0'
git -C "$REPO" tag v1.13.0
print 'changed' >> "$REPO/app.txt"
git -C "$REPO" commit -qam 'Feature after release'
git -C "$REPO" remote add origin "$ORIGIN"
git -C "$REPO" push -q -u origin main --tags

# Nightly leaves the suite to CI; any call here is a regression.
cat > "$REPO/scripts/test.sh" <<'EOF'
#!/bin/zsh
print 'test-called' >> "$NIGHTLY_STATE/events"
exit 1
EOF
cat > "$REPO/scripts/testflight.sh" <<'EOF'
#!/bin/zsh
set -euo pipefail
print "upload:$BUILD_NUMBER" >> "$NIGHTLY_STATE/events"
print "$BUILD_NUMBER" > "$NIGHTLY_STATE/asc-build"
if [[ -f "$NIGHTLY_STATE/processing" ]]; then
  mv "$NIGHTLY_STATE/processing" "$NIGHTLY_STATE/unlisted"
fi
if [[ -f "$NIGHTLY_STATE/group-pending" ]]; then
  mv "$NIGHTLY_STATE/group-pending" "$NIGHTLY_STATE/unassigned"
fi
git rev-parse HEAD > "$NIGHTLY_STATE/archive-sha"
[[ ${NIGHTLY_LIST_ERROR:-} != yes ]] || touch "$NIGHTLY_STATE/list-error"
if [[ -f "$NIGHTLY_STATE/list-errors-next" ]]; then
  mv "$NIGHTLY_STATE/list-errors-next" "$NIGHTLY_STATE/list-errors"
fi
BUILD=$BUILD_NUMBER
VERSION=1.13.0
EOF
# Exercise the real post-upload notes path as well as Nightly's caller.
sed -n '/^# What to Test/,$p' "$ROOT/scripts/testflight.sh" >> "$REPO/scripts/testflight.sh"
mkdir -p "$REPO/docs/release-notes"
print 'Nightly notes' > "$REPO/docs/release-notes/1.13.0.md"
chmod +x "$REPO/scripts/test.sh" "$REPO/scripts/testflight.sh"

cat > "$FAKEBIN/node" <<'EOF'
#!/bin/zsh
set -eu
if [[ $2 == highest-build && $1 -ef "$RUNNER_TEMP/asc.mjs" ]]; then
  build=$(< "$NIGHTLY_STATE/asc-build")
  [[ ${NIGHTLY_NUMBER_ERROR:-} != yes ]] || { print -u2 'upload lookup failed'; exit 1; }
  print "${NIGHTLY_RESERVED:-${build:-0}}"
elif [[ "$1 $2" == 'scripts/asc.mjs builds' ]]; then
  print 'listing' >> "$NIGHTLY_STATE/listings"
  build=$(< "$NIGHTLY_STATE/asc-build")
  pending=$(cat "$NIGHTLY_STATE/list-errors" 2>/dev/null || print 0)
  if (( pending > 0 )); then
    print $(( pending - 1 )) > "$NIGHTLY_STATE/list-errors"
    print -u2 "ASC API temporarily unavailable"
    exit 1
  fi
  [[ ! -f "$NIGHTLY_STATE/list-error" ]] || { print -u2 "ASC API unavailable"; exit 1; }
  groups='[Nightly]'
  processing=${NIGHTLY_PROCESSING_STATE:-VALID}
  pending=$(cat "$NIGHTLY_STATE/processing-listed" 2>/dev/null || print 0)
  if (( pending > 0 )); then
    processing=PROCESSING
    print $(( pending - 1 )) > "$NIGHTLY_STATE/processing-listed"
  fi
  [[ "${NIGHTLY_WRONG_GROUP:-}" == yes ]] && groups='[Nightly, Beta]'
  pending=$(cat "$NIGHTLY_STATE/unlisted" 2>/dev/null || print 0)
  if (( pending > 0 )); then
    print $(( pending - 1 )) > "$NIGHTLY_STATE/unlisted"
    exit 0
  fi
  # The first N listings show the build before its group assignment.
  pending=$(cat "$NIGHTLY_STATE/unassigned" 2>/dev/null || print 0)
  if (( pending > 0 )); then
    groups='[]'
    print $(( pending - 1 )) > "$NIGHTLY_STATE/unassigned"
  fi
  [[ -z $build ]] || print "11.13.0 ($build)  VALID  2026-09-15T09:00:00Z  [Beta]"
  [[ -z $build ]] || print "1.13.0 ($build)  $processing  2026-09-15T09:00:00Z  $groups"
elif [[ "$1 $2" == 'scripts/asc.mjs notes' ]]; then
  for counter in unlisted processing-listed; do
    pending=$(cat "$NIGHTLY_STATE/$counter" 2>/dev/null || print 0)
    (( pending == 0 )) || { print -u2 'notes called before Nightly finished waiting'; exit 1; }
  done
  print "$3" >> "$NIGHTLY_STATE/notes"
else
  print -u2 "unexpected node call: $*"
  exit 1
fi
EOF

cat > "$FAKEBIN/gh" <<'EOF'
#!/bin/zsh
set -euo pipefail
if [[ "$1 $2" == 'api user' ]]; then
  [[ $GH_TOKEN == test-release-token ]] || { print -u2 'HTTP 401'; exit 1; }
  exit 0
fi
if [[ "$1" == api && $2 == */workflows/nightly.yml/runs* ]]; then
  print "$NIGHTLY_LATEST_RUN"
  exit
fi
if [[ "$1" == api ]]; then
  [[ ${NIGHTLY_API_ERROR:-} != yes ]] || exit 1
  python3 - "$NIGHTLY_REPO" "$*" <<'PYGH'
import json, os, subprocess, sys
sha = os.environ.get("NIGHTLY_GREEN_SHA") or subprocess.check_output(["git", "-C", sys.argv[1], "rev-parse", "HEAD"], text=True).strip()
if "workflows/ci.yml" in sys.argv[2]:
    run = {"id": 123, "run_attempt": 1, "head_sha": sha, "head_branch": "main", "event": "push", "status": "completed", "conclusion": os.environ.get("NIGHTLY_CI_CONCLUSION", "success")}
    runs = [run]
    if "head_sha=" not in sys.argv[2] and os.environ.get("NIGHTLY_NEWER_SHA"):
        runs.insert(0, {**run, "id": 124, "head_sha": os.environ["NIGHTLY_NEWER_SHA"], "status": "in_progress", "conclusion": None})
    print(json.dumps([{"workflow_runs": runs}]))
else:
    names = ["Build for testing"] + [f"App tests · {s}{d}" for s in ("offline", "list", "transition", "detail", "premium", "rest") for d in ("", " · iPad")]
    print(json.dumps([{"jobs": [{"id": i, "run_attempt": 1, "name": n, "status": "completed", "conclusion": "success"} for i, n in enumerate(names)]}]))
PYGH
  exit
fi
[[ "$1 $2" == 'release create' ]] || { print -u2 "unexpected gh call: $*"; exit 1; }
[[ $GH_TOKEN == test-release-token && -s build/nightly-notes.md && " $* " == *' --prerelease '* ]]
[[ ${NIGHTLY_PUBLISH_ERROR:-} != yes ]] || { print -u2 'GitHub release API unavailable'; exit 1; }
tag=$3
shift 3
while [[ "$1" != --target ]]; do shift; done
git -C "$NIGHTLY_REPO" tag "$tag" "$2"
git -C "$NIGHTLY_REPO" push -q origin "$tag"
print "release:$tag" >> "$NIGHTLY_STATE/events"
EOF
chmod +x "$FAKEBIN/node" "$FAKEBIN/gh"

export PATH="$FAKEBIN:$PATH"
export NIGHTLY_STATE=$STATE
export NIGHTLY_REPO=$REPO
export GITHUB_REPOSITORY=example/slackwater
export NIGHTLY_POLL_SECONDS=0
export RUNNER_TEMP=$TMP
export GITHUB_WORKSPACE=$REPO
export TEST_RELEASE_TOKEN=test-release-token
fail() { print -u2 "check failed: $1"; exit 1; }
CHECK_CREDENTIAL=$(workflow_step authorize name 'Check the Nightly release credential')
BUILD_COMMAND=$(workflow_step release id build)
WAIT_COMMAND=$(workflow_step wait name 'Wait for processing and attach the release notes')
PUBLISH_COMMAND=$(workflow_step publish name 'Create the prerelease')
build_output() { sed -n "s/^$1=//p" "$STATE/build-output"; }
wait_nightly() (
  cd "$REPO"
  NIGHTLY_VERSION=$(build_output version) NIGHTLY_BUILD=$(build_output build) bash -e -c "$WAIT_COMMAND"
)
publish_nightly() (
  cd "$REPO"
  export NIGHTLY_SHA=$(git rev-parse HEAD)
  GH_TOKEN=$TEST_RELEASE_TOKEN NIGHTLY_TAG=$(build_output tag) NIGHTLY_TITLE=$(build_output title) bash -e -c "$PUBLISH_COMMAND"
)
nightly() (
  cd "$REPO"
  export GITHUB_OUTPUT="$STATE/build-output"
  : > "$GITHUB_OUTPUT"
  GH_TOKEN=$TEST_RELEASE_TOKEN bash -e -c "$CHECK_CREDENTIAL" || return $?
  bash -e -c "$BUILD_COMMAND" || return $?
  [[ -s "$GITHUB_OUTPUT" ]] || return 0
  wait_nightly || return $?
  publish_nightly
)
new_commit() { print "$1" >> "$REPO/app.txt"; git -C "$REPO" commit -qam "$1"; }

# A new app with no uploads yet numbers from Slackwater.xcodeproj/project.xcproj, commits nothing, and
# tags the commit it built.
: > "$STATE/asc-build"
head=$(git -C "$REPO" rev-parse HEAD)
SELECT_COMMAND=$(ruby -ryaml -e 'puts YAML.safe_load(File.read(ARGV[0]), aliases: true).dig("jobs", "authorize", "steps").find { |s| s["id"] == "select" }.fetch("run")' "$ROOT/.github/workflows/nightly.yml")
select_candidate() {
  : > "$STATE/output"
  (cd "$REPO" && GITHUB_SHA="$1" GITHUB_OUTPUT="$STATE/output" bash -e -c "$SELECT_COMMAND")
}
# No candidate skips release; an API outage must still fail the workflow step.
NIGHTLY_CI_CONCLUSION=failure select_candidate "$head"
[[ ! -s "$STATE/output" ]] || fail 'selection emitted an unvalidated SHA'
! STILLWELL=true NIGHTLY_CI_CONCLUSION=failure select_candidate "$head" || fail 'comparison silently skipped missing CI'
STILLWELL=true select_candidate "$head"
[[ $(< "$STATE/output") == "sha=$head" ]] || fail 'comparison did not select its validated SHA'
! NIGHTLY_API_ERROR=yes select_candidate "$head" || fail 'selection swallowed an API failure'
[[ ! -s "$STATE/output" ]] || fail 'API failure emitted a SHA'

export NIGHTLY_GREEN_SHA=$head
new_commit 'Still running CI'
export NIGHTLY_NEWER_SHA=$(git -C "$REPO" rev-parse HEAD)
! STILLWELL=true select_candidate "$NIGHTLY_NEWER_SHA" || fail 'comparison fell back to an older green commit'
select_candidate "$NIGHTLY_NEWER_SHA"
selected=$(< "$STATE/output")
[[ $selected == "sha=$head" ]] || fail "selected the pending commit: $selected"
git -C "$REPO" checkout -q --detach "${selected#sha=}"
unset NIGHTLY_GREEN_SHA NIGHTLY_NEWER_SHA
# A refusal is a quiet skip, not a red run.
NIGHTLY_CI_CONCLUSION=failure nightly | grep -q '::warning::Nightly blocked' || fail "refusal was not a warning"
[[ ! -e "$STATE/events" ]] || fail "published before full validation"
output=$(cd "$REPO" && GITHUB_OUTPUT="$STATE/build-output" zsh "$TMP/nightly.sh" 2>&1) && fail 'old workflow invocation uploaded a build'
[[ $output == *'Pass the workspace'* && ! -e "$STATE/events" ]] || fail "$output"
output=$(TEST_RELEASE_TOKEN= nightly 2>&1) && fail 'uploaded without a release credential'
[[ $output == *'Set NIGHTLY_RELEASE_TOKEN'* && ! -e "$STATE/events" ]] || fail "$output"
output=$(TEST_RELEASE_TOKEN=expired nightly 2>&1) && fail 'uploaded with an expired release credential'
[[ $output == *'HTTP 401'* && ! -e "$STATE/events" ]] || fail "$output"
nightly
diff -u <(printf 'upload:39\nrelease:nightly-1.13.0-39\n') "$STATE/events"
[[ $(git -C "$REPO" rev-parse HEAD) == $head ]]
[[ $(< "$STATE/archive-sha") == $head ]] || fail 'archived a commit other than the green selection'
[[ $(git -C "$REPO" rev-parse 'nightly-1.13.0-39^{commit}') == $head ]]
git -C "$REPO" diff --quiet
grep -q 'Feature after release' "$REPO/build/nightly-notes.md"

# A released commit is skipped at selection, before a macOS runner is needed.
! STILLWELL=true select_candidate "$head" || fail 'comparison silently skipped a tagged commit'
output=$(select_candidate "$head")
[[ $output == *'No changes since nightly-1.13.0-39'* && ! -s "$STATE/output" ]] || fail "selected a released commit: $output"
git -C "$REPO" tag v1.13.1-test "$head"
git -C "$REPO" tag -d nightly-1.13.0-39 > /dev/null
output=$(select_candidate "$head")
[[ $output == *'No changes since v1.13.1-test'* && ! -s "$STATE/output" ]] || fail "selected a commit with a version tag: $output"
git -C "$REPO" tag nightly-1.13.0-39 "$head"
git -C "$REPO" tag -d v1.13.1-test > /dev/null

# Rerunning only the upload job after the tag uploads nothing.
before=$(wc -l < "$STATE/events")
nightly
[[ $(wc -l < "$STATE/events") == $before ]]

# ASC is ahead of Slackwater.xcodeproj/project.xcproj now, so it sets the number.
new_commit 'Another feature'
nightly
tail -2 "$STATE/events" | diff -u - <(printf 'upload:40\nrelease:nightly-1.13.0-40\n')
grep -q 'Another feature' "$REPO/build/nightly-notes.md"
! grep -q 'Feature after release' "$REPO/build/nightly-notes.md" || fail 'notes repeat commits from before the last tag'

# A build listed before its group assignment is waited for, then tagged.
new_commit 'Late group'
print 3 > "$STATE/group-pending"
nightly
tail -2 "$STATE/events" | diff -u - <(printf 'upload:41\nrelease:nightly-1.13.0-41\n')

# Listing can take the full 15 minutes, with a separate group wait afterward.
new_commit 'Slow processing'
print 30 > "$STATE/processing"
print 10 > "$STATE/group-pending"
nightly
tail -2 "$STATE/events" | diff -u - <(printf 'upload:42\nrelease:nightly-1.13.0-42\n')

# An upload never listed has its own timeout and creates no release.
new_commit 'Never listed'
print 99 > "$STATE/processing"
output=$(nightly 2>&1) && fail 'an unlisted build passed'
[[ $output == *'never listed on App Store Connect after 15 minutes'* ]] || fail "$output"
[[ $(< "$STATE/unlisted") == 68 ]] || fail 'listing wait exceeded its budget'
rm "$STATE/unlisted"

# Rerunning only the wait finishes the same build without another upload.
print 99 > "$STATE/unlisted"
output=$(wait_nightly 2>&1) && fail 'a rerun passed an unlisted build'
print 1 > "$STATE/unlisted"
before=$(wc -l < "$STATE/events")
wait_nightly
[[ $(wc -l < "$STATE/events") == $before ]] || fail 'rerunning the wait uploaded or released'

# A rerun of an older run's wait stops once a newer Nightly has run.
OVERTAKEN=$(workflow_step wait name 'Refuse an upload that a newer Nightly has overtaken')
GITHUB_RUN_ID=7 NIGHTLY_LATEST_RUN=7 bash -e -c "$OVERTAKEN" || fail 'refused the latest run'
output=$(GITHUB_RUN_ID=7 NIGHTLY_LATEST_RUN=8 bash -e -c "$OVERTAKEN" 2>&1) && fail 'accepted an overtaken run'
[[ $output == *'run 8 is newer'* ]] || fail "$output"

# A build that reaches an external group is not tagged.
new_commit 'Third feature'
output=$(NIGHTLY_WRONG_GROUP=yes nightly 2>&1) && fail 'a build in an external group passed'
[[ $output == *'wrong group'* ]] || fail "$output"
! grep -q 'release:nightly-1.13.0-44' "$STATE/events" || fail 'a build in an external group was tagged'

# A group that never shows still fails.
new_commit 'Never assigned'
print 99 > "$STATE/group-pending"
output=$(nightly 2>&1) && fail 'a build with no group passed'
[[ $output == *'listed without a group after 5 minutes'* ]] || fail "$output"
! grep -Eq 'release:nightly-1.13.0-(43|44|45)' "$STATE/events" || fail 'a timed-out build was tagged'
[[ $(< "$STATE/unassigned") == 88 ]] || fail 'group wait exceeded its budget'
rm "$STATE/unassigned"

# A listed build may still be processing even with its group already assigned.
new_commit 'Listed but processing'
print 35 > "$STATE/processing-listed"
print 10 > "$STATE/group-pending"
nightly
[[ $(< "$STATE/processing-listed") == 0 ]] || fail 'did not wait for processing'

# Processing keeps its 30-minute budget.
new_commit 'Processing timeout'
before=$(wc -l < "$STATE/listings")
output=$(NIGHTLY_PROCESSING_STATE=PROCESSING nightly 2>&1) && fail 'a processing build passed'
[[ $output == *'still processing after 30 minutes'* ]] || fail "$output"
(( $(wc -l < "$STATE/listings") - before == 61 )) || fail 'processing wait exceeded its budget'

# Terminal processing failures fail immediately.
new_commit 'Invalid upload'
output=$(NIGHTLY_PROCESSING_STATE=INVALID nightly 2>&1) && fail 'an invalid build passed'
[[ $output == *'failed processing'* ]] || fail "$output"

new_commit 'API unavailable'
before=$(wc -l < "$STATE/listings")
output=$(NIGHTLY_LIST_ERROR=yes nightly 2>&1) && fail 'an API failure passed'
[[ $output == *'ASC API unavailable'* && $output == *'failed after 3 retries'* && $output != *'never listed'* ]] || fail 'API failure disguised as processing timeout'
(( $(wc -l < "$STATE/listings") - before == 4 )) || fail 'API retry limit exceeded'
! grep -q 'release:nightly-1.13.0-49' "$STATE/events" || fail 'API failure created a release'
rm "$STATE/list-error"

new_commit 'Transient API errors'
print 3 > "$STATE/list-errors-next"
nightly
tail -2 "$STATE/events" | diff -u - <(printf 'upload:50\nrelease:nightly-1.13.0-50\n')

# Notes target each VALID upload, except one in an external group (44).
diff -u <(printf '39\n40\n41\n42\n43\n45\n46\n50\n') "$STATE/notes"

# Manual uploads still attach notes through the real nondeferred tail.
(cd "$REPO" && BUILD_NUMBER=51 ./scripts/testflight.sh)
[[ $(tail -1 "$STATE/notes") == 51 ]] || fail 'manual upload did not attach notes'

# Retrying publication reuses the build and notes from the completed upload.
new_commit 'Retry the GitHub publication'
output=$(NIGHTLY_PUBLISH_ERROR=yes nightly 2>&1) && fail 'publication failure was swallowed'
[[ $output == *'GitHub release API unavailable'* && $(tail -1 "$STATE/events") == 'upload:52' ]] || fail "$output"
publish_nightly
tail -2 "$STATE/events" | diff -u - <(printf 'upload:52\nrelease:nightly-1.13.0-52\n')

# Apple can reserve a number before the upload appears in TestFlight's builds.
new_commit 'Upload still processing'
print 108 > "$STATE/asc-build"
before=$(wc -l < "$STATE/events")
output=$(NIGHTLY_NUMBER_ERROR=yes nightly 2>&1) && fail 'archived without checking uploads'
[[ $output == *'upload lookup failed'* && $(wc -l < "$STATE/events") == $before ]] || fail "$output"
NIGHTLY_RESERVED=109 nightly
tail -2 "$STATE/events" | diff -u - <(printf 'upload:110\nrelease:nightly-1.13.0-110\n')

new_commit 'Opt-in comparison'
STILLWELL_COMPARISON=1 nightly
tail -2 "$STATE/events" | diff -u - <(printf 'upload:111.4.9\nrelease:nightly-1.13.0-111.4.9\n')
[[ $(tail -1 "$STATE/notes") == 111.4.9 ]] || fail 'comparison build number lost when attaching notes'
grep -q 'Not for navigation' "$REPO/build/nightly-notes.md"
! STILLWELL_COMPARISON=1 nightly || fail 'comparison quietly skipped a duplicate upload'

mv "$REPO/docs/release-notes/1.13.0.md" "$STATE/saved.md"
(cd "$REPO" && BUILD_NUMBER=112.4.9 ./scripts/testflight.sh)
[[ $(tail -1 "$STATE/notes") == 112.4.9 ]] || fail 'manual comparison upload omitted the warning'

! grep -q 'test-called' "$STATE/events" || fail 'nightly ran the test suite'
print 'nightly release checks passed'
