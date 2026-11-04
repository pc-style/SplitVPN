#!/bin/sh
# Builds SplitVPN.app and installs it to ~/Applications. No Xcode or developer account needed.
set -eu
cd "$(dirname "$0")"

swift build -c release
APP="$HOME/Applications/SplitVPN.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/JetBrainsMono-Regular.ttf Resources/JetBrainsMono-OFL.txt "$APP/Contents/Resources/"
cp -R Resources/helper "$APP/Contents/Resources/helper"
cp .build/release/SplitVPN "$APP/Contents/MacOS/SplitVPN"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>SplitVPN</string>
  <key>CFBundleIdentifier</key><string>dev.pcstyle.splitvpn</string>
  <key>CFBundleExecutable</key><string>SplitVPN</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict>
</plist>
EOF
codesign --force --sign - "$APP"
echo "Installed $APP"
