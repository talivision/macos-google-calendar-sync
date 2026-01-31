#!/bin/bash
set -e

if [[ "$1" == "--uninstall" ]]; then
    echo "Uninstalling CalendarSync..."

    PLIST="$HOME/Library/LaunchAgents/com.calendarsync.app.plist"
    if [ -f "$PLIST" ]; then
        launchctl unload "$PLIST" 2>/dev/null || true
        rm "$PLIST"
        echo "- Removed launch agent"
    fi

    pkill -f "CalendarSync" 2>/dev/null && echo "- Stopped running app" || true
    rm -rf ~/Applications/CalendarSync.app 2>/dev/null && echo "- Removed from ~/Applications" || true

    echo ""
    echo "CalendarSync uninstalled."
    echo "Data preserved in: ~/Library/Application Support/CalendarSync/"
    echo "To remove all data: rm -rf ~/Library/Application\\ Support/CalendarSync"
    exit 0
fi

echo "Building CalendarSync..."
swift build -c release

echo "Creating app bundle..."
rm -rf dist
mkdir -p dist/CalendarSync.app/Contents/MacOS
APP_DIR="dist/CalendarSync.app/Contents"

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

echo "Built: dist/CalendarSync.app"

if [[ "$1" == "--install" ]]; then
    echo "Installing to ~/Applications..."
    mkdir -p ~/Applications
    rm -rf ~/Applications/CalendarSync.app
    cp -R dist/CalendarSync.app ~/Applications/

    # Copy credentials if present
    if [ -f "credentials/google_credentials.json" ]; then
        mkdir -p ~/Library/Application\ Support/CalendarSync
        cp credentials/google_credentials.json ~/Library/Application\ Support/CalendarSync/
        echo "Installed credentials"
    else
        echo "Warning: credentials/google_credentials.json not found"
    fi

    echo "Installed to ~/Applications/CalendarSync.app"
else
    echo "Run with --install to copy to ~/Applications"
    echo "Run with --uninstall to remove"
fi
