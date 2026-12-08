# Family Dashboard — DAKboard Replacement

## Project Overview
A self-hosted family dashboard replacing DAKboard. Displays time, date, Google Calendar events, accurate local weather, and a shared family to-do list. The backend runs in a Proxmox LXC; a Raspberry Pi 3B only displays the page in Chromium kiosk mode.

Family members keep adding events to the shared Google Calendar from their phones as they do today. The dashboard is **read-only** for calendars and needs no Google OAuth. **Optional (user-approved):** per-event Google colors via a read-only Google *service account* (`server/google-colors.js`, setup in `deploy/GOOGLE-COLORS.md`); events still come from iCal, only colors come from the Calendar API.

## Hardware & Display Constraints
- **Display device:** Raspberry Pi 3B (1 GB RAM, weak GPU), Chromium full-screen kiosk
- **Monitor:** 27", **PORTRAIT orientation, 1080×1920**. Rotation is already configured on the Pi; do not change it.
- **Viewing distance:** across a room. Text must be large, high-contrast, and readable from 10+ feet.
- The Pi needs no changes except pointing the kiosk URL at this app.

## Tech Stack (decided — do not substitute without asking)
- **Backend:** Node.js (LTS) + Express
- **iCal parsing:** `node-ical` (must correctly expand recurring events, handle EXDATE, all-day, multi-day, and timezones)
- **Storage:** SQLite via `better-sqlite3` (to-do list only)
- **Front end:** vanilla HTML/CSS/JS. **No frameworks, no build step, no bundler.**
- **Process management:** systemd service on the LXC
- **Timezone:** America/New_York
- **Units:** °F, mph, 12-hour clock

## Front-End Performance Rules (Pi 3B)
- No heavy animations, transitions, blur, shadows, or large background videos
- Minimal DOM updates: update only changed elements, never re-render the whole page every tick
- Clock updates once per second; data panels refresh on their own intervals
- No external CDNs or web fonts at runtime; serve everything locally (the display must work if the internet is down)
- Auto-reload the full page once daily at ~3:00 AM to clear Chromium memory growth
- Keep total JS small; no polyfills needed (modern Chromium)

## Architecture
```
Google Calendar (iCal secret URLs) ─┐
NWS api.weather.gov ────────────────┼──> LXC backend (Express)
Open-Meteo (fallback) ──────────────┘      ├─ caches calendar + weather in memory (+ disk snapshot)
                                           ├─ SQLite: to-dos
                                           ├─ GET /            → dashboard (portrait)
                                           ├─ GET /todo        → mobile to-do page
                                           ├─ GET /settings    → settings page
                                           └─ /api/*           → JSON
Pi 3B Chromium kiosk ──> http://<lxc-ip>:<port>/
Family phones ──> http://<lxc-ip>:<port>/todo  (LAN now, Tailscale later)
```

## Features

### 1. Time & Date
- Large clock (12-hour, no seconds or small seconds) and full date (e.g., "Saturday, November 14")
- Top of screen

### 2. Calendar
- Sources: multiple Google Calendar **secret iCal URLs** from `config.json`, each with a display name and color
- Fetch every **5 minutes** server-side; front end polls `/api/calendar`
- **4-week view** (default, `"4weeks"`): this week (Sun–Sat) plus the next three, always 4 rows regardless of month boundaries (the user didn't want a 5-row calendar month); today highlighted, past days dimmed, the 1st of a month labelled ("Dec 1"). The old calendar-month view was removed; a saved `"month"` is read as `"4weeks"`
- **3-week view** (`"3weeks"`): this week plus the next two, 3 rows with taller cells (same cell style)
- **Week view**: rolling 7 days (today + next 6) as 7 tall columns with larger text; today is always the first column
- Switch views via `display.calendarView` (`"4weeks"` | `"3weeks"` | `"week"`) in config, or the small **4 Weeks | 3 Weeks | Week** button at the bottom-right of the dashboard. The button saves the choice on the server (`POST /api/display`), so clicking it from any phone/computer on the LAN also switches the Pi within ~15 s
- Days whose events don't fit in a cell show "+N more"
- Correctly handle: recurring events, all-day events, multi-day events (show on each day spanned), cancelled instances, timezone conversion
- **Keyword color rules** (`config.colorRules`, `server/color-rules.js`, edited on the settings page): "title contains word → color", first match wins, whole words/any case/plurals; `weekends: false` (default) leaves Sat/Sun events alone. Starter rules: Appointments pink `#E91E63`, Food yellow `#F6BF26`. The family's names rule lives only in their LXC config (keep children's names out of the public repo)
- Each event: its own Google color if set (optional service account), else the first matching keyword rule, else its calendar's color. Timed events: time + title written in that color (DAKboard style). All-day events: solid bar in **one shared color** so they stand out (`display.allDayColor`, default Google "Tangerine" `#F4511E`, white text; `""` = calendar colors); an event's own Google color still wins
- **Resilience:** if a fetch fails, keep serving the last good data. Never show a blank calendar. Show a small, subtle "last updated" indicator if data is stale (>30 min).

### 3. Weather
- **Primary:** National Weather Service API (`api.weather.gov`) using exact lat/lon from config
  - Resolve `/points/{lat},{lon}` once, cache the gridpoint/forecast URLs
  - Current temperature: by default from NWS's **hourly forecast for the exact location** (`weather.currentSource: "forecast"`); optional `"station"` uses the nearest observation station. The user's nearest station (an airport ~8 mi away) read 7 °F colder than their own weather station on a morning when the exact-location forecast matched it
  - Hourly + 7-day forecast
  - **Active alerts** for the location (`/alerts/active?point=lat,lon`). Display prominently in a colored banner when present.
  - Must send a descriptive `User-Agent` header (from config)
- **Fallback:** Open-Meteo (no key) if NWS fails or times out
- Refresh every **15 minutes**; cache last good result (memory + `data/weather.json`). Alerts are checked every **5 minutes**
- Display: current temp, feels-like, conditions icon, today's high/low, precip chance, and a compact 5-day forecast
- Icons: local SVGs (no external icon CDN)
- **Optional dev tool:** a script that logs NWS vs Open-Meteo current temps hourly to a CSV for comparison

### 4. Shared To-Do List
- Stored in SQLite: `id, text, done, created_at, done_at, added_by (optional), due_date (optional "YYYY-MM-DD")`; older databases get the column automatically
- **Due dates:** picked with the phone's native date picker (`<input type="date">`, no custom calendar); open items sort overdue/earliest first, then undated (newest first)
- **Dashboard:** shows open items with a due label (Today in amber, overdue in red, Tomorrow / weekday / "Dec 3"); checked items show struck-through, then disappear after 24 h
- **`/todo` page:** mobile-first, large tap targets. Add item, check/uncheck, delete. Works as an "Add to Home Screen" web app (include a `manifest.json` and icon).
- No authentication (access is controlled at the network layer: LAN now, Tailscale later)
- Dashboard picks up changes within ~30 seconds

### 5. Settings Page (`/settings`)
- Simple form, phone/desktop friendly
- Edit: calendar names/colors/enabled, keyword color rules, all-day color, calendar view (4 weeks/3 weeks/week), weather location, theme (dark/light), font scale
- Saves to `config.json` (secret iCal URLs can be added but are masked when displayed)
- Dashboard applies changes on next poll without a manual reload (`/api/config` carries a `revision` hash; when it changes the dashboard re-fetches calendar + weather)
- Weather location accepts coordinates pasted from Google Maps; the page shows live weather to confirm the location

## Portrait Layout (1080×1920)
Top to bottom:
1. **Header:** compact clock (~120px) + date (left), current weather (right)
2. **Weather alert banner** (only when an alert is active)
3. **Calendar:** 4-week grid (Sun–Sat rows), 3-week grid, or rolling 7-day week view. **Gets priority for space** (fills everything not used by the other sections)
4. **Bottom row (~250px), side by side:** 5-day forecast (left, ~55%) | To-Do list (right, ~45%, sized for 2–4 items)
- Small **4 Weeks | 3 Weeks | Week** toggle button in the bottom-right corner (inside the page margin)

- Default **dark theme** (better on a 24/7 display); optional light theme
- **Sky scene** (`display.background: "sky"` default, or `"plain"`; dark theme only): body gradient by time of day + weather, plus an SVG scene (`public/scene.js`, data from `/api/scene` via `server/sky.js`): sun and moon at their real positions (moon with real phase) drawn **behind the calendar** (horizon = hills at the bottom; never behind header text), stars at night, muted clouds/rain/snow in the header band, layered hills with pines behind the bottom row (white when snowing). Calendar cells 70% opaque, bottom panels 50% (72% when snowy). Static between updates; no animation/blur (Pi 3B)
- Base font size large (e.g., clock ~120px; month-cell events ~18px with titles wrapping to 2 lines, week-column titles ~21px, at the user's request to match DAKboard); scale via config
- The calendar panel uses the full screen width, edge to edge (pulled out over the page margins; no side borders)
- Night dimming on a schedule (`display.dimEnabled`, `dimStart`, `dimEnd`, `dimLevel`; off by default; may cross midnight): a single black overlay, set on the settings page
- If the server can't be reached for 5+ minutes, a small amber note in the bottom-left margin says since when

## Pi kiosk robustness (`deploy/pi-kiosk.sh`)
- Waits for the desktop (display, window manager, rotation) and for the server before starting Chromium
- Starts Chromium with `--password-store=basic`: after a power cut the locked desktop keyring left Chromium's network service crashing → white screen (seen Dec 7, 2026; DAKboard had the same symptom)
- Watchdog: opens `/?kiosk=1`; that page POSTs `/api/kiosk/heartbeat` every minute. If Chromium has run 3+ min, the server is up, and the page hasn't checked in for 3+ min, the script kills Chromium and exits so the systemd user service restarts it. Never restarts while the server is down. Thresholds: `KIOSK_GRACE`, `KIOSK_STALE`, `KIOSK_CHECK`
- After changing the script, the user must re-paste it on the Pi (it is not deployed by `git pull` on the LXC)

## Configuration (`config.json`, never committed)
```json
{
  "port": 8080,
  "timezone": "America/New_York",
  "calendars": [
    { "name": "Family", "url": "https://calendar.google.com/calendar/ical/.../basic.ics", "color": "#4FC3F7", "enabled": true }
  ],
  "weather": {
    "lat": 0.0,
    "lon": 0.0,
    "userAgent": "family-dashboard (contact@example.com)",
    "units": "imperial"
  },
  "display": {
    "theme": "dark",
    "fontScale": 1.0,
    "calendarView": "4weeks",
    "dimStart": "23:00",
    "dimEnd": "06:00"
  }
}
```
- Provide `config.example.json` (committed) with placeholders, and `config.demo.json` (committed) that reads the test fixtures
- `config.json` and `*.db` go in `.gitignore`

## Security
- Secret iCal URLs grant read access to calendars: **never commit, never log, never send to the front end**
- The Google service account key file (`google-service-account.json`, git-ignored, chmod 600) is a secret too: never commit, log, or send it; only the robot's email is shown on the settings page
- App is **LAN-only**. Never suggest port forwarding.
- Remote access (Phase 6, postponed) is via **Tailscale** only, never `tailscale funnel`
- Sanitize to-do input (escape HTML on render)

## Project Structure
```
family-dashboard/
├── CLAUDE.md
├── README.md
├── package.json
├── config.example.json
├── .gitignore
├── server/
│   ├── index.js          # Express app, routes
│   ├── calendar.js       # iCal fetch, parse, expand, cache
│   ├── weather.js        # NWS primary, Open-Meteo fallback, cache
│   ├── todos.js          # SQLite CRUD
│   └── config.js         # load/save/validate config
├── public/
│   ├── index.html        # dashboard
│   ├── dashboard.css
│   ├── dashboard.js
│   ├── todo.html         # mobile to-do page
│   ├── todo.js
│   ├── settings.html
│   ├── settings.js
│   ├── manifest.json
│   └── icons/            # local weather + app icons (SVG)
├── scripts/
│   └── compare-weather.js
└── deploy/
    └── family-dashboard.service   # systemd unit
```

## Build Phases (do one at a time; confirm each works before moving on)
1. **Core:** Express server, config loading, clock/date, calendar from iCal with correct recurring-event handling, month/week calendar views, portrait layout. Viewable in a desktop browser at 1080×1920.
2. **Weather:** NWS + alerts + Open-Meteo fallback, caching, forecast strip
3. **To-Do:** SQLite, `/todo` mobile page, dashboard section, PWA manifest
4. **Settings page** + live config reload
5. **Deploy:** systemd unit, install instructions for the LXC, Pi kiosk URL change, daily reload
6. **Remote access:** Tailscale instructions for LXC and family phones. **Postponed by the user**; the process is written up in `deploy/REMOTE-ACCESS.md` (untested notes). Don't start it unless asked.
7. **Polish:** dim schedule, stale-data indicators, compare-weather script (`scripts/compare-weather.js`). **Done.**

## Go-Live Checklist (remind the user before finishing all phases)
Open items the user has asked to be reminded about. Raise any unchecked items at the end of each phase, and do not call the project finished until they are done.
- [x] **Weather location:** set by the user on the LXC via the settings page (Nov 18 2026); the dashboard shows their weather and calendars.
- [x] **Open-Meteo fallback:** verified live (real API response parsed correctly via `scripts/compare-weather.js`, Nov 14 2026). Nothing left to do.

## Testing & Verification
- After each phase, give the exact command to run locally and the URL to open
- Test the layout in a desktop browser with the viewport set to **1080×1920**
- Include a small set of test `.ics` fixtures covering recurring, all-day, multi-day, and cancelled events; verify parsing against them
- Simulate network failure (bad URL) to confirm last-good-data behavior
- Keep the code readable and commented; I will maintain this myself

## Working Style
- Explain briefly what you're about to change before large edits
- Prefer small, reviewable commits with clear messages
- Ask before adding any new dependency beyond those listed above
- Don't change the tech stack or layout direction without asking
