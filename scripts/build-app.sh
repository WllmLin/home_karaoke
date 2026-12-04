#!/bin/bash
# Build HomeKaraoke.app from the Swift Package (no Xcode project needed).
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP="HomeKaraoke.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/HomeKaraoke "$APP/Contents/MacOS/HomeKaraoke"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key>
	<string>HomeKaraoke</string>
	<key>CFBundleDisplayName</key>
	<string>HomeKaraoke</string>
	<key>CFBundleIdentifier</key>
	<string>local.homekaraoke</string>
	<key>CFBundleExecutable</key>
	<string>HomeKaraoke</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>14.0</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSMicrophoneUsageDescription</key>
	<string>HomeKaraoke uses your microphone so you can sing over the backing track with live echo and reverb.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP — run: open $APP"
