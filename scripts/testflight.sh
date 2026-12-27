#!/bin/zsh
# Archive, export, and upload Slackwater to TestFlight — fully headless.
# Credentials come from the environment (repo secrets in the Nightly
# workflow; see docs/testflight.md for the one-time setup and local runs):
#   ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY    App Store Connect API key (.p8 contents)
#   SIGNING_P12, SIGNING_P12_PASSWORD     Apple Distribution identity, base64 .p12
set -euo pipefail
script=${0:A}
cd "$(dirname "$0")/.."
(( $# == 0 )) || { print -u2 'testflight.sh takes no arguments; use Promote Nightly to Beta for releases'; exit 1; }

: "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_KEY:?}" "${SIGNING_P12:?}" "${SIGNING_P12_PASSWORD:?}"
mkdir -p build
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
if [[ -z ${SLACKWATER_ARCHIVE_LOCK:-} ]]; then
  export SLACKWATER_ARCHIVE_LOCK=1
  exec lockf -t 0 build/xcodebuild.lock zsh "$script"
fi
comparison=()
if [[ ${STILLWELL_COMPARISON:-0} == 1 ]]; then
  [[ ${BUILD_NUMBER:-} == <->.4.9 ]] || { echo "Expected a comparison build number" >&2; exit 1; }
  [[ ! -e build/StillwellBundle.swift ]] || { echo "Existing Stillwell input in build/" >&2; exit 1; }
  trap 'rm -f build/StillwellBundle.swift' EXIT
  node scripts/stillwell.mjs stage
  comparison=(STILLWELL_EXCLUDE= STILLWELL_FLAG=STILLWELL_COMPARISON)
elif [[ ${BUILD_NUMBER:-} == <->.4.9 ]]; then
  echo "Reserved comparison build number" >&2
  exit 1
fi
unset STILLWELL_MODELS
TMP=$(mktemp -d)
P8=$TMP/AuthKey_$ASC_KEY_ID.p8
print -r -- "$ASC_KEY" > $P8

# A throwaway keychain holding only the distribution identity. Non-GUI
# sessions see the login keychain as locked, and a keychain with one identity
# makes "Apple Distribution" unambiguous.
KC=$TMP/signing.keychain-db
KC_PASS=$(uuidgen)
OLD_KCS=("${(@f)$(security list-keychains -d user | tr -d ' "')}")
cleanup() {
  if (( ${#comparison} )); then rm -f build/StillwellBundle.swift; fi
  security list-keychains -d user -s "${OLD_KCS[@]}"
  security delete-keychain $KC 2>/dev/null || true
  rm -rf $TMP
}
trap cleanup EXIT
security create-keychain -p "$KC_PASS" $KC
security set-keychain-settings -lut 21600 $KC
security unlock-keychain -p "$KC_PASS" $KC
print -r -- "$SIGNING_P12" | base64 --decode > $TMP/signing.p12
security import $TMP/signing.p12 -k $KC -P "$SIGNING_P12_PASSWORD" -T /usr/bin/codesign -T /usr/bin/security
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PASS" $KC > /dev/null
security list-keychains -d user -s $KC "${OLD_KCS[@]}"

node scripts/asc.mjs install-profiles "Slackwater App Store" "Slackwater Widgets App Store" \
  "Slackwater Watch App Store" "Slackwater Watch Widgets App Store"

# -clonedSourcePackagesDirPath: repo-local SPM cache so CLI builds never share
# ~/Library/Caches/org.swift.swiftpm with the Xcode GUI — two resolvers racing
# on the MapLibre binary artifact corrupts the shared cache ("already exists
# in file system", 2026-07-31). Agent-run builds should pass the same flag.
# BUILD_NUMBER overrides Slackwater.xcodeproj/project.xcproj's CURRENT_PROJECT_VERSION for every
# target, the widget included (nightly.sh numbers builds from ASC this way).
xcodebuild archive -project Slackwater.xcodeproj -scheme Slackwater \
  -destination 'generic/platform=iOS' -archivePath build/Slackwater.xcarchive \
  -clonedSourcePackagesDirPath build/SourcePackages \
  "${comparison[@]}" ${BUILD_NUMBER:+CURRENT_PROJECT_VERSION=$BUILD_NUMBER}

archived=$(/usr/libexec/PlistBuddy -c 'Print :ApplicationProperties:CFBundleVersion' build/Slackwater.xcarchive/Info.plist)
if [[ $archived == <->.4.9 || ${#comparison} != 0 ]]; then
  [[ ${#comparison} != 0 && $archived == "$BUILD_NUMBER" ]] || { echo "Comparison archive identity mismatch" >&2; exit 1; }
fi

cat > build/exportUpload.plist <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <!-- Defaults to YES, and that default is why builds 1-21 numbered themselves:
       Xcode rewrites CFBundleVersion to the next number free on App Store
       Connect at upload time, so the archive's own build number never mattered
       and the ASC number was an upload counter. NO makes Slackwater.xcodeproj/project.xcproj's
       CURRENT_PROJECT_VERSION the build number. It must exceed the highest
       already uploaded or the upload is rejected as a duplicate. -->
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>signingStyle</key><string>manual</string>
  <key>teamID</key><string>Z59BQLF5VQ</string>
  <key>signingCertificate</key><string>Apple Distribution</string>
  <!-- Every signed bundle in the archive needs an entry, the appexes and the
       watch app included: an app's profile does not cover what it embeds, and
       a missing entry fails the export AFTER a successful archive. -->
  <key>provisioningProfiles</key>
  <dict>
    <key>io.openwaters.slackwater</key><string>Slackwater App Store</string>
    <key>io.openwaters.slackwater.widgets</key><string>Slackwater Widgets App Store</string>
    <key>io.openwaters.slackwater.watchkitapp</key><string>Slackwater Watch App Store</string>
    <key>io.openwaters.slackwater.watchkitapp.widgets</key><string>Slackwater Watch Widgets App Store</string>
  </dict>
</dict>
</plist>
EOF

xcodebuild -exportArchive -archivePath build/Slackwater.xcarchive \
  -exportOptionsPlist build/exportUpload.plist -exportPath build/upload \
  -allowProvisioningUpdates \
  -authenticationKeyPath $P8 \
  -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID

echo "Uploaded. Build appears in App Store Connect → TestFlight in ~5–15 min (processing)."

# Name the build we just uploaded. Bare `promote` takes the newest build ASC
# LISTS, and a fresh upload takes minutes to be listed at all — build 23's
# promote landed on build 22 that way, then 422'd on its already-reviewed state.
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :ApplicationProperties:CFBundleVersion' \
  build/Slackwater.xcarchive/Info.plist)
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :ApplicationProperties:CFBundleShortVersionString' \
  build/Slackwater.xcarchive/Info.plist)

# What to Test, from the repo rather than the ASC UI — typed by hand it lands on
# whatever build is selected, which is how builds 22 and 23 shipped with none and
# build 21 ended up carrying 0.6.0's. Waits out processing, like promote does.
# Nightly owns its processing deadline and attaches notes after that wait.
if [[ ${TESTFLIGHT_DEFER_NOTES:-0} == 1 ]]; then
  echo 'Release notes deferred to Nightly’s processing wait.'
  exit 0
fi
NOTES=docs/release-notes/$VERSION.md
if [[ -f $NOTES ]]; then
  node scripts/asc.mjs notes "$BUILD" "$NOTES"
elif [[ $BUILD == <->.4.9 ]]; then
  node scripts/asc.mjs notes "$BUILD" /dev/null
else
  echo "no $NOTES — build $BUILD ships with no release notes"
fi

echo 'Nightly has it. It remains Nightly-only until the Promote Nightly to Beta release pull request merges.'

node scripts/asc.mjs builds
