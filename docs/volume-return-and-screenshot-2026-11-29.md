# Stray rocker press on return, and the screenshot combo (2026-11-29)

Two owner reports from the same day, taken at face value:

- *"returning to the app triggers stray up or down button"*
- *"screenshot with button is triggering volume up"*

Both go through the volume adapter, `ios/CrossPointVolumeButtons.mm`. On the
Picco app the default Volume Up and Volume Down rows press the rocker's
upper and lower ends (`gesturebind::buttonFor`, `Device::Picco`), so any
false volume press shows up as an "up or down button".

Surveyed at simulator `30c79ec2` and firmware `4b019d933`. No device log was
available, so the cause of the first report is **inferred**, not observed.

## 1. Return to the app

**What the code did (verified).** `perFrame` disarms whenever the app is not
active and re-arms on return. `arm()` activates an Ambient session
(`takeAudioSession`), adds the KVO observer, then `baseline()` reads
`AVAudioSession.outputVolume` and makes that the previous level. Every later
KVO level was judged against that previous level. Nothing told a level that
arrived just after activation apart from a press.

**Inferred mechanism.** `outputVolume` read straight after `setActive:YES` can
still be the value from before activation (the ringer's route, or the last
session's). The true level then arrives by KVO a moment later. Judged against
the stale baseline, that arrival is a press nobody made.

**Fix.** A settle window, `volumepage::kSettleMs` = 600 ms, opens at `arm()` and
again at `CrossPointVolumeButtons_resetForReboot`. A foreground return wakes a
sleeping firmware through that reboot. Inside the window every KVO level is
logged as `settling: level X absorbed, not a press` and is never judged. When
the window closes, `baseline("settled")` reads the level again.

**Cost.** A real press in the first 0.6 s after returning is dropped.

**What a device log will show.**
- `settling: ... absorbed` lines on a return mean this was the cause, and the
  window caught it.
- A stray press after `settled` means it was not. Per the global rule, the
  next step is then more instrumentation, not another patch.

## 2. Screenshot combo

iPhone screenshot = side button + Volume Up.
- iOS gives an app no side-button event.
- The volume rise reaches KVO first.
- `UIApplicationUserDidTakeScreenshotNotification` arrives after the capture.

**Owner's pick** (2026-11-29, of two options):
- Volume Up waits `kScreenshotHoldMs` = 300 ms. It is dropped if a screenshot
  notice arrives inside the window, or up to `kScreenshotLeadMs` = 300 ms before
  the press.
- Volume Down stays instant.

**Option not taken:** fire at once, then undo with the opposite row. It flickers
the page. The screenshot can catch the turned page. It only undoes correctly
when the two rows are bound to opposite actions.

**Implementation.**
- The rule is `volumepage::judgeHeldUp` / `heldForScreenshot` in
  `ios/VolumePageTurn.h`.
- The adapter holds the press (`g_upHeld`) and judges it every frame (`stepHeldUp`).
- A second press fires any held Up first, so order is kept.
- Disarm and reboot drop a held Up.

**Not measured:** the real gap between the KVO press and the notice on an
iPhone Air. The adapter logs it both ways:
- `screenshot, N ms after the last Volume Up`
- `dropped, a screenshot came N ms after it`

Retune the 300 ms from those lines. If the notice comes later than 300 ms, the
bug remains, and the log will say so.

## Tests

`tests/volume_page_turn_test.cpp`:
- `testSettle` covers the window bounds. It also checks the source: `drain()`
  absorbs levels before judging, `arm()` opens the window, and the window ends
  in a re-baseline.
- `testScreenshotHold` covers the truth table: wait, fire, drop inside the
  window, drop on a notice just before the press, and an older notice not
  eating a later press. It also checks the wiring.
- Both sets fail against `30c79ec2`'s adapter (7 failures, run 2026-11-29).

Device feel: UNCONFIRMED.

## Adversarial review, 2026-11-29

A read-only review of this change and the same-day font cut ran before the
build.

**Fixed: one finding** (firmware). `buildFontFamilySetting` in
`src/SettingsList.h` listed every registry family. The cut families still
reached the web settings page's Font Family row, which never called
`readingfonts::offeredForReading`. It now filters through that predicate.

**Accepted, documented above:**
- The 300 ms window has no device measurement behind it.
- A real Up press within 300 ms *after* a screenshot is dropped (the lead
  window).

**Checked and found clean:**
- **Held-Up state.** No lost, doubled or post-disarm fire. `disarm` and
  `resetForReboot` clear it, and a held Up fires before a following press.
- **Settle early return.** No Up can be held during it, and the re-baseline
  re-arms the restore echo.
- **Arithmetic.** The `uint64_t` math on the one `SDL_GetTicks` clock cannot
  wrap.
- **Screenshot observer.** It is registered once on the main queue and
  captures only globals.
- **`testflight.sh` merge block.** It is safe under `set -u`. The real awk
  against the real yaml gives the four families. The stale private family in
  the merged tree is removed and then re-copied. The `rm -rf` guard is sound.
- **Downstream gates.** The CMake unclaimed-bundle gate and
  `validate_seed_fonts.py` accept the merged tree.
- **Built-in font.** Nothing requires the SD LibreFranklin family; the built-in
  face stays the fallback.
