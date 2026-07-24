#!/bin/bash
set -e

# Default settings
CONFIG="release"
INSTALL=false
UNINSTALL=false

# Simple argument parser
while [[ $# -gt 0 ]]; do
    case "$1" in
        --debug|-d)
            CONFIG="debug"
            shift
            ;;
        --install)
            INSTALL=true
            shift
            ;;
        --uninstall)
            UNINSTALL=true
            shift
            ;;
        *)
            echo "Unknown argument: $1"
            echo "Usage: $0 [--debug|-d] [--install] [--uninstall]"
            exit 1
            ;;
    esac
done

if [ "$UNINSTALL" = "true" ]; then
    echo "Uninstalling CalendarSync..."

    PLIST="$HOME/Library/LaunchAgents/com.calendarsync.app.plist"
    if [ -f "$PLIST" ]; then
        launchctl unload "$PLIST" 2>/dev/null || true
        rm "$PLIST"
        echo "- Removed launch agent"
    fi

    pkill -f "CalendarSync" 2>/dev/null && echo "- Stopped running app" || true
    rm -rf /Applications/CalendarSync.app 2>/dev/null && echo "- Removed from /Applications" || true

    echo ""
    echo "CalendarSync uninstalled."
    echo "Data preserved in: ~/Library/Application Support/CalendarSync/"
    echo "To remove all data: rm -rf ~/Library/Application\\ Support/CalendarSync"
    exit 0
fi

echo "Building CalendarSync ($CONFIG)..."
swift build -c "$CONFIG"

echo "Creating app bundle ($CONFIG)..."
rm -rf dist
mkdir -p dist/CalendarSync.app/Contents/MacOS
APP_DIR="dist/CalendarSync.app/Contents"

# Copy executable from the correct build configuration folder
cp ".build/$CONFIG/CalendarSync" "$APP_DIR/MacOS/"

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

echo "Ad hoc signing app bundle..."
codesign --force --deep --sign - dist/CalendarSync.app

if [ "$INSTALL" = "true" ]; then
    echo "Installing to /Applications..."

    # Stop any running copy so we can safely replace the bundle
    if pkill -f "/Applications/CalendarSync.app/Contents/MacOS/CalendarSync" 2>/dev/null; then
        echo "- Stopped running app"
        # Give launchd a moment to release the binary
        sleep 1
    fi

    # Remove legacy LaunchAgent (the app now uses SMAppService for launch-at-login)
    LEGACY_PLIST="$HOME/Library/LaunchAgents/com.calendarsync.app.plist"
    if [ -f "$LEGACY_PLIST" ]; then
        launchctl unload "$LEGACY_PLIST" 2>/dev/null || true
        rm "$LEGACY_PLIST"
        echo "- Removed legacy LaunchAgent (superseded by SMAppService)"
    fi

    rm -rf /Applications/CalendarSync.app
    cp -R dist/CalendarSync.app /Applications/
    echo "Ad hoc signing installed app bundle..."
    codesign --force --deep --sign - /Applications/CalendarSync.app

    # Copy credentials if present
    if [ -f "credentials/google_credentials.json" ]; then
        mkdir -p ~/Library/Application\ Support/CalendarSync
        cp credentials/google_credentials.json ~/Library/Application\ Support/CalendarSync/
        echo "Installed credentials"
    else
        echo "Warning: credentials/google_credentials.json not found"
    fi

    echo "Installed to /Applications/CalendarSync.app"

    # Relaunch
    open /Applications/CalendarSync.app
    echo "Launched CalendarSync"
else
    echo "Run with --install to copy to /Applications"
    echo "Run with --uninstall to remove"
    echo "Run with --debug or -d for a debug build with extra logging"
fi
