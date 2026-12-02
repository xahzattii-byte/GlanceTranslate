#!/usr/bin/env bash
# Build GlanceTranslate.app without Xcode, using the Command Line Tools only.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/build/GlanceTranslate.app"
MACOS="$APP/Contents/MacOS"
RES="$APP/Contents/Resources"

if [ ! -f "$ROOT/Resources/local_dict.json" ]; then
  echo "offline dictionary missing - downloading ECDICT (~66 MB, one time)..."
  bash "$ROOT/tools/fetch_dictionary.sh"
fi

if [ ! -f "$ROOT/Resources/local_dict.json" ]; then
  echo "error: Resources/local_dict.json is missing. Run tools/fetch_dictionary.sh first." >&2
  exit 1
fi

rm -rf "$APP"
mkdir -p "$MACOS" "$RES"

echo "[1/4] compiling Swift sources..."
swiftc -O -swift-version 5 -parse-as-library \
  -target arm64-apple-macosx26.0 \
  -o "$MACOS/GlanceTranslate" \
  "$ROOT"/Sources/*.swift

echo "[2/4] assembling app bundle..."
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/local_dict.json" "$RES/local_dict.json"
if [ -f "$ROOT/Resources/LICENSE.ECDICT" ]; then
  cp "$ROOT/Resources/LICENSE.ECDICT" "$RES/LICENSE.ECDICT"
fi
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Resources/AppIcon.icns" "$RES/AppIcon.icns"
fi

echo "[3/4] ad-hoc code signing (stable designated requirement)..."
# Keep the designated requirement tied to the bundle identifier only (no cdhash).
# An ad-hoc signature otherwise changes on every rebuild and invalidates the
# Accessibility grant each time, forcing the user to re-authorise repeatedly.
if /usr/bin/codesign --force --sign - \
  --identifier com.workbuddy.glancetranslate \
  --requirements '=designated => identifier "com.workbuddy.glancetranslate"' \
  "$APP" >/dev/null 2>&1; then
  echo "signature: ad-hoc"
else
  echo "signature: unsigned (app can still be opened via right-click > Open)"
fi

echo "[4/4] verifying..."
file "$MACOS/GlanceTranslate"
du -sh "$APP"
echo "built: $APP"
