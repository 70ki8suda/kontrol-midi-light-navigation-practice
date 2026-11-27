#!/usr/bin/env bash
# Build "Kontrol Practice.app" (ad-hoc signed) into ./dist.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product KontrolPractice
BIN="$(swift build -c release --show-bin-path)/KontrolPractice"
APP="dist/Kontrol Practice.app"
VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/KontrolPractice/AppModel.swift)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/KontrolPractice"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Kontrol Practice</string>
  <key>CFBundleDisplayName</key><string>Kontrol Practice</string>
  <key>CFBundleIdentifier</key><string>io.github.kontrol-midi-light-navigation-practice</string>
  <key>CFBundleExecutable</key><string>KontrolPractice</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>MIDI File</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.midi-audio</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP" >/dev/null
echo "Built $APP"
