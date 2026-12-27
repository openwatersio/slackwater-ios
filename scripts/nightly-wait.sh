#!/bin/bash
# Wait for an uploaded Nightly build to finish processing on App Store Connect,
# attach its What to Test notes, and check that only the Nightly group has it.
# Runs on Linux, so the wait does not hold a macOS runner.
set -euo pipefail
cd "${1:?usage: nightly-wait.sh <workspace> <version> <build>}"
VERSION=${2:?Pass the uploaded version}
BUILD=${3:?Pass the uploaded build number}

# An unlisted upload gets 15 minutes; total processing keeps its 30-minute
# allowance. Automatic group assignment has a separate five-minute budget.
UNLISTED_POLLS=0
PROCESSING_POLLS=0
UNGROUPED_POLLS=0
NOTES_ATTACHED=0
API_FAILURES=0
while true; do
  if ! ASC_BUILDS=$(node scripts/asc.mjs builds); then
    if (( API_FAILURES >= 3 )); then
      echo "App Store Connect build listing failed after 3 retries." >&2
      exit 1
    fi
    API_FAILURES=$(( API_FAILURES + 1 ))
    echo "App Store Connect build listing failed; retry $API_FAILURES/3." >&2
    sleep "${NIGHTLY_POLL_SECONDS:-30}"
    continue
  fi
  BUILD_ROW=$(awk -v prefix="$VERSION ($BUILD)  " 'index($0, prefix) == 1 { print; exit }' <<< "$ASC_BUILDS")
  if [[ $BUILD_ROW == *'  INVALID  '* || $BUILD_ROW == *'  FAILED  '* ]]; then
    echo "Build failed processing: $BUILD_ROW" >&2
    exit 1
  fi
  if [[ -z $BUILD_ROW || $BUILD_ROW == *'  PROCESSING  '* ]]; then
    if [[ -z $BUILD_ROW ]] && (( UNLISTED_POLLS >= 30 )); then
      echo "Build $VERSION ($BUILD) never listed on App Store Connect after 15 minutes." >&2
      exit 1
    fi
    if (( PROCESSING_POLLS >= 60 )); then
      echo "Build still processing after 30 minutes: $BUILD_ROW" >&2
      exit 1
    fi
    [[ -n $BUILD_ROW ]] || UNLISTED_POLLS=$(( UNLISTED_POLLS + 1 ))
    PROCESSING_POLLS=$(( PROCESSING_POLLS + 1 ))
  else
    if [[ $BUILD_ROW != *'  VALID  '* ]]; then
      echo "Build has unexpected processing state: $BUILD_ROW" >&2
      exit 1
    fi
    # Check the group first: once a build is in Beta, promotion owns its notes.
    if [[ $BUILD_ROW != *'  []' && $BUILD_ROW != *'  [Nightly]' ]]; then
      echo "Build listed in the wrong group: $BUILD_ROW" >&2
      exit 1
    fi
    if (( NOTES_ATTACHED == 0 )); then
      RELEASE_NOTES=docs/release-notes/$VERSION.md
      if [[ -f $RELEASE_NOTES ]]; then
        node scripts/asc.mjs notes "$BUILD" "$RELEASE_NOTES"
      elif [[ $BUILD =~ ^[0-9]+\.4\.9$ ]]; then
        # asc.mjs adds the comparison warning even without version notes.
        node scripts/asc.mjs notes "$BUILD" /dev/null
      else
        echo "no $RELEASE_NOTES — build $BUILD ships with no release notes"
      fi
      NOTES_ATTACHED=1
    fi
    if [[ $BUILD_ROW == *'  [Nightly]' ]]; then
      break
    fi
    if (( UNGROUPED_POLLS >= 10 )); then
      echo "Build listed without a group after 5 minutes: $BUILD_ROW" >&2
      exit 1
    fi
    UNGROUPED_POLLS=$(( UNGROUPED_POLLS + 1 ))
  fi
  sleep "${NIGHTLY_POLL_SECONDS:-30}"
done
