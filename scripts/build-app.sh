#!/bin/bash
# Builds build/kyber.app with Swift Package Manager (works with Command Line Tools; no Xcode needed).
#   scripts/build-app.sh            release build + self-test + bundle
#   scripts/build-app.sh --no-test  skip the self-test
# Signing: uses $KYBER_SIGN_IDENTITY if set (an Apple Development identity keeps the
# System Audio Recording grant across rebuilds, NFR-10); otherwise signs ad hoc.
set -euo pipefail
cd "$(dirname "$0")/.."

RUN_TESTS=1
[[ "${1:-}" == "--no-test" ]] && RUN_TESTS=0

APP=build/kyber.app
BUNDLE_ID="${KYBER_BUNDLE_ID:-app.kyber.kyber}"
VERSION="${KYBER_VERSION:-1.0.0}"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"

echo "› compiling (release, arm64)"
swift build -c release --arch arm64 2>&1 | grep -v -E "PlatformPath|xcrun: error|could not determine XCTest|^\s*$" || true
BIN="$(swift build -c release --arch arm64 --show-bin-path 2>/dev/null)"
[[ -x "$BIN/Kyber" ]] || { echo "build failed: $BIN/Kyber missing"; exit 1; }

if [[ $RUN_TESTS == 1 ]]; then
  echo "› self-test"
  "$BIN/kyber-selftest" | tail -1
fi

echo "› assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Fonts"
cp "$BIN/Kyber" "$APP/Contents/MacOS/Kyber"
cp Resources/kyber-logo.png "$APP/Contents/Resources/"
cp Resources/Fonts/*.ttf "$APP/Contents/Resources/Fonts/"
cp Vendor/SyncForgeKit/LICENSE "$APP/Contents/Resources/SyncForge-LICENSE.txt"

# App icon from the logo.
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/kyber-logo.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d Resources/kyber-logo.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>Kyber</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleName</key><string>kyber.</string>
  <key>CFBundleDisplayName</key><string>kyber.</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAudioCaptureUsageDescription</key>
  <string>kyber. plays what your Mac is playing on your speakers. Audio is never recorded or saved.</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>kyber. listens for a short chirp from each speaker to line up their timing. Nothing is recorded or saved.</string>
</dict>
</plist>
PLIST

IDENTITY="${KYBER_SIGN_IDENTITY:--}"
echo "› signing ($([[ $IDENTITY == "-" ]] && echo "ad hoc" || echo "$IDENTITY"))"
# Hardened runtime blocks the microphone unless the app claims audio input (mic sync).
ENTITLEMENTS="$(mktemp -d)/kyber.entitlements"
cat > "$ENTITLEMENTS" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.device.audio-input</key><true/>
</dict>
</plist>
ENT
codesign --force --options runtime --timestamp=none --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

echo "✓ $APP ($(du -sh "$APP" | cut -f1))"
