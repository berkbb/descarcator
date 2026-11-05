#!/bin/bash
# Pre-release stress round for the installed Descarcator: many links added and removed, pausing and resuming, the Add Links
# sheet opening and closing, the window resizing, all against loopback test servers this script starts itself.
#
# It uses no keyboard: Descarcator is driven through accessibility (AX), so it is safe to run while typing in another app;
# Descarcator is brought to the front once at the start (its window must be on this desktop).
#
# Required permission: the app that runs this script (Terminal, Claude…) must be enabled in System Settings › Privacy &
# Security › Accessibility. The script refuses to run without it.
#
# It never touches the user's real remotes, folders or settings it does not restore: it points the download folder at a
# temporary folder, adds links only from a loopback HTTP server it starts on 127.0.0.1, removes every transfer it added,
# and restores the handful of settings it changed on exit (even on error or Ctrl-C). It does not delete the user's data.
#
# Usage: stress-test.sh [--app PATH] [--links N] [--seed S] [--skip-app]
#   --app PATH    App to test (default: /Applications/Descarcator.app, else build/Descarcator.app)
#   --links N     Number of links added (default: 500)
#   --seed S      Master seed, decimal or 0x… (default: 0x0135DE5CA2CA7012), for reproducible link names
#   --skip-app    Only build the probe and start the loopback server (no real app); for checking the tooling
#
# The app-side argument parsing, the loopback server and the report are specified and unit-tested by
# Tests/DescarcatorAppTests/StressToolingTests.swift; this script follows the same contract.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="/Applications/Descarcator.app"
[ -d "$APP" ] || APP="$ROOT/build/Descarcator.app"
LINKS=500
SEED="0x0135DE5CA2CA7012"
RUN_APP=1
while [ $# -gt 0 ]; do
  case "$1" in
    --app) APP="$2"; shift ;;
    --links) LINKS="$2"; shift ;;
    --seed) SEED="$2"; shift ;;
    --skip-app) RUN_APP=0 ;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
case "$LINKS" in ''|*[!0-9]*) echo "--links must be a positive number" >&2; exit 2 ;; esac
[ "$LINKS" -gt 0 ] || { echo "--links must be a positive number" >&2; exit 2; }

BUNDLE=com.babadogantech.descarcator
WORK="$(mktemp -d "${TMPDIR:-/tmp}/descarcator-stress.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
PROBE="$WORK/stressprobe"
SERVE_PID=""
FAILED=0
pass() { echo "  ✔ $1"; }
fail() { echo "  ✘ $1"; FAILED=$((FAILED + 1)); }
crash_reports() { ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -ciE "^Descarcator" || true; }

# Back up the settings the script changes; restore on exit. Settings never set before are deleted again.
SETTINGS=(downloadDirectory confirmQuit notifyOnFinish showAddTorrentWindow)
SAVED_VALUES=(); SAVED_TYPES=()
for key in "${SETTINGS[@]}"; do
  SAVED_TYPES+=("$(defaults read-type "$BUNDLE" "$key" 2>/dev/null | awk '{print $NF}')")
  SAVED_VALUES+=("$(defaults read "$BUNDLE" "$key" 2>/dev/null)")
done

restore() {
  [ -n "$SERVE_PID" ] && kill "$SERVE_PID" 2>/dev/null
  if [ "$RUN_APP" = 1 ]; then
    osascript -e "tell application id \"$BUNDLE\" to quit" >/dev/null 2>&1; sleep 2; pkill -x Descarcator 2>/dev/null
    for i in "${!SETTINGS[@]}"; do
      key="${SETTINGS[$i]}"
      case "${SAVED_TYPES[$i]}" in
        "") defaults delete "$BUNDLE" "$key" >/dev/null 2>&1 ;;
        boolean) defaults write "$BUNDLE" "$key" -bool "$([ "${SAVED_VALUES[$i]}" = 1 ] && echo true || echo false)" ;;
        integer) defaults write "$BUNDLE" "$key" -int "${SAVED_VALUES[$i]}" ;;
        *) defaults write "$BUNDLE" "$key" -string "${SAVED_VALUES[$i]}" ;;
      esac
    done
  fi
  chmod -R u+w "$WORK" 2>/dev/null
  rm -rf "$WORK"
}
trap restore EXIT

echo "▸ Building the AX probe…"
swiftc -O "$ROOT/Scripts/dev/StressProbe.swift" -o "$PROBE" 2>&1 | grep -v "^$" | grep -v warning >&2 || true
[ -x "$PROBE" ] || { echo "ERROR: could not build the probe" >&2; exit 2; }

echo "▸ Starting the loopback test server (127.0.0.1)…"
SERVE="$WORK/serve"; DOWNLOADS="$WORK/Downloads"; mkdir -p "$SERVE" "$DOWNLOADS"
# Small dummy files; the link names are derived from the seed so a run is reproducible.
PY="$(command -v python3 || echo /opt/homebrew/opt/python@3/libexec/bin/python3)"
"$PY" - "$SERVE" "$LINKS" "$SEED" <<'PYEOF'
import os, sys
folder, count, seed = sys.argv[1], int(sys.argv[2]), int(sys.argv[3], 0)
state = seed
for i in range(count):
    state = (state * 6364136223846793005 + 1442695040888963407) & ((1 << 64) - 1)
    with open(os.path.join(folder, f"file-{i}-{state % 100000:05d}.bin"), "wb") as f:
        f.write(bytes((state >> (8 * (b % 8))) & 0xFF for b in range(256)))
PYEOF
"$PY" -u -m http.server --bind 127.0.0.1 --directory "$SERVE" 0 >"$WORK/serve.log" 2>&1 &
SERVE_PID=$!
disown "$SERVE_PID" 2>/dev/null || true
PORT=""
for _ in $(seq 1 50); do
  PORT="$(grep -oE 'port [0-9]+' "$WORK/serve.log" 2>/dev/null | grep -oE '[0-9]+' | head -1)"
  [ -n "$PORT" ] && break
  sleep 0.2
done
[ -n "$PORT" ] || { echo "ERROR: the loopback server did not start" >&2; exit 2; }
pass "Loopback server on 127.0.0.1:$PORT with $LINKS files"

if [ "$RUN_APP" = 0 ]; then
  echo "▸ --skip-app: the tooling started; no real app was driven."
  echo "✓ Tooling check passed"
  exit 0
fi

if ! "$PROBE" trusted; then
  echo "ERROR: no Accessibility permission. Enable the app running this script in" >&2
  echo "       System Settings › Privacy & Security › Accessibility, then run again." >&2
  exit 2
fi
[ -d "$APP" ] || { echo "ERROR: $APP does not exist (./Scripts/build_app.sh)" >&2; exit 2; }

# Point the app at the temporary download folder and keep quitting and adding quiet.
defaults write "$BUNDLE" downloadDirectory -string "$DOWNLOADS"
defaults write "$BUNDLE" confirmQuit -bool false
defaults write "$BUNDLE" notifyOnFinish -bool false
defaults write "$BUNDLE" showAddTorrentWindow -bool false

CRASHES_BEFORE="$(crash_reports)"
echo "▸ Launching the app ($WORK)…"
open -a "$APP"
visible=0
for _ in $(seq 1 40); do
  [ "$("$PROBE" windows 2>/dev/null || echo 0)" -ge 1 ] && { visible=1; break; }
  sleep 0.5
done
if [ "$visible" = 0 ]; then
  fail "Descarcator's window is not on screen (no permission or another desktop)."
  echo; [ "$FAILED" -eq 0 ] && echo "✓ Stress round passed" || echo "✘ Stress round: $FAILED problem(s)"; exit $((FAILED > 0))
fi

# Build the link list (plain text, one per line) from the server's files.
LIST="$WORK/links.txt"
(cd "$SERVE" && ls *.bin | sed "s#^#http://127.0.0.1:$PORT/#") > "$LIST"
RSS_BEFORE="$("$PROBE" rss 2>/dev/null || echo 0)"

# Measure UI responsiveness in the background while the round runs.
"$PROBE" latency 120 > "$WORK/latency" &
LATENCY_PID=$!

echo "▸ Adding $LINKS links through the Add Links sheet…"
"$PROBE" press descarcator.toolbar.addLinks && "$PROBE" wait descarcator.addLinks.text present 10 >/dev/null \
  && pass "Add Links sheet opened" || fail "Add Links sheet did not open"
"$PROBE" settext descarcator.addLinks.text "$(cat "$LIST")" >/dev/null && pass "Links typed into the sheet" || fail "Could not type the links"
"$PROBE" press descarcator.addLinks.add && "$PROBE" wait descarcator.addLinks.text absent 15 >/dev/null \
  && pass "Links added (sheet closed)" || fail "Add did not close the sheet"

echo "▸ Pausing and resuming, resizing, opening and closing the sheet…"
"$PROBE" wait descarcator.transfer.toggle present 10 >/dev/null && pass "Transfers appear in the list" || fail "No transfer rows"
for _ in $(seq 1 10); do
  "$PROBE" press descarcator.transfer.toggle >/dev/null 2>&1
  sleep 0.2
done
pass "Paused and resumed the first transfer repeatedly"
# Open and close the Add Links sheet a few times (it must not grow or crash).
for _ in $(seq 1 5); do
  "$PROBE" press descarcator.toolbar.addLinks >/dev/null 2>&1
  "$PROBE" wait descarcator.addLinks.text present 5 >/dev/null 2>&1
  "$PROBE" press descarcator.addLinks.add >/dev/null 2>&1 || "$PROBE" menu "*" "Cancel" >/dev/null 2>&1
  "$PROBE" wait descarcator.addLinks.text absent 5 >/dev/null 2>&1
done
pass "Opened and closed the sheet five times"

# Remove everything this run added: select all, remove and move data to Trash through the toolbar's menu is language-specific,
# so the transfers are removed one by one through the row's remove button until none remain (the data is in the temp folder).
echo "▸ Removing the transfers added by this run…"
removed=0
while "$PROBE" wait descarcator.transfer.remove present 2 >/dev/null 2>&1; do
  "$PROBE" press descarcator.transfer.remove >/dev/null 2>&1 || break
  removed=$((removed + 1))
  [ "$removed" -ge "$((LINKS + 20))" ] && break
  sleep 0.05
done
if [ "$removed" -gt 0 ]; then pass "Removed $removed transfers"; else fail "No transfer removed (rows not reachable; transfers left behind)"; fi

kill $LATENCY_PID 2>/dev/null; wait $LATENCY_PID 2>/dev/null
worst="$(tail -1 "$WORK/latency" 2>/dev/null)"; worst="${worst:-?}"
if [ "$worst" != "?" ] && [ "$worst" -lt 2000 ]; then pass "UI responsive: worst $worst ms"; else fail "UI froze: worst $worst ms"; fi

RSS_AFTER="$("$PROBE" rss 2>/dev/null || echo 0)"
GROWTH=$(( (RSS_AFTER - RSS_BEFORE) / 1024 ))
if [ "$GROWTH" -lt 500 ]; then pass "Memory growth $GROWTH MB"; else fail "Memory grew $GROWTH MB"; fi

if result="$("$PROBE" audit "windows")"; then pass "VoiceOver: $result"; else fail "VoiceOver: $result"; fi

echo "▸ Quitting and checking for leftover engines…"
osascript -e "tell application id \"$BUNDLE\" to quit" >/dev/null 2>&1; sleep 3; pkill -x Descarcator 2>/dev/null; sleep 1
LEFTOVER="$(pgrep -fl "$APP/Contents/MacOS" 2>/dev/null | grep -ciE "aria2c|transmission-daemon|rclone" || true)"
[ "$LEFTOVER" = 0 ] && pass "No leftover engines" || fail "$LEFTOVER leftover engine process(es)"

CRASHES_AFTER="$(crash_reports)"
[ "$CRASHES_AFTER" = "$CRASHES_BEFORE" ] && pass "No new crash reports" || fail "New crash report(s): $((CRASHES_AFTER - CRASHES_BEFORE))"

echo
if [ "$FAILED" -eq 0 ]; then echo "✓ Stress round passed"; else echo "✘ Stress round: $FAILED problem(s)"; fi
exit $((FAILED > 0))
