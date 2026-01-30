# CalendarSync

A native macOS menu bar app that syncs events between iCloud Calendar and Google Calendar without adding Google to your system accounts.

## Features

- Bidirectional sync between iCloud and Google Calendar
- Sync all iCloud/Google calendars or select specific ones
- Events from Google appear in a dedicated "Google" calendar in iCloud
- Deletion sync: events deleted from Google are removed from the "Google" calendar
- Configurable sync interval (30 seconds to 10 minutes)
- Direct Google Calendar API integration (no Google account in System Settings)
- Lightweight menu bar app (~5-15MB RAM)

## Safety

Your iCloud calendars (Work, Home, etc.) are **read-only** - the app never modifies or deletes events from them. Only the dedicated "Google" calendar (automatically created) can have events added or removed.

## Setup

### 1. Build and Install

```bash
./build.sh      # Build the app
./install.sh    # Install and start on login
```

The app will start immediately and launch automatically when you log in.

### 2. Set Up Google Calendar API Credentials

Since this app connects directly to Google's API (instead of using macOS Internet Accounts), you need to create your own Google Cloud credentials.

#### Create a Google Cloud Project

1. Go to [Google Cloud Console](https://console.cloud.google.com)
2. Click **Select a project** → **New Project**
3. Name it (e.g., "Calendar Sync") and click **Create**

#### Enable the Calendar API

1. Go to **APIs & Services → Library**
2. Search for "Google Calendar API"
3. Click on it and press **Enable**

#### Configure OAuth Consent Screen

Google's console UI varies. Use whichever path matches what you see:

**New UI (Google Auth platform):**
1. Go to hamburger menu (☰) → **Google Auth platform** → **Branding**
2. Fill in app name (`Calendar Sync`) and your email
3. Save, then go to **Audience** in the sidebar
4. Under **Test users**, click **Add users**
5. **Important:** Add your own email address (the one you'll use to sync)

**Old UI (APIs & Services):**
1. Go to **APIs & Services → OAuth consent screen**
2. Select **External** and click **Create**
3. Fill in the required fields:
   - App name: `Calendar Sync`
   - User support email: your email
   - Developer contact email: your email
4. Click **Save and Continue**
5. On the **Scopes** page, click **Add or Remove Scopes**
6. Find and select `https://www.googleapis.com/auth/calendar`
7. Click **Update** then **Save and Continue**
8. On the **Test users** page, click **+ Add Users**
9. **Important:** Add your own email address (the one you'll use to sync)
10. Click **Save and Continue**

#### Create OAuth Credentials

1. Go to **APIs & Services → Credentials**
2. Click **+ Create Credentials → OAuth client ID**
3. Application type: **Desktop app**
4. Name: `CalendarSync` (or anything you like)
5. Click **Create**
6. Click **Download JSON** on the popup

#### Install the Credentials

Move the downloaded JSON file to the app's config directory:

```bash
mkdir -p ~/Library/Application\ Support/CalendarSync
mv ~/Downloads/client_secret_*.json ~/Library/Application\ Support/CalendarSync/google_credentials.json
```

### 3. Run the App

```bash
.build/release/CalendarSync
```

A calendar icon will appear in your menu bar.

### 4. Configure Calendars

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

## Usage

| Menu Option | Description |
|-------------|-------------|
| Connect Google Calendar... | Authenticate with Google |
| Select Google Calendars... | Choose which Google calendars to sync (exclude Holidays, etc.) |
| Select iCloud Calendars... | Choose which iCloud calendars to sync |
| Sync Now | Perform a one-time sync |
| Auto-Sync | Enable continuous syncing |
| Sync Interval | Set how often auto-sync runs |
| Quit | Exit the app |

## How Sync Works

| Direction | Source | Destination |
|-----------|--------|-------------|
| iCloud → Google | Your selected iCloud calendars | Your primary Google Calendar |
| Google → iCloud | Your selected Google calendars | "Google" calendar (auto-created in iCloud) |

- Events created in iCloud sync to Google
- Events created in Google sync to the "Google" calendar in iCloud
- Events deleted from Google are automatically removed from the "Google" calendar
- Your original iCloud calendars are never modified or deleted from
- Duplicate detection prevents creating duplicate events
- Sync state is persisted between app launches

## Files

The app stores its data in `~/Library/Application Support/CalendarSync/`:

| File | Purpose |
|------|---------|
| `google_credentials.json` | Your Google OAuth client credentials |
| `google_tokens.json` | OAuth access/refresh tokens (auto-generated) |
| `settings.json` | Your calendar selections and preferences |
| `sync_state.json` | Tracks which events have been synced |

## Troubleshooting

### "Access blocked: Calendar Sync has not completed the Google verification process"

This means you haven't added yourself as a test user. Google requires this for apps in "testing" mode.

**New Google Cloud Console UI:**
1. Go to [Google Cloud Console](https://console.cloud.google.com)
2. Select your project
3. Click hamburger menu (☰) → **Google Auth platform** → **Audience**
4. Scroll to **Test users**
5. Click **Add users**, enter your email, and save

**Old Google Cloud Console UI:**
1. Go to [Google Cloud Console](https://console.cloud.google.com)
2. Select your project
3. Go to **APIs & Services** → **OAuth consent screen**
4. Click through the setup wizard until you reach the **Test users** step
5. Click **+ Add Users** and add your email

**Direct links:**
- New UI: https://console.cloud.google.com/auth/audience
- Old UI: https://console.cloud.google.com/apis/credentials/consent

Note: Test user authorization expires after 7 days while the app is in testing mode, so you may need to re-authenticate periodically.

### "No iCloud calendars found"

Make sure iCloud Calendar is enabled:

1. Open **System Settings → [Your Name] → iCloud**
2. Ensure **Calendars** is turned on

### Events not syncing

1. Check that both Google and iCloud calendars are configured (Status should show "Ready")
2. Try clicking **Sync Now** manually
3. Check the sync interval if using Auto-Sync

## Uninstall

```bash
./uninstall.sh    # Stop app and remove from login items

# Remove all data (optional)
rm -rf ~/Library/Application\ Support/CalendarSync
```

## License

MIT
