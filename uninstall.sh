#!/bin/bash

PLIST_DEST="$HOME/Library/LaunchAgents/com.calendarsync.app.plist"

echo "Uninstalling CalendarSync..."

# Unload launch agent
if [ -f "$PLIST_DEST" ]; then
    launchctl unload "$PLIST_DEST" 2>/dev/null || true
    rm "$PLIST_DEST"
    echo "- Removed launch agent"
fi

# Kill running instance
pkill -f "CalendarSync" 2>/dev/null && echo "- Stopped running app" || true

echo ""
echo "CalendarSync uninstalled."
echo ""
echo "Note: Your settings and Google credentials are preserved in:"
echo "  ~/Library/Application Support/CalendarSync/"
echo ""
echo "To remove all data: rm -rf ~/Library/Application\\ Support/CalendarSync"
