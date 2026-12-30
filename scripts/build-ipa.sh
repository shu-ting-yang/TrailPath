#!/usr/bin/env bash
# Build TrailPath.ipa for SideStore. Runs on a macOS GitHub Actions runner.
# The IPA is ad-hoc signed WITH the real entitlements embedded, so SideStore
# can see the HealthKit capability when it re-signs with a free Apple ID.
# A plain unsigned IPA carries no entitlements and HealthKit silently fails.
set -euo pipefail

BUILD_NUMBER="${BUILD_NUMBER:-${GITHUB_RUN_NUMBER:-1}}"
VERSION="1.0.${BUILD_NUMBER}"
ARCHIVE_PATH="${RUNNER_TEMP:-/tmp}/TrailPath.xcarchive"
OUTPUT_DIR="${OUTPUT_DIR:-dist}"
mkdir -p "$OUTPUT_DIR"

echo "Building TrailPath version ${VERSION} (build ${BUILD_NUMBER})"

if ! xcodebuild archive \
  -project TrailPath.xcodeproj \
  -scheme TrailPath \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE_PATH" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO > /tmp/xcodebuild.log 2>&1; then
  grep -E "error:|BUILD FAILED" /tmp/xcodebuild.log | head -20 | while IFS= read -r line; do echo "::error::$line"; done
  tail -50 /tmp/xcodebuild.log
  exit 65
fi
tail -5 /tmp/xcodebuild.log

APP_PATH="$(find "$ARCHIVE_PATH/Products/Applications" -maxdepth 1 -name '*.app' | head -1)"
if [ -z "$APP_PATH" ]; then echo "No .app found in archive" >&2; exit 1; fi
echo "App: $APP_PATH"

# Automatic version/build numbering.
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$APP_PATH/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER}" "$APP_PATH/Info.plist"

# Ad-hoc sign with the real entitlements (HealthKit) embedded.
# Sign nested code first, then the app itself.
find "$APP_PATH" -type d \( -name '*.appex' -o -name '*.framework' -o -name '*.dylib' \) -print0 |
  while IFS= read -r -d '' item; do
    codesign --force --sign - --timestamp=none "$item" || true
  done
codesign --force --sign - --timestamp=none \
  --entitlements TrailPath/TrailPath.entitlements "$APP_PATH"

# Assert the HealthKit entitlement really is in the signed app.
echo "Embedded entitlements:"
codesign -d --entitlements :- "$APP_PATH" 2>/dev/null | tee /tmp/entitlements.txt
grep -q "com.apple.developer.healthkit" /tmp/entitlements.txt || {
  echo "ERROR: HealthKit entitlement missing from signed app" >&2; exit 1; }

# Package as IPA (Payload/TrailPath.app).
rm -rf Payload
mkdir Payload
cp -R "$APP_PATH" Payload/
ditto -c -k --sequesterRsrc --keepParent Payload "$OUTPUT_DIR/TrailPath.ipa"
rm -rf Payload

SIZE="$(stat -f%z "$OUTPUT_DIR/TrailPath.ipa")"
echo "IPA: $OUTPUT_DIR/TrailPath.ipa (${SIZE} bytes)"
# Emit values for later workflow steps.
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  { echo "version=${VERSION}"; echo "build=${BUILD_NUMBER}"; echo "size=${SIZE}"; } >> "$GITHUB_OUTPUT"
fi
