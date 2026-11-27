#!/bin/sh
# Builds build/Demorec.app (release, with icon and the demorec CLI inside) and a zip for
# GitHub Releases in dist/. Version comes from VERSION.
set -e
cd "$(dirname "$0")/.."

version=$(cat VERSION)
short=${version%%-*}   # Info.plist versions must be numeric: 0.0.1-alpha -> 0.0.1
arch=$(uname -m)

swift build -c release
APP=build/Demorec.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/DemorecApp "$APP/Contents/MacOS/Demorec"
cp .build/release/demorec "$APP/Contents/MacOS/demorec-cli"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"   # redraw with: swift scripts/make-icon.swift
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.demorec.app</string>
  <key>CFBundleName</key><string>Demorec</string>
  <key>CFBundleDisplayName</key><string>Demorec</string>
  <key>CFBundleExecutable</key><string>Demorec</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$short</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>15.2</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSScreenCaptureUsageDescription</key><string>Demorec records the app window you pick.</string>
</dict>
</plist>
PLIST
# A real identity keeps the Screen Recording permission across rebuilds (ad-hoc signing resets it every build).
ID=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID|Local Signing/ {print $2; exit}')
codesign --force --deep -s "${ID:--}" "$APP"

mkdir -p dist
zip="dist/Demorec-$version-macos-$arch.zip"
rm -f "$zip"
ditto -c -k --keepParent "$APP" "$zip"
echo "$APP"
echo "$zip  SHA-256: $(shasum -a 256 "$zip" | cut -d' ' -f1)"
