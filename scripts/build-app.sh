#!/bin/sh
# Wraps the SwiftPM executable in a real .app bundle. A bare `swift run`
# binary never becomes the frontmost app, so it gets no menu bar and the
# Settings window (Cmd+,) is unreachable.
set -eu
cd "$(dirname "$0")/.."

swift build -c release --build-system native
BIN="$(swift build -c release --build-system native --show-bin-path)/Soundcheck"
APP="build/Soundcheck.app"

rm -rf "$APP"
SPARKLE=".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
ditto "$SPARKLE" "$APP/Contents/Frameworks/Sparkle.framework"
cp "$BIN" "$APP/Contents/MacOS/Soundcheck"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/Soundcheck"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Resources/VERSION is the single source of truth for the app's version —
# stamped into the bundle every build instead of leaving it hardcoded here,
# where it silently drifted from reality (was stuck at "1.0" no matter how
# many times this script ran).
VERSION=$(cat Resources/VERSION)

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Soundcheck</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>local.soundcheck.Soundcheck</string>
    <key>CFBundleName</key><string>Soundcheck</string>
    <key>CFBundleDisplayName</key><string>Soundcheck</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>SUFeedURL</key><string>https://raw.githubusercontent.com/reelgroove-labs/soundcheck/main/appcast.xml</string>
    <key>SUPublicEDKey</key><string>a9o/EzKc2AY/F9Bv8uwspE9sH1XWAQ4NaYNZNO5vlBk=</string>
    <key>SUEnableAutomaticChecks</key><true/>
    <key>SUScheduledCheckInterval</key><integer>86400</integer>
    <key>SUAllowsAutomaticUpdates</key><false/>
    <key>SUVerifyUpdateBeforeExtraction</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>© 2026. No warranty.</string>
    <key>CFBundleGetInfoString</key><string>Soundcheck — Lossless Audio Toolkit</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"
echo "$PWD/$APP"
