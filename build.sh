#!/bin/bash
# Builds MacCleaner.app next to this script. Needs: xcode-select --install
set -e
cd "$(dirname "$0")"
APP=MacCleaner.app
mkdir -p "$APP/Contents/MacOS"
swiftc -O -parse-as-library -target "$(uname -m)-apple-macos26.0" MacCleaner.swift -o "$APP/Contents/MacOS/MacCleaner"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>MacCleaner</string>
<key>CFBundleIdentifier</key><string>local.maccleaner</string>
<key>CFBundleExecutable</key><string>MacCleaner</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>3.0</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Built $PWD/$APP"
