#!/usr/bin/env bash
# Family Dashboard kiosk launcher for the Raspberry Pi.
#
# Opens the dashboard full-screen in Chromium, but only once
#   - the desktop is ready (display up, window manager running, screen
#     rotation applied). Started too early at boot, Chromium shows a blank
#     white screen until it's restarted; and
#   - the dashboard server answers. After a power cut the Pi often boots
#     faster than the LXC; without this wait, Chromium shows an error page.
#
# Then it keeps watch: if Chromium closes or crashes, or the dashboard page
# stops checking in with the server while the server is up (a stuck/white
# screen, e.g. after Chromium's "network service crashed"), it restarts
# Chromium (the systemd service relaunches this script).
#
# Usage:   ~/pi-kiosk.sh http://192.168.1.50:8080/
# Run it from your desktop's autostart (see deploy/INSTALL.md, "Raspberry Pi").

set -u

URL="${1:?Usage: pi-kiosk.sh http://<lxc-ip>:8080/}"
BASE="${URL%/}"
HEALTH="$BASE/api/health"
HEARTBEAT="$BASE/api/kiosk/heartbeat"
PAGE="$BASE/?kiosk=1"   # the page checks in with the server while it's working

# Watchdog timing (seconds). Override with environment variables if needed.
GRACE="${KIOSK_GRACE:-180}"   # time Chromium gets to load the page
STALE="${KIOSK_STALE:-180}"   # page silent this long (server up) = stuck
CHECK="${KIOSK_CHECK:-30}"    # how often to look

# 1) Wait for the desktop. Checks once a second, gives up waiting after 2 minutes
#    (then starts anyway, so a missing tool can never keep the screen empty).
export DISPLAY="${DISPLAY:-:0}"
last_size=""
stable=0
for _ in $(seq 1 120); do
  # Display up?
  if xset q >/dev/null 2>&1; then
    # Window manager running? (skip this check if xprop isn't installed)
    if ! command -v xprop >/dev/null || xprop -root _NET_SUPPORTING_WM_CHECK 2>/dev/null | grep -q "window id"; then
      # Screen size unchanged for 5 seconds in a row = rotation is done.
      size="$(xrandr --current 2>/dev/null | grep -oE 'current [0-9]+ x [0-9]+')"
      if [ -n "$size" ] && [ "$size" = "$last_size" ]; then
        stable=$((stable + 1))
      else
        stable=0
      fi
      last_size="$size"
      [ "$stable" -ge 5 ] && break
    fi
  fi
  echo "Waiting for the desktop to be ready ..."
  sleep 1
done
echo "Desktop ready (${last_size:-size unknown})"

# 2) Wait for the server (checks every 5 s, forever; usually only a few seconds).
until curl -fs -o /dev/null --max-time 3 "$HEALTH"; do
  echo "Waiting for the dashboard at $HEALTH ..."
  sleep 5
done

# 3) Don't show "Chromium didn't shut down correctly" after a power cut.
PREFS="$HOME/.config/chromium/Default/Preferences"
if [ -f "$PREFS" ]; then
  sed -i 's/"exited_cleanly":false/"exited_cleanly":true/; s/"exit_type":"[A-Za-z]*"/"exit_type":"Normal"/' "$PREFS"
fi

# 4) Chromium is "chromium-browser" on older Raspberry Pi OS, "chromium" on newer.
BROWSER="$(command -v chromium-browser || command -v chromium)"
if [ -z "$BROWSER" ]; then
  echo "Chromium not found. Install it with: sudo apt install chromium-browser" >&2
  exit 1
fi

"$BROWSER" \
  --kiosk \
  --noerrdialogs \
  --disable-infobars \
  --disable-session-crashed-bubble \
  --disable-features=Translate \
  --overscroll-history-navigation=0 \
  --check-for-update-interval=31536000 \
  --no-first-run \
  --password-store=basic \
  "$PAGE" &
STARTED=$(date +%s)

# 5) Stay running for as long as the browser is open, and keep watch.
#    Chromium moves itself into a separate process right after starting, so the
#    launcher above exits almost immediately. If this script exited too, the
#    systemd service would think Chromium had closed and relaunch it every few
#    seconds (the page would keep reloading). Instead, watch the real browser
#    process; when it's gone (crash, or closed), exit so the service restarts it.
#    --password-store=basic keeps Chromium away from the desktop keyring, which
#    after a power cut can leave Chromium's network service crashing (white screen).
sleep 20
while pgrep -f "chromium.*--kiosk" >/dev/null; do
  sleep "$CHECK"
  # Give the page time to load before judging it.
  [ $(( $(date +%s) - STARTED )) -lt "$GRACE" ] && continue
  # Only judge the page while the server is up (if the LXC is down, keep showing
  # the last data; the page itself says it can't reach the server).
  curl -fs -o /dev/null --max-time 3 "$HEALTH" || continue
  # Older servers without the heartbeat endpoint: skip the check.
  beat="$(curl -fs --max-time 3 "$HEARTBEAT")" || continue
  age="$(printf '%s' "$beat" | sed -n 's/.*"ageSeconds":\([0-9][0-9]*\).*/\1/p')"
  if [ -z "$age" ] || [ "$age" -gt "$STALE" ]; then
    echo "Dashboard page hasn't checked in for ${age:-ever} s (stuck/white screen?); restarting Chromium"
    pkill -f "chromium.*--kiosk"
    sleep 3
    exit 1
  fi
done
echo "Chromium is no longer running"
exit 1
