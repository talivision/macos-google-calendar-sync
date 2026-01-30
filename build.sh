#!/bin/bash
set -e

echo "Building CalendarSync (debug + release)..."
swift build
swift build -c release

echo "Creating app bundle..."
APP_DIR="CalendarSync.app/Contents"
mkdir -p "$APP_DIR/MacOS"

# Copy executable
cp .build/release/CalendarSync "$APP_DIR/MacOS/"

# Create Info.plist
cat > "$APP_DIR/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>CalendarSync</string>
    <key>CFBundleIdentifier</key>
    <string>com.tali.CalendarSync</string>
    <key>CFBundleName</key>
    <string>CalendarSync</string>
    <key>CFBundleDisplayName</key>
    <string>CalendarSync</string>
    <key>CFBundleVersion</key>
    <string>1.0</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSCalendarsUsageDescription</key>
    <string>CalendarSync needs access to your calendars to sync between iCloud and Google Calendar.</string>
</dict>
</plist>
EOF

echo "Installing to ~/Applications..."
mkdir -p ~/Applications
rm -rf ~/Applications/CalendarSync.app
cp -R CalendarSync.app ~/Applications/

echo "Done! You can now open CalendarSync from Spotlight or ~/Applications"
