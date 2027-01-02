#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
VERSION=0.3.0
CHANNEL="${LAYOUT_SWITCHER_CHANNEL:-release}"
case "$CHANNEL" in dev.3|dev.4|dev.5|qa|release) ;; *) echo "Unknown build channel" >&2; exit 1;; esac
APP="${LAYOUT_SWITCHER_BUILD_APP:-$ROOT/dist/Layout Switcher.app}"
CACHE="$ROOT/.build/module-cache"
# Never build over a previous bundle: stale private sounds could leak into a release.
if [ -e "$APP" ]; then
  echo "Build destination already exists. Use a fresh LAYOUT_SWITCHER_BUILD_APP path." >&2
  exit 1
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$CACHE"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>ru</string>
  <key>CFBundleDisplayName</key><string>Layout Switcher</string>
  <key>CFBundleExecutable</key><string>LayoutSwitcher</string>
  <key>CFBundleIdentifier</key><string>com.doublden.layout-switcher</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Layout Switcher</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>12</string>
  <key>LayoutSwitcherBuildChannel</key><string>$CHANNEL</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>© 2027 doublden</string>
</dict></plist>
PLIST
EXTRA_FLAGS=(-D LAYOUT_SWITCHER_STANDARD)
if [ "${LAYOUT_SWITCHER_QA:-0}" = 1 ]; then EXTRA_FLAGS=(-D LAYOUT_SWITCHER_QA); fi
xcrun swiftc -swift-version 5 -O -module-cache-path "$CACHE" "${EXTRA_FLAGS[@]}" \
  -target "$(uname -m)-apple-macosx26.0" Sources/*.swift -o "$APP/Contents/MacOS/LayoutSwitcher"
# Bundle the locally generated language model, its license/attribution, and original UI sounds.
if [ -d Resources ]; then cp -R Resources/. "$APP/Contents/Resources/"; fi
cp LICENSE "$APP/Contents/Resources/LICENSE"
# Explicit local-only bundle; never ship these files in a normal release.
if [ -n "${LAYOUT_SWITCHER_LOCAL_SOUNDS_DIR:-}" ]; then
  mkdir -p "$APP/Contents/Resources/LocalSounds"
  for cue in local-spring local-lamp local-room local-press; do
    test -f "$LAYOUT_SWITCHER_LOCAL_SOUNDS_DIR/$cue.wav"
    cp "$LAYOUT_SWITCHER_LOCAL_SOUNDS_DIR/$cue.wav" "$APP/Contents/Resources/LocalSounds/$cue.wav"
  done
fi
plutil -lint "$APP/Contents/Info.plist"
codesign --force --sign - --identifier com.doublden.layout-switcher "$APP"
codesign --verify --strict --verbose=2 "$APP"
echo "Built: $APP"
