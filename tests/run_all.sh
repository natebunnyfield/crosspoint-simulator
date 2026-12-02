#!/usr/bin/env bash
# Run every host-compilable simulator test.
#
# Exists because the only way to run this suite was to hand-copy six multi-line
# c++ invocations out of CLAUDE.md, so in practice it ran when someone
# remembered to. There is no CI on push or pull_request in this repo either
# (both workflows are workflow_dispatch), which means a green suite has never
# gated anything.
#
#   tests/run_all.sh          # build and run everything
#   tests/run_all.sh -k wifi  # only tests whose name matches
#
# The eleven shell tests (test_sleep_wake.sh, test_foreground_wake.sh,
# test_queued_tap_wake.sh, test_text_entry.sh, test_read_aloud_capture.sh,
# test_speed_read_live.sh, test_note_editor_repaint.sh,
# test_manage_files_and_wifi_nav.sh, test_web_server_hardening.sh,
# test_blink_upload.sh, test_picco_font_size_row.sh) run at the end via
# run_shell_skip, against CROSSPOINT_FIRMWARE_DIR (default ~/src/
# crosspoint-reader, the same default tools/fw_include_flags.py uses). Each
# needs a desktop binary built from that checkout and a seeded fs_/.crosspoint/
# card, and each uses exit 2 to mean SKIP -- a missing precondition, not a
# broken test -- which is why they get their own runner rather than run_direct.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

FILTER="${2:-}"
[[ "${1:-}" == "-k" ]] || FILTER=""

pass=0 fail=0 skipped=0
failed_names=()

# run_direct <name> <command...> -- already-runnable tests, no compile step.
# The C++ tests need building first; a Python one does not, and faking a compile
# phase for it would only make the report lie about which phase failed.
run_direct() {
  local name="$1"; shift
  if [[ -n "$FILTER" && "$name" != *"$FILTER"* ]]; then
    return
  fi
  printf '%-22s ' "$name"
  if "$@" >"$OUT/$name.log" 2>&1; then
    echo "PASS"
    pass=$((pass + 1))
  else
    echo "FAIL"
    tail -16 "$OUT/$name.log" | sed 's/^/    /'
    fail=$((fail + 1)); failed_names+=("$name")
  fi
}

# run_shell_skip <name> <script> [args...] -- a shell test that is already
# runnable (no compile step, like run_direct) but whose exit 2 means SKIP
# rather than FAIL -- the test_sleep_wake.sh convention for "the precondition
# (a built firmware binary, a seeded card) is missing", not a broken test.
# run_direct/run both call every nonzero exit FAIL, which would misreport a
# missing firmware checkout as red and train people to ignore it, exactly what
# the build_identity/library_sync_plan/cpz_container guard near the foot of
# this file already avoids for the pure-header tests that need one. The exit
# code is captured explicitly into `code` -- `if "$@"` throws it away, which
# is what made these four impossible to fold into `run` in the first place.
run_shell_skip() {
  local name="$1"; shift
  if [[ -n "$FILTER" && "$name" != *"$FILTER"* ]]; then
    return
  fi
  printf '%-22s ' "$name"
  "$@" >"$OUT/$name.log" 2>&1
  local code=$?
  if [[ $code -eq 0 ]]; then
    echo "PASS"
    pass=$((pass + 1))
  elif [[ $code -eq 2 ]]; then
    echo "SKIP"
    skipped=$((skipped + 1))
  else
    echo "FAIL"
    tail -16 "$OUT/$name.log" | sed 's/^/    /'
    fail=$((fail + 1)); failed_names+=("$name")
  fi
}

# run <name> <compile-command...> -- the binary is $OUT/<name>
run() {
  local name="$1"; shift
  if [[ -n "$FILTER" && "$name" != *"$FILTER"* ]]; then
    return
  fi
  printf '%-22s ' "$name"
  if ! "$@" >"$OUT/$name.log" 2>&1; then
    echo "COMPILE FAIL"
    sed -n '1,8p' "$OUT/$name.log" | sed 's/^/    /'
    fail=$((fail + 1)); failed_names+=("$name (compile)")
    return
  fi
  if "$OUT/$name" >>"$OUT/$name.log" 2>&1; then
    echo "PASS"
    pass=$((pass + 1))
  else
    echo "FAIL"
    tail -12 "$OUT/$name.log" | sed 's/^/    /'
    fail=$((fail + 1)); failed_names+=("$name")
  fi
}

cd "$REPO"

run pad_core \
  c++ -std=c++17 -Iios -o "$OUT/pad_core" tests/pad_core_test.cpp ios/PadCore.cpp

# zen_gesture retired 2026-08-22: the three-finger toggle is a native
# UITapGestureRecognizer now (owner: "be sure to swap 3 finger tap to apple";
# ios/CrossPointZenRecognizers.mm), so the SDL detector and its test are
# archived beside their old paths.

# The zen deliberate TAP -- the one gesture left on the SDL classifier since
# every gesture that moves became a native UIKit recognizer (owner 2026-08-22
# "let's use apple for swiping instead"; ios/CrossPointZenRecognizers.mm).
# Pins the tap gates and that the classifier answers None for all motion and
# all multi-finger taps, which is half of the no-double-fire argument.
run zen_verbs \
  c++ -std=c++17 -Iios -o "$OUT/zen_verbs" tests/zen_verbs_test.cpp

# The ONE-FINGER HOLD'S BOOKKEEPING -- the tracker for one hold in flight, and
# nothing else since T-025 moved WHAT the hold does into GestureBindings.h
# below. Three silent failure modes, none reproducible off-device because UIKit
# recognizers live above SDL where no script and no simctl can reach: a stale
# poison (this shipped on 2026-08-27 -- the hold died in one mode with nothing
# in the log to say why), a stale latch (fires once, then never again for the
# life of the app), and a MISSING latch, which lets UIKit's re-delivered .began
# fire twice -- and two zen toggles in one gesture cancel out, which reads on
# device as the gesture doing nothing at all.
run zen_hold \
  c++ -std=c++17 -Iios -o "$OUT/zen_hold" tests/zen_hold_test.cpp

# ZenPrefSync.h -- keeping Settings.app's Zen Mode row honest about the LIVE
# zen state, in BOTH directions (owner bug report 2026-08-29: "keep zen mode
# ios app setting reflective of active value"). Before this header only the
# read direction existed (Settings.app -> live); a gesture toggle (the hold
# above the paper) had no write-back path at all, so the row went stale the
# moment a gesture changed zen and could silently revert it on the next
# visit. Truth-tabled here because the hazard is a feedback loop -- a naive
# direct write from the gesture handler would be read back by the NEXT poll
# as if Settings.app had made the same edit -- and neither NSUserDefaults nor
# a gesture recognizer exists on a host to prove the fix against directly.
run zen_pref_sync \
  c++ -std=c++17 -Iios -o "$OUT/zen_pref_sync" tests/zen_pref_sync_test.cpp

# ShakeFirstResponder.h -- whether the shake catcher may take first responder.
# It re-asserts the status on every CrossPointZenRecognizers_setEnabled call,
# and one of those calls is the zen toggle; one first responder per window,
# and the software keyboard is up BECAUSE SDL's text field holds it -- so
# every zen toggle mid-password dropped the keyboard, and in zen nothing
# could raise it again (audit 2026-09-02, finding 2, P1). Four states, one
# NO; a host cannot drive UIKit's responder chain, so the decision lives here.
run shake_first_responder \
  c++ -std=c++17 -Iios -o "$OUT/shake_first_responder" tests/shake_first_responder_test.cpp

# SleepTouch.h -- what a finger on the glass means while the firmware is
# ASLEEP (S-039, owner 2026-09-06: "can the ios app in zen mode wake up when
# x3 sim is powered down?"). In zen there is no pad and so no POWER capsule;
# the only wakes were the accident of a binding resolving to a button, the
# four-finger tap he reaches for has had no recognizer since the 2026-08-28
# trim, and the hold above the paper toggled zen on a glass that could not
# show it. Two truth tables: asleep in zen the first finger IS the power
# button (out of zen the capsule keeps that job, as on the device), and while
# asleep only a press may be performed. Neither the sleep loop nor a UIKit
# touch can be driven from a host, so the decision lives in the header.
run sleep_touch \
  c++ -std=c++17 -Iios -o "$OUT/sleep_touch" tests/sleep_touch_test.cpp

# ONE gesture-action dispatcher. The SDL deliberate tap carried its own smaller
# switch and missed both actions appended after it (FontFamilyStepBack,
# OpenActionMenu), so binding the tap to either was a silent no-op (audit
# 2026-09-02, finding 1, P1). Source-level pin that the shim's tap branch calls
# CrossPointZenRecognizers_performAction and holds no switch of its own --
# a second switch compiles and is only wrong when the NEXT action is appended.
run_direct tap_dispatch_source \
  python3 tests/tap_dispatch_source_test.py

# A FREEINK_* MACRO WHERE BoardConfig.h IS NOT INCLUDED READS 0, silently, on
# every device: supportsAbsoluteGrayscale answered YES on every X3 build that
# way until 2026-09-25. Fails on any source that tests one without including it.
run_direct freeink_macro_include \
  python3 tests/freeink_macro_include_test.py

# THE TWO TOUCH/MOUSE HINTS, which point opposite ways and are one word apart.
# TOUCH_MOUSE must stay "0" or a real finger is delivered twice -- once to
# padWatch, once to HalGPIO's mouse branch (the X4 Pro digitizer). MOUSE_TOUCH
# must stay "1", SDL's own iOS default: padWatch handles no mouse event, so
# SDL's mouse->touch synthesis is the only way an indirect pointer could ever
# reach it. A "0" sat in MOUSE_TOUCH from the harness's first day -- the
# TOUCH_MOUSE comment beside it applied to the opposite direction. It is inert
# on this bundle (no UIApplicationSupportsIndirectInputEvents, so UIKit never
# reports that touch type), which is precisely why nothing else would catch it:
# both values compile, both link, and both look identical to a finger on glass.
# BUGS.md S-041 is OPEN; this test does not close it.
run_direct pointer_touch_hints \
  python3 tests/pointer_touch_hints_test.py

# THE APP LIFECYCLE EVENTS ARE NEVER QUEUED. SDL_SendAppEvent hands the four
# BACKGROUND/FOREGROUND events (plus TERMINATING and LOW_MEMORY) to
# SDL_CallEventWatchers only -- "We won't actually queue this event" -- so any
# branch reading one out of SDL_PollEvent is dead on a device. S-037's wake fix
# shipped that way on 2026-09-06 and did not run on a phone for eighteen days;
# the compiler cannot see it (the branch is reachable code on a real type) and
# test_foreground_wake.sh could not, because the script's FOREGROUND verb goes
# through SDL_PushEvent, which DOES queue. Source-level gate: the poll loop must
# not test for one of these types, and the watch must be installed.
run_direct lifecycle_watch_source \
  python3 tests/lifecycle_watch_source_test.py

# WHAT EVERY GESTURE DOES (ios/GestureBindings.h), after the owner made the
# bindings configurable from Settings.app on 2026-08-28 (T-025) and then re-cut
# the SET twice the same day. What ships is 17 gestures -- single taps on 1 and
# 2 fingers, swipes on 1 and 2 fingers in four directions, long presses on 1 and
# 2 fingers, pinch, rotation, shake -- in a LAYERED model: a global row for each,
# which the strip above the paper and the band below it may override for the six
# single-finger ones. There is no "on the paper": a landing point between the
# boundaries is simply one nothing overrides.
#
# The property this exists for is that EVERY SURVIVING DEFAULT REPRODUCES THE
# PREVIOUS BUILD. An install that never opens the setting must behave as build
# 157 did, and there is no way to see that it does not except by using the app
# for a while and noticing a gesture feels wrong. So every default is asserted
# against the live mapping it replaced, by name and by button, and an unwritten
# key (0), a junk value and a value from a future build all resolve to it.
#
# THE TWO DELIBERATE DIFFERENCES ARE ASSERTED BY NAME: the three-finger tap
# (which toggled zen) and the four-finger tap (power) went with the finger
# counts the trim removed, so the test pins both keys ABSENT from Root.plist,
# pins that nothing ships bound to POWER while POWER is still OFFERED, and pins
# that exactly one row -- the hold above the paper -- ships bound to the zen
# toggle. A silent re-add is the failure mode; a ruling reversed by accident is
# what it would look like.
#
# The owner's rulings are pinned as rulings, so that removing one is a conscious
# act: an unbound gesture fires nothing (and must NOT fall back to its default,
# the obvious way to write this wrong); two gestures may share one action, with
# no conflict detection; ANY binding may be cleared, the zen ones included and
# with no guard, because they are ordinary bindings ("zen is toggleable in
# settings. drop this concern."); and zen scope is a property of the GESTURE AND
# ITS ZONE, not of the action bound to it -- a regression guard against the
# plausible implementation that promotes any gesture holding the toggle to
# always-on, and against the subtler inverse, where an INHERITED action would
# take the global row's gate instead of the zone's.
#
# It also reads the shipped Root.plist (hence the `cd` above): every row's key,
# its DefaultValue against defaultAction() -- a disagreement there is a switch
# that DISPLAYS one action and PERFORMS another, since CrossPointPrefs.mm builds
# its registration domain from those same DefaultValues -- the actions each row
# offers, each row's title, the GROUP it sits in, the ORDER, and that no row
# configures a gesture ON the paper.
run gesture_bindings \
  c++ -std=c++17 -Iios -o "$OUT/gesture_bindings" tests/gesture_bindings_test.cpp

# ...and that the plist is still the header's PROJECTION. The 38 gesture rows in
# Root.plist are generated by tools/gen_gesture_plist.py, so the likely failure
# is not a typo but a stale run -- a header edited and the generator not
# re-run. The test above catches a drifted key, default, title, group or order;
# this catches the rest, including the FooterText prose that only lives in the
# generator. Cheap, and it is the difference between "the plist is checked" and
# "the plist is what the header says".
run_direct gesture_plist \
  python3 tools/gen_gesture_plist.py --check

# ...and the PICCO app's page, which tools/gen_picco_settings_plist.py derives
# from the X3 one at configure time, so nothing else ever opens it. Since
# 2026-11-27 it carries zen and every gesture row except the six one-finger
# globals (a one-finger touch on the Picco's page is the firmware's); this pins
# that set against GestureBindings.h, that Zen ships OFF there, and that every
# other row is the X3's byte for byte. It replaced the generator's own
# "no gesture/zen row survived" check, which is no longer the truth.
run_direct picco_settings_plist \
  python3 tests/picco_settings_plist_test.py

# ios/PiccoPad.h -- the Picco pad's optional Up/Down pair (Settings > Buttons >
# Up/Down Buttons, 2026-11-27, owner: "just match x3 app and make it an ios app
# setting (default off)"). Pure, so the three silent failure modes are pinned
# here: OFF places nothing (today's pad pixel for pixel); the pair NEVER sits
# on POWER, the slide switch, the keyboard chip, Select or the rocker -- a
# collision refuses it and names the control instead of moving anything; and
# Up is the LEFT half, as on the X3 pad, not the Picco rocker's swapped halves.
run picco_pad \
  c++ -std=c++17 -Wall -Wextra -Iios -o "$OUT/picco_pad" tests/picco_pad_test.cpp

# VolumePageTurn.h -- the hardware volume rocker as the firmware's page rocker
# (owner 2026-09-05, Settings.app toggle, OFF by default). The phone half is
# AVAudioSession.outputVolume by KVO with the level written back through a
# hidden MPVolumeView slider after every press; none of that exists on a host
# and simctl cannot press a volume button, so what is pinned is the decision
# each event feeds: which way the level moved (up = front RIGHT = next page,
# down = front LEFT = previous), that the restore's own echo is not read as
# the opposite press, and that a level at 0.0 or 1.0 -- where the next press
# in that direction produces no event at all -- is moved to the middle when
# the feature arms, swept across all 17 levels. Every one of those is silent on
# a device. Reads Root.plist and the adapter as text too: DefaultValue equals
# the header's default (the registration domain is built from that plist),
# the key the backend reads is the key the row writes, the row sits outside
# the generated gesture span, and the press goes through gpio.queueButtonTap
# -- the one route an edge raised outside HalGPIO::update() reaches the
# firmware -- with MediaPlayer linked by name.
run volume_page_turn \
  c++ -std=c++17 -Iios -o "$OUT/volume_page_turn" tests/volume_page_turn_test.cpp

# The four tilts' arming rule (2026-09-06): neutral is CAPTURED rather than
# assumed flat, a held pose fires once, a diagonal fires nothing, and the
# motion stream runs only while a row is bound. None of CMMotionManager exists
# on a host, so the arithmetic is proved here and the adapter stays thin.
run tilt_gestures \
  c++ -std=c++17 -Iios -o "$OUT/tilt_gestures" tests/tilt_gestures_test.cpp

# The page-tap candidate's arm/spoil lifecycle (2026-08-21 audit findings #1
# and #3): no exit path may leave it latched, and a second concurrent finger
# spoils it. Pure because the SDL event watch it was extracted from cannot be
# compiled off-device, and both failure modes are silent.
run tap_candidate \
  c++ -std=c++17 -Iios -o "$OUT/tap_candidate" tests/tap_candidate_test.cpp

# Reads ios/Settings.bundle/Root.plist from the repo root -- hence the `cd`
# above -- and cross-checks every row label against the tone that row selects.
run pad_palette \
  c++ -std=c++17 -Iios -o "$OUT/pad_palette" tests/pad_palette_test.cpp

# The iPad's black band above the paper (ios/PadTopBand.h), extracted from
# layoutPadTablet 2026-08-30/31 specifically so its FLOOR can be host tested --
# SDL_GetWindowSafeArea cannot be driven from here, so the arithmetic is the
# only part of the real bug this suite can reach. Owner ruling
# (docs/ipad-layout-2026-08-29.md, foot): "keep 16 pt, and add a test." Pins
# the shipped iPad Pro 13 numbers byte for byte, then proves the floor binds
# when the derived unit collapses to 0 (the exact case a hidden status bar
# produces: safeTop reports 0 on the very next layout pass) by running the
# pre-floor formula against the same inputs and showing it reproduces
# card=0.0px -- the band silently disappearing.
run pad_top_band \
  c++ -std=c++17 -Iios -o "$OUT/pad_top_band" tests/pad_top_band_test.cpp

# The keyboard chip's chevron: that it antialiases, and that it is still the
# same shape it was when the owner approved it.
run chevron_coverage \
  c++ -std=c++17 -Iios -o "$OUT/chevron_coverage" tests/chevron_coverage_test.cpp
# The page's own ink and paper: the defaults byte-for-byte, the interpolation
# that produces every gray between them, the hex parsing behind the Custom
# fields, and the contrast figures the preset rows print in Settings.app. Reads
# Root.plist from the repo root, same as pad_palette above.
run panel_palette \
  c++ -std=c++17 -Isrc -o "$OUT/panel_palette" tests/panel_palette_test.cpp

# The light page's historical-ink picker core (2026-08-22 doctrine: light mode
# is paper and ink; dark keeps the gun mixer). Every ink x paper pair floor
# swept at 7:1, the Beer-Lambert dilution ramp pinned monotone and byte-exact
# at both ends, and the default pinned to the shipped 2D2D2D-on-FBFBF9 -- all
# wrong-COLOR failure modes no other test can see. -Iios as well: it also pins
# that makePaletteOn preserves every offered paper byte-for-byte as the pad's
# field, which is the color half of the panel/sheet seam.
# -O1 is not a style choice: the ink x paper x dial sweeps make this the
# suite's single biggest cost (~6.4 s at -O0 against 0.15 s to compile it).
run light_ink \
  c++ -std=c++17 -O1 -Isrc -Iios -o "$OUT/light_ink" tests/light_ink_test.cpp

# The AA plane decode. Dark mode paints only full ink in the base pass, so every
# glyph edge arrives base-WHITE and flagged -- and the decode used to discard
# exactly those, leaving dark-mode text with no antialiasing at all. The masks
# are the firmware's own, so this tests the contract rather than the code.
# ST-010's page fade: the decay of the page you are reading, its floor, and
# that the floor stays legible on every palette -- including the low-contrast
# one, which cannot afford to fade at all.
run page_fade \
  c++ -std=c++17 -Isrc -o "$OUT/page_fade" tests/page_fade_test.cpp

# When a phosphor trail stops being able to change a pixel -- the rule that ends
# the self-driving present loop. Both failure modes are silent: one present too
# early and a visible ghost pops off the glass, one trail too late and a core
# burns redrawing one picture. It is also the case where the desktop canary is
# actively MISLEADING: SDL's software blitter truncates its blends, so the trail
# dies earlier there than on a rounding GPU backend, and a model tuned against a
# desktop capture ships a ghost to the phone. The test runs both arithmetics
# against the bound.
run trail_lifetime \
  c++ -std=c++17 -Isrc -o "$OUT/trail_lifetime" tests/trail_lifetime_test.cpp

run grayscale_preview \
  c++ -std=c++17 -Isrc -o "$OUT/grayscale_preview" tests/grayscale_preview_test.cpp

run wifi_host \
  c++ -std=c++20 -Isrc -DCROSSPOINT_SIM_HOST_WIFI=1 -o "$OUT/wifi_host" tests/wifi_host_test.cpp

run http_dispatch \
  c++ -std=c++20 -Isrc -DCROSSPOINT_SIM_HOST_HTTP=1 -o "$OUT/http_dispatch" tests/http_dispatch_test.cpp

# The update screens' flight recorder (src/SimUpdateTrace.h, S-042). Update
# Fonts / Update Library were reported frozen on the phone twice and the second
# report did not reproduce on the iOS Simulator, so this instrument is the whole
# of what the next report can tell us -- it has to write what it promises, and
# only once per stall, or the 256 KB firmware.log rotates over the answer.
# Compiled with the iOS HTTP define so the phone's fetch branch is traced.
run update_trace \
  c++ -std=c++20 -Isrc -DCROSSPOINT_SIM_HOST_HTTP=1 -o "$OUT/update_trace" tests/update_trace_test.cpp

# The update runs' keep-awake lease (src/SimKeepAwake.h, S-042): the idle
# timer is held for the run and the OWNER'S value comes back on every exit --
# done, failed, stopped, Back, sleep, home, a reboot, a trip to the background.
# Both failure modes are silent (a phone that never locks; a setting flipped).
run keep_awake \
  c++ -std=c++20 -Isrc -o "$OUT/keep_awake" tests/keep_awake_test.cpp

# Streaming host HTTP (src/SimHttpStream.h, S-042): bytes reach the reader as
# they arrive, the producer is held at the cap, abort wakes both sides, and a
# fixture over the cap does not deadlock the open.
run http_stream \
  c++ -std=c++20 -Isrc -o "$OUT/http_stream" tests/http_stream_test.cpp $([ "$(uname)" = Darwin ] && echo -lcurl)

# The host SETTINGS channel -- the wire that carries a GitHub token from a
# surface the owner can reach to Update Library's fetch. Update Library was
# unconfigurable on iOS until this existed: the token lives in
# SETTINGS.githubToken, set by hand-editing settings.json on the card, and a
# phone cannot open that file. Two arms, because the switch is compile-time and
# each arm is a different implementation. The host arm forces the phone's branch
# on (same escape hatch as CROSSPOINT_SIM_HOST_WIFI above -- the real backend is
# ios/CrossPointHostSettings.mm, which compiles nowhere else) and covers
# truncation into the firmware's fixed char[104], which is the failure mode with
# teeth. The desktop arm covers the env-var QA hatch AND two text gates no
# compiler can do: that the NSUserDefaults key in the backend is the same string
# as the Root.plist row's Key (a typo there is silent -- the owner types a token
# and is told forever that there is none), and that nothing in that file logs
# the value.
run host_settings_host \
  c++ -std=c++20 -Isrc -DCROSSPOINT_SIM_HOST_SETTINGS=1 -o "$OUT/host_settings_host" tests/host_settings_test.cpp

run host_settings_desktop \
  c++ -std=c++20 -Isrc -o "$OUT/host_settings_desktop" tests/host_settings_test.cpp

# THE HOST BATTERY'S RESOLUTION ORDER. Every failure mode here is a wrong
# picture that still renders and still passes a build: a phone showing 100 %
# beside iOS's own status bar, a charging bolt that never goes out, or a
# headless capture whose battery quietly stops matching the one it was taken
# with. The iOS backend needs a real device to answer, so what is pinned is the
# decision -- which reading wins, that 0 % is a level and -1 is not, and that
# the plug edge fires once per edge and not on the first reading (which would
# repaint on every cold boot).
run host_battery \
  c++ -std=c++20 -Isrc -o "$OUT/host_battery" tests/host_battery_test.cpp

# THE SEEDED-FAMILY LEDGER's decision table. Deleting a bundled font did not
# stick: the firmware removed the directory and the harness cloned it straight
# back on the next launch, every launch (owner, 2026-09-15). The fix turns
# "bundled, absent, and we are the ones who put it there" into "the owner
# deleted it". Both ways of getting that wrong are silent and only show up a
# launch later on a device -- a font that will not stay deleted, or a family a
# new app version adds that never appears at all.
run seed_ledger \
  c++ -std=c++20 -Isrc -o "$OUT/seed_ledger" tests/seed_ledger_test.cpp

run restart_semantics \
  c++ -std=c++20 -Isrc -o "$OUT/restart_semantics" tests/restart_semantics_test.cpp src/SimulatorLifecycle.cpp

run task_registry \
  c++ -std=c++20 -Isrc -o "$OUT/task_registry" tests/task_registry_test.cpp

run text_entry_enter \
  c++ -std=c++20 -Isrc -o "$OUT/text_entry_enter" tests/text_entry_enter_test.cpp

run host_keyboard \
  c++ -std=c++20 -Isrc -o "$OUT/host_keyboard" tests/host_keyboard_test.cpp

run readaloud_lines \
  c++ -std=c++20 -Isrc -o "$OUT/readaloud_lines" tests/readaloud_lines_test.cpp

run readaloud_geometry \
  c++ -std=c++20 -Isrc -o "$OUT/readaloud_geometry" tests/readaloud_geometry_test.cpp

run spoken_page_text \
  c++ -std=c++20 -Isrc -o "$OUT/spoken_page_text" tests/spoken_page_text_test.cpp

# Whether the Speak Screen exposure has to be rebuilt (src/ReadAloudExposure.h).
# The level check that runs every frame and re-pushes the held page whenever
# what assistive technology can reach stops matching what it should be. It is a
# pure header for the same reason the two above are: ios/CrossPointAccessibility
# .mm compiles only on a Mac, cannot be single-stepped on a phone, and every way
# this predicate can be wrong is SILENT -- the page is captured, the text is
# right, nothing logs, and the symptom is iOS saying "No speakable content could
# be found on the screen" over a page that is on the glass. Three of its terms
# were missing (a page published before the container existed, a container lost
# after a good build, a page view retained by a detached host); each is marked
# REGRESSION in the test and each fails against the boolean this replaced.
run readaloud_exposure \
  c++ -std=c++20 -Isrc -o "$OUT/readaloud_exposure" tests/readaloud_exposure_test.cpp

run read_aloud_channel \
  c++ -std=c++20 -Isrc -o "$OUT/read_aloud_channel" tests/read_aloud_channel_test.cpp

# The shake -> font-family channel (consume-once, bursts collapse, reboot
# drops a pending step). Pure for the same reason ReadAloudChannel is.
run font_family_step \
  c++ -std=c++17 -Isrc -o "$OUT/font_family_step" tests/font_family_step_channel_test.cpp

# The bindable-gesture -> Manage Files action-menu channel (T-027; same
# consume-once, burst-collapses-to-one, reboot-drops-pending contract as
# font_family_step above, minus the direction FontFamilyStepChannel carries).
run open_action_menu_channel \
  c++ -std=c++17 -Isrc -o "$OUT/open_action_menu_channel" tests/open_action_menu_channel_test.cpp

# S-034: the reader's published text insets, packed into ONE atomic instead of
# four independent ones, because the four-atomic shape let a main-thread
# reader (ios/CrossPointIOSShim.cpp's pollReaderInsets(), every frame) observe
# a TORN mix of two different publishes from the firmware's render task -- the
# new top from a font-size change's reflow paired with the old bottom from the
# page before it, say. That combination feeds the zen layout's shift
# arithmetic directly and does not correspond to any real page, which is a
# mechanism for "the page updates at full height then immediately becomes
# single-finger mode" (owner report, 2026-08-31) that no amount of
# pre-warming the LAYOUT CALL can fix, because the READ it warms from is what
# was unsound. The concurrency case in this test is built to fail against the
# four-atomic shape it replaced -- it does, at roughly a 50% torn rate under
# contention, checked by hand against a throwaway copy of the old class -- and
# cannot fail against a single atomic, which cannot return a value it never
# stored whole.
run reader_insets_channel \
  c++ -std=c++20 -Isrc -o "$OUT/reader_insets_channel" tests/reader_insets_channel_test.cpp

# 2026-10-11, the font-size FLASH (docs/font-resize-flash-jitter-2026-10-11.md):
# the coalescing hold that keeps the 1-bit pass off the glass was asked once,
# without the pixel lock, so a present already in flight when the 1-bit pass
# wrote pixelBuf uploaded that frame -- the writer arms the hold inside the
# lock, after the write. presentIfNeeded now asks again under the lock, through
# this one predicate. Silent failure mode: a full-screen black-and-white frame
# for ~60 ms on the phone, never on a page turn (nothing presents then), and
# invisible to every capture because a due screenshot overrides the hold.
# The staged-insets half of the same fix is in reader_insets_channel above.
# THESE TWO GUARD THE PURE PIECES, NOT THE WIRING: delete the second check from
# presentIfNeeded and both still pass. font_resize_wiring below is the gate on
# the wiring.
run present_hold \
  c++ -std=c++17 -Isrc -o "$OUT/present_hold" tests/present_hold_test.cpp

# ...and its WIRING, as a SOURCE GATE (adversarial review of 576ad65, finding 3:
# removing the fix left every test green). A structural check on the source
# text, not a behavioral test -- the race needs the render thread, the main
# thread and a present in flight at the 1-bit write, and it never reproduced on
# the desktop even before the fix, so no headless run here can fail without it.
# Fails when the second hold check leaves the upload's pixel-lock block, when a
# caught present stops staying owed, when its decline line stops logging under
# the Diagnostics Log, when either pixel writer stops committing the staged
# insets (or commits on a reconvert), or when the page identity stops arming
# them. Proven to fail with the second check deleted.
run_direct font_resize_wiring \
  python3 tests/font_resize_wiring_test.py

# THE TURNED PAGE'S LANDSCAPE (owner 2026-10-04, docs/turned-page-landscape-plan-2026-10-04.md):
# src/TurnedPageLandscape.h decides what the iOS app may rotate to and lays out
# the split pad, and every way either goes wrong is silent -- a phone that cannot
# rotate on a wide table (or rotates on every page), a counter-clockwise turn the
# 2026-08-19 ruling forbids, an iPad hint that differs from the startup one and
# so asks UIKit to re-query for nothing, or a control under the page or the
# Dynamic Island at some phone size nobody photographed. Pins all of it at six
# real window sizes, phone and iPad, zen and not.
run turned_page_landscape \
  c++ -std=c++20 -Isrc -o "$OUT/turned_page_landscape" tests/turned_page_landscape_test.cpp

run read_aloud_core \
  c++ -std=c++17 -Iios -o "$OUT/read_aloud_core" tests/read_aloud_core_test.cpp ios/ReadAloudCore.cpp

# S-023, and the one link of the Speak Screen chain no C++ test here can reach:
# the iOS adapter's own boot path. Its reboot is a longjmp, so every static in
# ios/CrossPointReadAloud.mm survives while the channel flag they mirror is
# re-seeded -- and the pref-derived seed in begin() plus a surviving edge cache
# in perFrame left capture OFF for the rest of the process. The owner's
# a11y.log, 2026-08-26: healthy at t=112, `page=0B rects=0 fb=0B` from t=3738.
# Source-level because the live check needs UIKit, a booted phone and a reboot
# mid-run; it fails on all three of its properties against the pre-fix file.
run_direct readaloud_reboot_seed \
  python3 tests/readaloud_reboot_seed_test.py

# SimulatorLifecycle.cpp is compiled in so the millis-rebase registrar it
# registers is the REAL one the test's runAll() exercises (same trick as
# restart_semantics below).
run reboot_resets \
  c++ -std=c++20 -Isrc -o "$OUT/reboot_resets" tests/reboot_resets_test.cpp src/SimulatorLifecycle.cpp

run semphr_reboot \
  c++ -std=c++20 -Isrc -o "$OUT/semphr_reboot" tests/semphr_reboot_test.cpp

# The phone-readable firmware log. A TestFlight build throws stderr away, so
# this file is the only route a LOG_DBG line has to the owner; the test holds
# it to the four things they cannot verify themselves -- silent until asked
# for, byte-exact, actually silent again when switched off, and bounded.
run firmware_log_file \
  c++ -std=c++20 -Isrc -Itests -o "$OUT/firmware_log_file" tests/firmware_log_file_test.cpp

run heap_budget \
  c++ -std=c++20 -Isrc -o "$OUT/heap_budget" tests/heap_budget_test.cpp src/SimulatorHeap.cpp

# The web server's dispatch hand-off must signal the parked worker from a SCOPE
# GUARD (src/WebServer.cpp, handleClient()). Source-level since 2026-08-23: the
# C++ test this replaces included ZERO repo headers and re-implemented both the
# bug and the fix locally, so deleting the guard from the shipping code left it
# green -- and its assertions were bare assert(), which -DNDEBUG compiles away.
# The archived original sits beside its old path.
run_direct dispatch_signal \
  python3 tests/dispatch_signal_test.py

# When the system appearance may overwrite the owner's Dark Mode choice
# (ios/AppearanceSeed.h). Both of its failure modes have shipped: seeding every
# launch killed the in-app toggle, and seeding only once meant a phone switched
# to dark while the app was closed came up light. Pure, so it needs no UIKit.
run appearance_seed \
  c++ -std=c++20 -o "$OUT/appearance_seed" tests/appearance_seed_test.cpp

# The desktop's settings file. Every failure mode is a dial that silently does
# not apply -- a bad line reverting every OTHER dial, a missing key answering 0
# where 0 is a real choice (grain off, fade off), or the shipped template not
# parsing to the defaults it documents.
run sim_settings_file \
  c++ -std=c++17 -Isrc -o "$OUT/sim_settings_file" tests/sim_settings_file_test.cpp

# SimHttpFetch's libcurl branch, which replaces the popen(curl) subprocess on
# macOS because the App Sandbox forbids spawning one. It compiles only there,
# and this suite usually runs on Linux, so tests/mock_curl/ supplies a
# <curl/curl.h> that records the options set and replays a scripted outcome --
# the branch is then exercised wherever the suite runs. The request assertions
# are the point: that -L, the IDLE timeout pair (a TOTAL timeout shipped once
# and killed healthy downloads at 60 s), NOSIGNAL and the auth/method/header
# plumbing are all actually set. Six deliberate mutations of the implementation
# were each caught before this line was added.
run sim_libcurl \
  c++ -std=c++17 -Itests/mock_curl -o "$OUT/sim_libcurl" tests/sim_libcurl_test.cpp

# The phosphor mixer's math. Every failure mode is a wrong color or a wrong
# decay: a blend averaged in sRGB bytes instead of linear light darkens every
# mixture, a premix accepted as an ingredient mixes a mixture, and a tail that
# points at the wrong component makes the afterglow die toward the wrong color.
run phosphor_mix \
  c++ -std=c++17 -Isrc -o "$OUT/phosphor_mix" tests/phosphor_mix_test.cpp

# The four-gun mixer's CSV codec. Weights are POSITIONAL, never matched by
# preset: two guns may share a phosphor, and the by-preset lookup this
# replaces collapsed both onto one stored pair (the duplicated-guns bug,
# 2026-08-22). Every failure mode is a silently rewritten recipe.
run gun_mix_csv \
  c++ -std=c++17 -Isrc -o "$OUT/gun_mix_csv" tests/gun_mix_csv_test.cpp

# The grain field. Every failure mode is a wrong PICTURE -- a field that only
# darkens is the difference between texture and the page-flash bug class, "off"
# that is nearly-off instead of bit-exact is a silent change to every install
# that turned it off, and a cell that regressed to one pixel drops below acuity
# and renders as the flat fill the feature exists to replace. None of that
# compiles differently.
run phosphor_grain \
  c++ -std=c++17 -Isrc -o "$OUT/phosphor_grain" tests/phosphor_grain_test.cpp

# WHICH of those fields composites, and the mutual exclusion that makes every
# budget above and below it true. Each surface pass clamps itself to a budget
# computed on the assumption that IT IS THE ONLY PASS, so two fields over one
# page multiply and the product can sit under the 7:1 floor that seven separate
# tests each prove individually. That rule was five lines in the middle of a
# 4,800-line present function with no coverage at all until 2026-08-23; it is
# src/FieldSelection.h now, and this sweeps the whole dial space for it. Also
# pins the two budget SHARES, which were bare literals at three sites in
# HalDisplay.cpp and four more in this directory -- so the app and its tests
# could disagree with no symptom at all.
run field_selection \
  c++ -std=c++17 -Isrc -Itests -o "$OUT/field_selection" tests/field_selection_test.cpp

# Known-answer vectors for the host MD5 shim, RFC 1321's own test suite. Exactly
# the argument sha256 above is here for, never applied to MD5 until 2026-08-23:
# src/MD5Builder.h is a dispatcher over TWO implementations that must agree
# (CommonCrypto on macOS, OpenSSL on Linux) and neither had a single vector. A
# divergence is not a crash, it is the same book hashing two ways on two
# machines -- which the file-transfer and font-download paths compare.
run md5 \
  c++ -std=c++17 -Isrc -Itests -o "$OUT/md5" tests/md5_test.cpp

# The 2026-08-22 doctrine split: letterpress is the light page's surface,
# scanlines the dark one's. Both pure headers whose every failure mode is a
# wrong picture -- same reason phosphor_grain has a test.
run letterpress \
  c++ -std=c++17 -Isrc -o "$OUT/letterpress" tests/letterpress_test.cpp

# The letterpress field is rebuilt only inside the box where the ink changed
# (src/LetterpressDirty.h), because the whole 1600x960 rebuild cost ~54 ms of
# main thread on every menu step on the phone. The box must be grown by one
# pixel for the 3x3 window, or the stroke's neighbors keep a stale rim; this
# compares the partial rebuild against the whole one, pixel for pixel, over
# 300 chained random edits, and shows the ungrown box fails.
# crosspoint-reader docs/menu-nav-lag-2026-11-27.md.
run letterpress_dirty \
  c++ -std=c++17 -O2 -Isrc -Itests -o "$OUT/letterpress_dirty" tests/letterpress_dirty_test.cpp

# The dark page's scanline field is likewise refilled only where a pixel's
# beam-current bucket moved (src/ScanlinesDirty.h), because the whole rebuild
# cost ~26 ms of main thread per dark menu step on the desktop at 1x. A field
# pixel reads only its OWN bucket, so no growth: compares the refill against a
# whole rebuild, pixel for pixel, over 300 chained random edits with the corner
# defocus off and 300 with it on, and shows a stale pixel is caught.
# crosspoint-reader docs/menu-nav-lag-2026-11-27.md (O6).
run scanlines_dirty \
  c++ -std=c++17 -O2 -Isrc -Itests -o "$OUT/scanlines_dirty" tests/scanlines_dirty_test.cpp

# Raking light (2026-09-25 spike, reworked 2026-09-26, src/RakingLight.h): the
# letterpress deboss and the sheet itself lit from a direction the phone's tilt
# sets, under four 0..200 dials. Pins that splitting letterpress::multiplierAt
# into termsAt + a combiner moved no code value (against a frozen copy of the
# pre-split body, a million windows); the four dials' mappings (strength 0 is
# today's depth, lamp height 100 is a rake of EXACTLY 1, tilt range 0 pins the
# lamp); that the reference light maps to framebuffer top-left in every
# orientation; that the light turns the physical way for a roll and is EXACTLY
# today's at neutral; that flat panel pixels are untouched under every light
# and strength and the deboss is bounded by depth * gain * rake; that the
# edge-only relight equals a full per-pixel lighting; the quantizer's
# hysteresis; and the LAMP FIELD: darken-only, never past its per-pixel budget,
# the bright side is the lamp's side, a slope rising toward the lamp is shaded,
# and a 7:1 floor sweep over three palettes, every dial extreme and every light
# with the lamp at its darkest pixel.
run raking_light \
  c++ -std=c++17 -Isrc -Itests -o "$OUT/raking_light" tests/raking_light_test.cpp

# E-ink mode (2026-09-25 spike, src/EinkPanel.h): the light page as the X3's
# own e-paper panel. Pins the X3 waveform tables frame for frame against
# freeink-sdk's Uc8253X3Luts.h (full 62 frames, the half a SCRUB with no
# inversion), that the per-class affine form equals stepping the panel frame by
# frame, that the full flash shows the new page in negative and ends on it,
# that the ghost cap computed from the palette holds the 7:1 floor -- measured
# on RENDERED output after 14 partials, on the frozen page and the default one
# -- that a palette already under the floor draws no ghost at all, and that a
# clearing refresh (firmware HALF, or the host's shake) leaves the exact page.
run eink_panel \
  c++ -std=c++17 -Isrc -Itests -o "$OUT/eink_panel" tests/eink_panel_test.cpp

# The ghost CALIBRATION tool (tools/eink_calibrate.py, 2026-09-25): reads
# kResidueToWhite / kResidueToBlack / kKeep off photographs of a real panel.
# Its selftest photographs a synthetic panel with KNOWN residues -- exposure
# drift between shots, sensor noise, a 1 px misregistration -- and fails unless
# all three come back. It caught its own first bug: normalizing by pixels that
# had just turned ink divided the to-black residue away (0.018 for 0.025).
if python3 -c 'import numpy, PIL' 2>/dev/null; then
  run_direct eink_calibrate \
    python3 tools/eink_calibrate.py --selftest
else
  printf '%-22s %s\n' "eink_calibrate" "SKIP (python3 numpy/Pillow not available)"
  skipped=$((skipped + 1))
fi

run scanlines \
  c++ -std=c++17 -Isrc -o "$OUT/scanlines" tests/scanlines_test.cpp

# Ink rounding: the press rounds the type's corners and spreads its ink, on
# the four-level page image BEFORE the palette ramp (the one pass allowed to
# remove ink, because it reshapes the type rather than shading it). Pins that
# 0 is bit-exact off, that the output is still exactly four levels at every
# rung (owner 2026-08-24, "keep 4 levels"), that a convex corner loses ink and
# a concave one gains it, and that a 3 px stem and a 3 px counter survive
# standard -- the legibility failure the contrast floor cannot see.
run ink_rounding \
  c++ -std=c++17 -Isrc -o "$OUT/ink_rounding" tests/ink_rounding_test.cpp

# The one-shot migration of a stored 0 to the 2026-09-12 Ink defaults (45 /
# 55): a written value beats a registered default forever, so builds 187/188
# would have kept a flat page. Pins that only a 0 moves, each key on its own,
# and that a 0 chosen after the marker is set stays 0.
run ink_defaults_migration \
  c++ -std=c++17 -Isrc -o "$OUT/ink_defaults_migration" tests/ink_defaults_migration_test.cpp

# The 2026-08-23 roadmap items, all three pure headers with the same property:
# every failure mode is a wrong picture nobody is looking at when it happens.
#
# show_through covers the paper item (roadmap 1a) and the per-stock opacity it
# rides on -- a mirror in the wrong coordinate space, a downsample that samples
# the dither instead of averaging it (ST-008 through the back door), and a
# fourth consumer of the paper budget that does not declare its share.
run show_through \
  c++ -std=c++17 -Isrc -o "$OUT/show_through" tests/show_through_test.cpp

# corner_defocus covers the dark item (D3), and the claim only a test can make:
# a defocused corner must lose raster CONTRAST while losing no LIGHT. A field
# that forgets to divide the widening out of its own normalization lifts the
# corners instead, which is the page-flash bug class wearing a physics
# argument. It also pins the ellipse -- an isotropic model passes every other
# check here and reads as "the corner text is worse".
run corner_defocus \
  c++ -std=c++17 -O1 -Isrc -o "$OUT/corner_defocus" tests/corner_defocus_test.cpp

# power_off_collapse covers the sleep animation (D8). Its first frame must be
# the sleep screen byte for byte -- anything else is a flash at sleep -- and its
# last must be exactly dark, or a lit dot sits on the glass all night.
run power_off_collapse \
  c++ -std=c++17 -Isrc -o "$OUT/power_off_collapse" \
  tests/power_off_collapse_test.cpp

# power_on_warm_up covers the other half of the same switch. Its LAST frame must
# be the page byte for byte, or every wake leaves a permanent dim; and its
# settle phase must never ask for more light than nominal, because that phase
# composites over the finished page as a darken-only MOD and an additive pass
# over a dark ground is the page-flash bug class.
run power_on_warm_up \
  c++ -std=c++17 -Isrc -o "$OUT/power_on_warm_up" \
  tests/power_on_warm_up_test.cpp

# Chain and laid lines for a laid paper stock (2026-08-22 paper research). At
# ~1.9 px the laid pitch is ST-008 territory, so this pins the box-integrated
# no-beat case the way scanlines_test pins its 2.39 px pitch, plus per-page
# determinism, darken-only, and the floor through the sheet budget split.
run laid_structure \
  c++ -std=c++17 -Isrc -o "$OUT/laid_structure" tests/laid_structure_test.cpp

# The paper the letterpress prints on: its marks, and its identity. Two failure
# classes no compiler can see. A defect that LIFTS is the page-flash bug class;
# a mark that outlives the paper's REMAINING budget (the tooth already spent
# against it, and its clamp is conditional) puts a reading page under 7:1; and a
# page seed that still carries the launch seed renders perfectly while failing
# the one claim the feature exists for -- the same page is the same sheet.
run paper_defects \
  c++ -std=c++17 -O1 -Isrc -o "$OUT/paper_defects" tests/paper_defects_test.cpp

# THE COMPOSITE (docs/surface-roadmap.md section 8, docs/composition-test-
# 2026-08-29.md). field_selection and the seven passes above each prove ONE
# field against the 7:1 floor, alone -- every one of them computes its
# darkening budget on the assumption that it is the only pass spending it.
# "Individually safe and jointly over" is the exact failure the defect layer
# was rescued from once already; nothing before this file walked every dial
# to its maximum AT ONCE, through fieldselect::select() and the real
# budget-sharing chain SurfaceSheet.cpp actually calls, and asked whether the
# composite still clears the floor. It found a real one on its first run: a
# NAMED PRESET (Latte, 7.06:1, the tightest page this repo ships) selected
# directly bypasses the ink-picker's drift-aware density clamp, so sheet-to-
# sheet drift alone -- no other dial contributing anything -- drags it to
# 6.937:1. Not reachable on iOS today (the shipped page is frozen to
# Sanguine-on-India, which DOES go through that clamp); reachable on the
# desktop, where preset choice and the drift dial are two QA levers with no
# cross-check between them. See the doc for the full account and the
# candidate fixes, none of them applied here.
run composition \
  c++ -std=c++17 -Isrc -Itests -o "$OUT/composition" tests/composition_test.cpp

# WHICH sheet each of those pages is -- and, since 2026-08-24, each system
# screen too. A seed that folds to 0 reads as "nothing published" and silently
# restores the per-launch sheet; a screen seed that collides with a page seed
# prints a menu on a leaf of the open book; and the FNV-1a behind a screen's key
# has two copies that cannot share a header (the firmware is not linked against
# this repo on device), so this reads the firmware's copy as text where a
# sibling checkout exists. Run from the repo root, like pad_palette above.
run sheet_identity \
  c++ -std=c++17 -Isrc -o "$OUT/sheet_identity" tests/sheet_identity_test.cpp

# THE ZEN READING GOAL (owner 2026-09-24): the last-minute decay window, the
# session that zen starting restarts, the stall cap, the one predicate that
# says whether a moment is reading (zen only), and the picture math. Every
# failure is a page that decays at the wrong time, or never, with nothing logged.
run reading_allowance \
  c++ -std=c++17 -Isrc -o "$OUT/reading_allowance" tests/reading_allowance_test.cpp

# THE MAIN THREAD'S SLEEPS PUMP PRESENTS (src/SimulatorIdle.h, 2026-10-03):
# the firmware's loop() slept 50 ms per idle pass on the thread SDL presents
# from (20 ms since 2026-11-27, HalPowerManager.h kHostIdleSliceMs), which
# capped every animation (trail, beam, the zen goal's breath) at
# ~13 fps. delay() now pumps presentIfNeeded about once a millisecond while
# it waits -- on the main thread only, never nested, full sleep length kept.
# Each of those is a silent failure (no log, no crash; just 13 fps, or SDL
# touched from the render task), hence the test.
run simulator_idle \
  c++ -std=c++17 -Isrc -o "$OUT/simulator_idle" tests/simulator_idle_test.cpp

# THE READING SPEEDRUN (spike, 2026-09-24): splits, gold splits, the run
# delta, flip-throughs that must not set a best, a menu that pauses rather
# than ends, a new book that is a new run. docs/speedrun-spike.md.
run speedrun \
  c++ -std=c++17 -Isrc -o "$OUT/speedrun" tests/speedrun_test.cpp

# SPEED READ (RSVP, spike 2026-09-25): the ORP table against its cited source
# (OpenSpritz), the duration multipliers, words and paragraph ends from a
# capture, the pivot from column ink, the reader's clock/turn/pause/back -- and
# the read-aloud channel's FAN-OUT, whose failure is silent: a peeker that
# drained the channel would take pages from read-aloud. docs/speed-read-rsvp-2026-09-25.md.
run speed_read \
  c++ -std=c++17 -Isrc -o "$OUT/speed_read" tests/speed_read_test.cpp

# WHEN THE GLASS IS RE-READ -- the decision behind every trail and sweep. It
# was gated on the page's sequence number alone, so two presents of one page
# with a different composition (the overlay laying the pad out, a keyboard, a
# zen toggle) kept the FIRST -- and the first present of a session composes a
# black glass, so the first page turn swept the new page in over black (S-035,
# the untraced half). The seq-only gate fails the second case here.
run glass_capture \
  c++ -std=c++17 -Isrc -Itests -o "$OUT/glass_capture" tests/glass_capture_test.cpp

# WHICH LAYER OF THE TRAIL A DEPOSIT GOES INTO, AND THE COLOR EACH LAYER IS
# DRAWN (R-38, owner ruling 2026-11-27 "Fix it"). One accumulator recolored by
# the NEWEST deposit's age turned every older ghost back from the tail tint to
# the ink on each new deposit, about threefold brighter on the shipped mix. Runs
# over EVERY tailed phosphor (P7, P14, P17 and the shipped mix), whose tails
# can be brighter than the ink in a channel, on both blend paths: no deposit
# brighter than its source, no ghost above its own ramp, none brightened by a
# deposit, and the ADD fallback never above the single accumulator's cap. An
# independent review's three defects in the first version fail it.
run trail_layers \
  c++ -std=c++17 -Isrc -Itests -o "$OUT/trail_layers" tests/trail_layers_test.cpp

# THE DIAL TABLE, and the divergence nothing could catch before it. Adding one
# surface effect used to touch nine plumbing sites, three of which were parallel
# lists of the same values kept in sync by hand -- and on 2026-08-23 two of them
# drifted in a single day (the beam at 67 ms against the app's 55, and three of
# the grain's four arguments). This reads the shipped ios/ sources as text and
# fails when what CROSSPOINT_SIM_AS_SHIPPED seeds is not what the app pushes.
# Reads from the repo root, same as pad_palette and panel_palette above.
run dial_table \
  c++ -std=c++17 -Isrc -o "$OUT/dial_table" tests/dial_table_test.cpp

# THE FROZEN PAGE. Owner ruling 2026-08-24 took the paper and CRT controls out
# of the app and froze both appearances -- Sanguine on India for light, and for
# dark the four-gun blend from his own screenshot of the mixer. src/FrozenPage.h
# states only the INPUTS and derives every tone from the pure models, which is
# the right way round but means nothing in the source says what the page looks
# like: a transposed gun or a wrong weight compiles perfectly, and there is no
# longer any control on the phone that would show it. This is the third party
# that compares the derivation against the numbers he read off the mixer's own
# readout (dark CFD4CC on 171B1B, fade 1095 ms), pins the light page as
# something OTHER than that blend's light rendition -- confusing the two is the
# likeliest way to freeze the wrong thing -- and re-derives the 7:1 contrast of
# both pairs independently of the clamp that chose them. Compiles ios/ directly,
# which works because FrozenPage.h is plain C++ over src/ models.
run frozen_page \
  c++ -std=c++17 -Isrc -Iios -o "$OUT/frozen_page" tests/frozen_page_test.cpp

# THE PICCO'S LIGHT ON THAT PAGE (TODO.md ST-012, src/FrontlitPage.h). Warmth
# tints the paper and re-weights the tube's guns; Brightness deepens the ink and
# drives the beam. Pins the origin (off, and on at the firmware's 60/50, are the
# frozen pair byte for byte), the 7:1 floor at every integer setting recomputed from
# the bytes, the direction of every row, and that Warmth does not move the
# sheet's luminance. Proved able to fail 2026-11-27 against three broken
# models: reversed gun ratio, no luminance renormalization, no neutral exit.
# Since 2026-11-27 also THE TUBE (docs/crt-gamut-plan-2026-11-27.md): each of
# the seven phosphor tubes is its JEDEC page and decay at 60/50, light off is the
# Mixed tube, every tube clears 7:1 over the grid, and the light page ignores
# the tube. Shown failing (21 failures) with the field in place and the model
# not yet following it.
run frontlit_page \
  c++ -std=c++17 -O2 -Isrc -Iios -o "$OUT/frontlit_page" tests/frontlit_page_test.cpp

# ...and the TUBE's plumbing to every host (2026-11-27): the HAL publishes it in
# the Light, the desktop hook and the iOS palette, glow, scanline and sleep-tick
# reads all pass simfrontlight::current() whole, and the desktop clears the
# Mixed tube's amber tail for a tube that has none. A SOURCE GATE: the shim is
# iOS-only. Shown failing (6) against the four files before the Tube (pass a
# copy of the tree as the argument).
run_direct crt_tube_wiring \
  python3 tests/crt_tube_wiring_test.py

# ...and that the light going OFF reaches the iOS page while the firmware
# sleeps (review row R-15, 2026-11-27). The firmware draws the sleep screen,
# then switches the light off, and the three polls that turn the light into a
# page stop for the sleep, so the sleep screen kept the lit paper until the
# wake. A SOURCE GATE on the sleep tick's wiring: the shim compiles only for
# iOS, and the failure shows only on a Picco phone, asleep, with the light away
# from 60/50. Proven to fail against the shim as it stood before the fix (pass
# that file as the argument).
run_direct frontlit_page_sleep \
  python3 tests/frontlit_page_sleep_test.py

# S-001's four remaining reversals. Every failure mode there is a stub quietly
# answering the OPPOSITE of the hardware, which no compile and no screenshot can
# see -- and the panic latch in particular has to be one-shot or the desktop
# reboot loops back into the crash screen forever.
run device_truth \
  c++ -std=c++20 -Isrc -o "$OUT/device_truth" tests/device_truth_test.cpp

# Known-answer vectors for the mbedtls SHA-256 shim. It was a 32-byte XOR fold
# that returned success, and nothing but a published vector can see that: the
# signature, the output length and the determinism are all indistinguishable
# from a real digest. macOS uses CommonCrypto (no extra flag); Linux uses
# OpenSSL, which the sample ini already links for the MD5 path.
# An empty array expands to an unbound-variable error under `set -u` on the
# bash 3.2 that ships with macOS, so the two platforms get two invocations
# rather than one with a maybe-empty flag list.
if [[ "$(uname -s)" == "Linux" ]]; then
  run sha256 \
    c++ -std=c++20 -Isrc -o "$OUT/sha256" tests/sha256_test.cpp -lcrypto
else
  run sha256 \
    c++ -std=c++20 -Isrc -o "$OUT/sha256" tests/sha256_test.cpp
fi

# The one Python test. tools/gen_cmake_sources.py writes the single file that
# tells the iOS build which firmware sources to compile, and it used to be able
# to write an empty one and exit 0. Builds its own throwaway trees, so it needs
# no firmware checkout and never touches the real one.
run_direct gen_cmake_sources \
  python3 tests/gen_cmake_sources_test.py

# THE SEED-FONT GATE'S OWN INSTRUMENT. tools/validate_seed_fonts.py is what
# refuses a .cpfont tree whose files do not render the size their filenames
# claim (B-039: InknutJunicode's L slot shipped at half size on 2026-08-26 and
# loaded with no error anywhere -- crosspoint-reader/docs/inknut-l-slot-2026-08-26.md).
# It runs at iOS configure time and again in ios/testflight.sh, on
# build/seedfonts, which is GITIGNORED and different on every machine -- so a
# test over the real tree would prove nothing about anyone else's. This one
# synthesises header-only fixtures in a temp directory and asserts, for each of
# the eight checks, that the planted fault is rejected AND that the same tree
# without it passes. A gate that has quietly become a no-op prints OK and
# everyone downstream believes it; that is not hypothetical here, the deploy's
# device-profile guard passed the broken build it was written for.
run_direct validate_seed_fonts \
  python3 tests/validate_seed_fonts_test.py

# THE COMPRESSED SEED TREE MIRRORS ITS INPUT. The iOS bundler globs the
# compressed copy in the BUILD directory, and tools/compress_seed_fonts.py only
# ever added to it, so a family removed from the seed tree stayed in that copy
# from the previous build: the next deploy either bundled it anyway or was
# refused by the configure gate's unclaimed-family check while the source tree
# looked right (2026-11-29, a TestFlight build stopped on exactly that). This
# synthesises a tree in a temp directory, removes a family, lowers the tier and
# plants a leftover .tmp, and asserts each is gone from the output, that an
# unchanged run still rewrites nothing, and that overlapping trees are never
# pruned. Every removal case fails against the script as it was.
run_direct compress_seed_fonts \
  python3 tests/compress_seed_fonts_test.py

# The two keyboard chips must take their colours from one definition. Source
# level on purpose -- the real check needs UIKit and a booted simulator, and a
# hardcoded colour is invisible to every other test here.
run_direct chip_tint_source \
  python3 tests/chip_tint_source_test.py

# WHERE EACH POLARITY'S TONES COME FROM (owner P1 2026-08-23, "ink is not being
# picked up"). Two tests, because the bug had two halves and neither could see
# the other: the C++ one drives the shipped decision functions and compares
# BYTES for both appearances across load, switch and both editor orders, while
# the Python one pins that the light-mode ink picker and the dark-mode gun mixer
# still write only their own polarity's fields. chip_tint_source above passed
# through this entire bug -- it asserts a delegation chain and never a tone.
run panel_source \
  c++ -std=c++17 -Isrc -Iios -o "$OUT/panel_source" tests/panel_source_test.cpp

run_direct panel_source_owners \
  python3 tests/panel_source_test.py

# THE KEYBOARD CHIP IN ZEN (audit finding 5, owner ruling 2026-09-02). Zen hid
# the whole pad and the keyboard chip with it, and the chip is the ONLY way to
# raise a keyboard on an iPhone -- every field opens suppressed -- so a field
# opened in zen was daisywheel-only. The fix is two sites in
# ios/CrossPointIOSShim.cpp that cannot be host-compiled: paintPad's zen branch
# must paint the chip before it returns, and the zen deliberate-tap path must
# hit-test the chip BEFORE it resolves a gesture. Both regress silently, so this
# pins them at the source level; hostkbd::chipLive (host_keyboard above) is the
# one-input decision they implement.
run_direct zen_keyboard_chip \
  python3 tests/zen_keyboard_chip_test.py

# THE READING LEDGER (docs/reading-experiments.md). Three tests for one feature,
# because it has three independent silent failure modes and no visible ones --
# nothing renders differently when any of this is wrong, and the cost of a
# mistake is a conclusion about which font to read in that was never true.
#
# reading_log covers the MODEL: the config id (a collision merges two arms into
# one, a spurious change shatters a comparison into singletons -- and both look
# like data), the JSON escaping (a quote in an SD card font family name makes a
# line no parser accepts, and the loss looks exactly like "he did not read much
# with that font"), the retention bound, and the append/rotate round trip. It
# also reads the FIRMWARE's copy of the mirrored POD as text where a sibling
# checkout exists, since the two cannot share a header and a field reordered on
# one side would compile cleanly on both. It prints the measured cost of one
# appended line beside the 30-130 ms a page turn already costs.
run reading_log \
  c++ -std=c++17 -Isrc -o "$OUT/reading_log" tests/reading_log_test.cpp

# reading_arm covers PHASE 2's assignment, which nothing calls yet. Tested
# early on purpose: an assignment that is not balanced, not deterministic, or
# not re-derivable from the seed in the log produces a clean-looking dataset and
# a wrong answer, and by the time there is enough data to notice, the data is
# what there is. The properties asserted there ARE the design.
run reading_arm \
  c++ -std=c++17 -Isrc -o "$OUT/reading_arm" tests/reading_arm_test.cpp

# reading_report covers the OUTCOME COMPUTATION, which lives offline in
# tools/reading_report.py because an outcome definition baked into the device is
# one that cannot be revised. Its central case is the one that would otherwise
# be found by believing a result: a log where the BOOKS differ enormously and
# the arms do not differ at all must not produce a significant arm effect.
run_direct reading_report \
  python3 tests/reading_report_test.py

# build_identity needs the firmware's include set. Skip rather than fail when
# there is no firmware checkout to point at -- that is a missing precondition,
# not a broken test, and reporting it as FAIL would train people to ignore reds.
if FW_FLAGS=$(python3 tools/fw_include_flags.py 2>/dev/null) && [[ -n "$FW_FLAGS" ]]; then
  # shellcheck disable=SC2086
  run build_identity \
    c++ -std=c++17 -DSIMULATOR -DSIMULATOR_DEVICE_X3 -DCROSSPOINT_RENDER_SCALE=2 -Isrc $FW_FLAGS \
        -o "$OUT/build_identity" tests/build_identity_test.cpp src/SimulatorBuildIdentity.cpp

  # The host WebSocket server, driven over loopback: a message fragmented
  # across frames arrives whole, and a frame that pauses 6 s mid-way is not
  # cut off (S-038, the owner's "uploads fail with partial data transfers").
  # Rides this guard because the shim logs through the firmware's Logging.h.
  # Takes ~7 s: the pause is the point.
  # shellcheck disable=SC2086
  run ws_fragment \
    c++ -std=c++20 -DSIMULATOR -Isrc $FW_FLAGS \
        -o "$OUT/ws_fragment" tests/ws_fragment_test.cpp src/WebSocketsServer.cpp

  # Update Library's compare logic (firmware src/network/LibrarySyncPlan.h).
  # Pure header, but it lives in the firmware repo, so it rides the same
  # include-set guard as build_identity. Every wrong verdict is silent on
  # device: a skipped update, a book re-downloaded forever, or a manifest
  # filename escaping /books/.
  # shellcheck disable=SC2086
  run library_sync_plan \
    c++ -std=c++17 -Isrc $FW_FLAGS \
        -o "$OUT/library_sync_plan" tests/library_sync_plan_test.cpp

  # The CPZ1 container the HAL's file layer opens transparently. Rides the same
  # guard because it decodes with the firmware's miniz (InflateStream), and it
  # compiles those two TUs rather than stubbing them: a stub would prove the
  # container's arithmetic and nothing about the decoder the app actually runs.
  # -Wno-deprecated silences clang's note about compiling miniz_impl.c in C++
  # mode, which is how every other build here compiles it too.
  FW_DIR=$(printf '%s\n' $FW_FLAGS | sed -n 's|^-I\(.*\)/lib/miniz/src$|\1|p' | head -n 1)
  if [[ -n "$FW_DIR" ]]; then
    # shellcheck disable=SC2086
    run cpz_container \
      c++ -std=c++17 -Wno-deprecated -Isrc -DCPZ_REPO_ROOT="\"$REPO\"" $FW_FLAGS \
          -o "$OUT/cpz_container" tests/cpz_container_test.cpp \
          "$FW_DIR/lib/miniz/src/InflateStream.cpp" \
          "$FW_DIR/lib/Memory/BuildScratch.cpp" \
          "$FW_DIR/lib/miniz/src/miniz_impl.c"
  else
    printf '%-22s %s\n' "cpz_container" "SKIP (no firmware miniz include dir)"
    skipped=$((skipped + 1))
  fi
else
  printf '%-22s %s\n' "build_identity" "SKIP (no firmware include set; run a pio build first)"
  printf '%-22s %s\n' "library_sync_plan" "SKIP (no firmware include set; run a pio build first)"
  printf '%-22s %s\n' "cpz_container" "SKIP (no firmware include set; run a pio build first)"
  skipped=$((skipped + 3))
fi

# The ten end-to-end shell tests. Each needs a firmware CHECKOUT (not just
# the include set the block above wants) with a desktop binary already built
# and, for three of them, a card that has been run once so
# fs_/.crosspoint/settings.json exists -- see each script's own header for
# which binary path and which files it looks for. run_shell_skip reports
# their own SKIP rather than turning a missing precondition into a FAIL.
FW_CHECKOUT="${CROSSPOINT_FIRMWARE_DIR:-$HOME/src/crosspoint-reader}"

run_shell_skip test_sleep_wake tests/test_sleep_wake.sh "$FW_CHECKOUT"
# Same shape as test_sleep_wake, with the app's return to the foreground as
# the wake instead of a tap -- what a phone's reactivation is (S-037).
run_shell_skip test_foreground_wake tests/test_foreground_wake.sh "$FW_CHECKOUT"
# Same shape again, with a QUEUED POWER tap as the wake: the HAL half of the
# zen wake (S-039) -- a finger on a sleeping zen glass queues POWER through
# HalGPIO::queueButtonTap, and the sleep loop's queued-tap wake edge, which no
# test covered, is what turns it into a reboot. QTAP:POWER drives that exact
# API from the desktop.
run_shell_skip test_queued_tap_wake tests/test_queued_tap_wake.sh "$FW_CHECKOUT"
run_shell_skip test_text_entry tests/test_text_entry.sh "$FW_CHECKOUT"
run_shell_skip test_read_aloud_capture tests/test_read_aloud_capture.sh "$FW_CHECKOUT"
# SPEED READ live (2026-09-25): turned on mid-page through the settings.json
# watcher it must start on the page already shown (a firmware re-render,
# HalDisplay.cpp requestFirmwareRender -- before it the run showed NOTHING
# until the next page turn, measured), and SRTAP -- the call the iOS tap makes
# -- must pause without a word advancing and resume on the held word's
# successor. One launch, ~15 s, generated book on a scratch card. SKIPs on a
# binary built before the re-render existed.
run_shell_skip test_speed_read_live tests/test_speed_read_live.sh "$FW_CHECKOUT"
# A note repaints while a HOST keyboard types (the split-screen editor's
# panel-hidden path drains consumeTypedText above its repaint guard). Also the
# test that was blamed on a firmware keyboard gate on 2026-09-11 when what had
# moved was the save log line it greps -- read the code, not the log.
run_shell_skip test_note_editor_repaint tests/test_note_editor_repaint.sh "$FW_CHECKOUT"
# Three firmware list-navigation fixes from the 2026-09-02 UX audit (F3 the
# Wi-Fi side pair, F6 the eaten Confirm after View, F7 the lost row after
# Edit), each a whole-activity behavior with no pure unit -- pinned by the
# real firmware's `[ACT]` log under a scripted run on a scratch card. Three
# launches, ~1 min; the F6 arm was measured to FAIL on the pre-fix tree.
run_shell_skip test_manage_files_and_wifi_nav tests/test_manage_files_and_wifi_nav.sh "$FW_CHECKOUT"
run_shell_skip test_web_server_hardening tests/test_web_server_hardening.sh "$FW_CHECKOUT"
# Uploading with no web page (owner 2026-11-27, "make it possible for blink to
# upload a file no matter what bugs happen in file transfer screen"): the File
# Manager's script did not parse for months (firmware B-080) and every upload
# through the page was silently dead. Pins `curl -T` (WebDAV PUT, into a folder,
# into a MKCOL'd one, over an existing file) and `curl -F` (POST /upload, folder
# as a form field and in the query), md5-checked on the card, plus the
# no-script form at GET /upload. The Picco binary, its own scratch card, port
# CROSSPOINT_BLINK_TEST_PORT (default 18480/18481); ~20 s. The commands are the
# firmware's docs/upload-from-blink.md with only the host and port changed.
# Since the 2026-11-27 review passes it also pins: a name with '+' or '%' lands
# under its own name (R-03, this repo's HTTP shim decoded the path twice); a
# POST with no file is refused and writes nothing (R-02); 250-character names
# upload and 256 is refused by name (R-11); a refused curl -T says why (R-12);
# and a page upload gone silent stops holding its name against curl (R-01,
# with a 5 s stall window through CROSSPOINT_SIM_WS_STALL_MS); and a card that
# stops taking writes partway through a curl -F leaves no partial file, so the
# retry is not refused as "File already exists" (the simulator runs under a
# 6 MiB file-size limit for this). Each of those was run against a binary from
# before its fix and FAILED there.
# It SKIPs only for what is missing BEFORE launch (no binary, no curl or
# python3, the port already answering). A simulator that was launched and
# never served is a FAIL: that used to SKIP and leave this suite green with
# every upload path dead (R-09).
run_shell_skip test_blink_upload tests/test_blink_upload.sh "$FW_CHECKOUT"

# The Picco's Settings list has Reader Font Size as its second row, and picking
# a size there is stored (R-20). Proved able to fail 2026-12-02 against a
# firmware whose list no longer admits the row. About 1 min.
run_shell_skip test_picco_font_size_row tests/test_picco_font_size_row.sh "$FW_CHECKOUT"

echo
if [[ $fail -eq 0 ]]; then
  echo "$pass passed, $skipped skipped"
  exit 0
fi
echo "$pass passed, $fail FAILED, $skipped skipped"
printf '  %s\n' "${failed_names[@]}"
exit 1
