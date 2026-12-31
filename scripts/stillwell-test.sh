#!/bin/zsh
# Ordinary CI builds omit the comparison. Exercise the opt-in path on the
# exact main commit and model package before giving the archive a signing key.
set -euo pipefail
script=${0:A}
cd "${0:A:h:h}"
mkdir -p build
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
if [[ -z ${SLACKWATER_TEST_LOCK:-} ]]; then
  export SLACKWATER_TEST_LOCK=1
  exec lockf -t 0 build/xcodebuild.lock zsh "$script"
fi
[[ ! -e build/StillwellBundle.swift ]] || { echo "Existing Stillwell input in build/" >&2; exit 1; }
trap 'rm -f build/StillwellBundle.swift' EXIT
node scripts/stillwell.mjs stage
unset STILLWELL_MODELS
# Wake CoreSimulator before Xcode enumerates destinations on a fresh runner.
xcrun simctl list devices available >/dev/null
echo "Building the Stillwell comparison for testing"
xcodebuild -quiet build-for-testing \
  -project Slackwater.xcodeproj -scheme Slackwater -testPlan Slackwater \
  -destination "platform=iOS Simulator,name=iPhone 17${SLACKWATER_SIM_OS:+,OS=$SLACKWATER_SIM_OS}" \
  -derivedDataPath build/DerivedData -clonedSourcePackagesDirPath build/SourcePackages \
  STILLWELL_EXCLUDE= STILLWELL_FLAG=STILLWELL_COMPARISON
products=(build/DerivedData/Build/Products/Slackwater_Slackwater_iphonesimulator*.xctestrun)
(( ${#products} == 1 )) || { echo "Expected one Slackwater test product" >&2; exit 1; }
export SLACKWATER_XCTESTRUN=$products[1]
if [[ ${GITHUB_ACTIONS:-} == true ]]; then
  # Same cold-start precautions as the hosted app tests. Use a disposable
  # simulator so the warm-up never uninstalls someone's existing app.
  export SLACKWATER_SIMS="Stillwell iPhone 17"
  runtime="com.apple.CoreSimulator.SimRuntime.iOS-${SLACKWATER_SIM_OS//./-}"
  udid=$(xcrun simctl create "$SLACKWATER_SIMS" "iPhone 17" "$runtime")
  trap 'rm -f build/StillwellBundle.swift; xcrun simctl delete "$udid"' EXIT
  xcrun simctl bootstatus "$udid" -b
  xcrun simctl install "$udid" build/DerivedData/Build/Products/Debug-iphonesimulator/Slackwater.app
  xcrun simctl launch "$udid" io.openwaters.slackwater -noCloudSync -chartPacksOff -currentFillOff \
    -uiTestQuiet -networkKillSwitch -seedLocationAsk -seedTour
  sleep 45
  xcrun simctl uninstall "$udid" io.openwaters.slackwater
fi
export SLACKWATER_ONLY=SlackwaterTests/StillwellDemoTests,SlackwaterTests/DetailLeadTests/testStillwellWeakDirectionUsesFullSpeedAndHidesSet,SlackwaterUITests/StillwellDrawerTests
SLACKWATER_TEST_PROGRESS=1 ./scripts/test.sh
sim=${SLACKWATER_SIMS:-iPhone 17}
xcrun xcresulttool get test-results tests --path "build/results-fast-${sim// /_}.xcresult" | node scripts/stillwell.mjs verify-tests
