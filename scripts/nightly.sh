#!/bin/zsh
# Upload a Nightly-only build from trusted main. The workflow owns the trigger
# gate; require the full CI suite for this exact checkout before archiving.
#
# Nothing is committed. The build number comes from App Store Connect and is
# passed to the archive, so Slackwater.xcodeproj/project.xcproj's CURRENT_PROJECT_VERSION only floors it.
# The nightly-<version>-<build> tag on the built commit is the record.
# nightly-wait.sh follows the upload through App Store Connect on Linux.
set -euo pipefail
SCRIPT_DIR=${0:A:h}
cd "${1:?Pass the workspace from the Nightly upload step}"

SHA=$(git rev-parse HEAD)
# Selection already skips a released commit; this covers a rerun of only the
# upload job after its build was tagged.
MARKER=$(git describe --tags --abbrev=0 --match 'v*' --match 'nightly-*' "$SHA" 2>/dev/null || true)
if [[ -n $MARKER && $(git rev-parse "$MARKER^{commit}") == $SHA ]]; then
  if [[ ${STILLWELL_COMPARISON:-0} == 1 ]]; then
    echo "This comparison commit already shipped as $MARKER." >&2
    exit 1
  fi
  echo "No changes since $MARKER."
  exit 0
fi

# Exit 3 is the gate refusing an unvalidated commit: nothing to release, not a failure.
python3 "$SCRIPT_DIR/nightly-validation.py" "$SHA" || {
  code=$?
  [[ $code == 3 && ${STILLWELL_COMPARISON:-0} != 1 ]] && exit 0
  exit 1
}

: "${GITHUB_OUTPUT:?Nightly uploads require a GitHub Actions step output file}"

VERSION=$(plutil -extract build-settings.MARKETING_VERSION raw -o - Slackwater.xcodeproj/project.xcproj)
CURRENT_BUILD=$(plutil -extract build-settings.CURRENT_PROJECT_VERSION raw -o - Slackwater.xcodeproj/project.xcproj)
ASC_BUILD=$(node "$SCRIPT_DIR/asc.mjs" highest-build)
if [[ -z $VERSION || $CURRENT_BUILD != <-> || $ASC_BUILD != <-> ]]; then
  echo "Could not determine the current version/build from Slackwater.xcodeproj/project.xcproj and App Store Connect." >&2
  exit 1
fi
NEXT_BUILD=$(( CURRENT_BUILD > ASC_BUILD ? CURRENT_BUILD + 1 : ASC_BUILD + 1 ))
# Reserve a bundle version suffix that survives upload and Beta promotion.
if [[ ${STILLWELL_COMPARISON:-0} == 1 ]]; then
  NEXT_BUILD="$NEXT_BUILD.4.9"
fi
echo "Archiving $VERSION ($NEXT_BUILD). Highest whole-number part across builds and uploads: $ASC_BUILD."

mkdir -p build
NOTES=build/nightly-notes.md
{
  echo "Nightly $VERSION ($NEXT_BUILD)"
  if [[ ${STILLWELL_COMPARISON:-0} == 1 ]]; then
    echo "TestFlight only. Experimental Stillwell comparison at Deception Pass. Not for navigation. Do not submit this build to the App Store. With Premium or a free day, tap the arrow beside the speed."
  fi
  echo
  if [[ -n $MARKER ]]; then
    git log --first-parent --format='· %s' "$MARKER..$SHA"
  else
    git log --first-parent --format='· %s' "$SHA"
  fi
} > "$NOTES"

TESTFLIGHT_DEFER_NOTES=1 BUILD_NUMBER=$NEXT_BUILD ./scripts/testflight.sh

printf 'tag=nightly-%s-%s\ntitle=Nightly %s (%s)\nversion=%s\nbuild=%s\n' \
  "$VERSION" "$NEXT_BUILD" "$VERSION" "$NEXT_BUILD" "$VERSION" "$NEXT_BUILD" >> "$GITHUB_OUTPUT"
