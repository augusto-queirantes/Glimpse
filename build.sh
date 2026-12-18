#!/bin/bash
# Builds build/Glimpse.app from the Swift package and signs it ad hoc.
# `./build.sh install` also copies it to /Applications (Launchpad, Spotlight).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP=build/Glimpse.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp .build/release/Glimpse "$APP/Contents/MacOS/Glimpse"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Glimpse</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>local.glimpse</string>
    <key>CFBundleName</key><string>Glimpse</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# A stable identity keeps the Screen Recording permission across rebuilds (tools/make-signing-cert.sh).
IDENTITY="Glimpse Local Signing"
if security find-identity -p codesigning | grep -q "$IDENTITY"; then
    codesign --force --sign "$IDENTITY" "$APP"
else
    echo "warning: no \"$IDENTITY\" certificate; signing ad hoc, so macOS will ask for permission again after each build" >&2
    codesign --force --sign - "$APP"
fi
echo "Built $(pwd)/$APP"

if [[ "${1:-}" == "install" ]]; then
    rm -rf /Applications/Glimpse.app
    ditto "$APP" /Applications/Glimpse.app
    echo "Installed /Applications/Glimpse.app"
fi
