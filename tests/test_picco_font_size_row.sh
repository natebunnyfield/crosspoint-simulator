#!/usr/bin/env bash
# Headless: the Picco's Settings list offers Reader Font Size as its SECOND row,
# and picking a size there is stored. Review R-20: nothing pinned it.
#
# The Picco's rocker cannot reach the size control on the Reader Font screen, so
# this row is the only way that device changes the reading size. The firmware
# admits it by name and moves it up one (SettingsActivity.cpp, isPiccoDeviceRow
# and the rotate), so a rename or a filter change would drop it silently.
#
# Usage: tests/test_picco_font_size_row.sh <firmware-checkout-dir>
set -u
FIRMWARE_DIR="${1:?usage: test_picco_font_size_row.sh <firmware-checkout-dir>}"
BIN="${CROSSPOINT_FONT_SIZE_TEST_BIN:-$FIRMWARE_DIR/.pio/build/simulator_picco/program}"
[ -x "$BIN" ] || { echo "SKIP: no $BIN (pio run -e simulator_picco)"; exit 2; }
case "$BIN" in /*) ;; *) BIN="$PWD/$BIN" ;; esac
command -v python3 >/dev/null || { echo "SKIP: python3 not found"; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/fs_/books"
# Beside the card, so the desktop settings watcher neither reads the developer's
# own file nor writes a template into this run.
echo '{}' > "$WORK/settings.json"

# One run on a fresh card. Home forced by holding Back; UP is the rocker's
# next-item. UP x8 rests on Settings, the last Home row. Then UP x$1 down the
# Settings list, CONFIRM, UP, CONFIRM: the row's next choice. Prints the stored
# font size slot.
run_row() {
  rm -rf "$WORK/fs_/.crosspoint"
  local script="200:QTAP:BACK:2500" t=4000 i
  for i in 1 2 3 4 5 6 7 8; do script="$script;$t:UP"; t=$((t + 900)); done
  script="$script;$t:CONFIRM"; t=$((t + 1500))
  for i in $(seq 1 "$1"); do script="$script;$t:UP"; t=$((t + 900)); done
  script="$script;$t:CONFIRM;$((t + 1500)):UP;$((t + 2500)):CONFIRM;$((t + 4500)):QUIT"
  ( cd "$WORK" && SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy \
      CROSSPOINT_SIM_INPUT_SCRIPT="$script" "$BIN" > "$WORK/run$1.log" 2>&1 )
  grep -q "Entering activity: Settings" "$WORK/run$1.log" || { echo "no-settings"; return; }
  python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1])).get("fontSizeSlot", "unset"))
except OSError: print("unsaved")' "$WORK/fs_/.crosspoint/settings.json"
}

first="$(run_row 0)"
second="$(run_row 1)"
third="$(run_row 2)"
# The first and third rows (Reader Font, Typography Settings) are the control:
# the same presses on them leave the size alone.
if [ "$first" = "$third" ] && [ "$second" != "$first" ] && [[ "$first$second" =~ ^[0-9]+$ ]]; then
  echo "PASS: Settings row 2 is Reader Font Size (slot $first -> $second), rows 1 and 3 are not"
  exit 0
fi
echo "FAIL: font size slot after the same presses on row 1: $first, row 2: $second, row 3: $third"
echo "  (want row 2 alone to change it)"
for n in 0 1 2; do grep "Entering activity" "$WORK/run$n.log" | tail -3; done
exit 1
