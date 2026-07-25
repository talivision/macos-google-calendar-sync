# CalendarSync

A macOS menu bar app that syncs iCloud Calendar with Google Calendar, without adding Google to your system accounts.

iCloud events sync to an "iCloud Sync" calendar in Google, and Google events sync to a "Google Sync" calendar in iCloud. Your existing calendars are never modified.

## Setup

### 1. Google Calendar API Credentials

This app connects directly to Google's API, so you need your own OAuth credentials:

1. [Create a Google Cloud project](https://developers.google.com/workspace/guides/create-project)
2. [Enable the Google Calendar API](https://console.cloud.google.com/apis/library/calendar-json.googleapis.com)
3. [Configure the OAuth consent screen](https://developers.google.com/workspace/guides/configure-oauth-consent) — add yourself as a test user
4. [Create OAuth client ID credentials](https://developers.google.com/workspace/guides/create-credentials#oauth-client-id) — choose "Desktop app" and download the JSON

Move the downloaded credentials to the project:

```bash
mkdir -p credentials
mv ~/Downloads/client_secret_*.json credentials/google_credentials.json
```

### 2. Build and Run

```bash
./build.sh --install
open ~/Applications/CalendarSync.app
```

A calendar icon will appear in your menu bar.

### 3. Configure Calendars

1. Click the menu bar icon
2. Click **Connect Google Calendar...**
   - Your browser will open for Google authentication
   - Sign in and grant calendar access
   - The browser will show "Authentication successful!"
3. Click **Select Google Calendars...**
   - Check **All Google Calendars** to sync everything, or
   - Uncheck calendars you don't want (e.g., Holidays)
4. Click **Select iCloud Calendars...**
   - Check **All iCloud Calendars** to sync everything, or
   - Select specific calendars you want to sync
5. Click **Sync Now** or enable **Auto-Sync**

## Uninstall

```bash
./build.sh --uninstall
```

## License

CalendarSync is released under the [GNU General Public License v3.0](LICENSE).
