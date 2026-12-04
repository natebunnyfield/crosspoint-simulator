#pragma once

#include <cstdint>

// WHAT EVERY GESTURE DOES -- the whole rule, in one pure header.
//
// Owner ruling, 2026-08-28 (T-025), verbatim: *"if above and below the paper is
// blank, it should pass through to global configuration. if they are defined,
// they take precedence. there is no 'on the paper', it's just normal
// configuration."*
//
// THE SET, ruled the same day after two rounds. The first shipped only the
// fourteen gestures that happened to be wired; the owner asked for every
// gesture the surface can express; and he then TRIMMED that back to the ones
// worth having on a phone held one-handed:
//
//   Tap (single only)  1 finger, 2 fingers                     2
//   Swipe              1 and 2 fingers x up/down/left/right    8
//   Long press         1 finger, 2 fingers                     2
//   Pinch              in, out                                 2
//   Shake              --                                      1
//   Volume rocker      up, down                                2
//   Tilt               left, right, forward, back              4
//                                                             ---
//                                                              21
//
// REVISED 2026-09-06, owner ruling: *"make volume up and down an assignable
// setting like all other gestures. drop two finger rotate gestures. add rotate
// and tilt etc gestures."* Three changes, and the third was narrowed by a
// follow-up question to the FOUR TILTS alone -- a device-level rotation and a
// face-down gesture were both offered and declined, so do not read "add rotate"
// as an outstanding item. Two-finger rotation is gone with its recognizer.
//
// THE VOLUME ROCKER STOPPED BEING A FEATURE AND BECAME TWO ROWS. It shipped
// 2026-09-05 as a pair of bespoke Settings switches -- volumeButtonsTurnPages
// (arm it) and volumeButtonsFlipped (reverse it) -- wired straight to a front-
// rocker page turn. Both are retired, and NOTHING IS LOST: "off" is binding
// both rows to Nothing, which is their default, and "flipped" is assigning
// them the other way round. What is GAINED is that the rocker can now reach
// any action the other gestures can, which is what the ruling asked for.
// ios/VolumePageTurn.h still owns the mechanism -- the KVO, the direction, the
// level restore -- and only the routing moved here.
//
// WHAT THE TRIM DELIBERATELY LEAVES OUT, so nobody re-adds it as an oversight:
//
//   * NO DOUBLE OR TRIPLE TAPS. This is the one omission with a mechanical
//     consequence worth stating: a double-tap recognizer makes every SINGLE tap
//     wait for it to fail -- about 300 ms -- because until the double-tap
//     window closes a tap cannot know it is single. With no multi-tap in the
//     set, nothing delays the page turn and no recognizer needs a failure
//     requirement. That is why there is no conditional-installation machinery
//     in ios/CrossPointZenRecognizers.mm: there is nothing to disambiguate.
//   * NO 3, 4 OR 5-FINGER GESTURES.
//   * NO SCREEN-EDGE PANS. iOS owns the left edge (the system back swipe), the
//     bottom (the home indicator) and the top (Notification Center); only the
//     right is reliably free, and one edge is not worth a family.
//
// **TWO GESTURES THAT WORKED BEFORE THIS ARE GONE, and that is the ruling, not
// a regression.** The 3-FINGER TAP (toggled zen) and the 4-FINGER TAP (power)
// were removed with the finger counts that carried them; the owner was shown
// that exact consequence and chose it. Power was pad-only for the nine days
// that followed; on 2026-09-06 the owner gave it the HOLD ABOVE THE PAPER
// ("above paper hold to power toggle"), which is now its single default home.
// tests/gesture_bindings_test.cpp names both removals, and pins power to
// exactly one row so it cannot drift back onto a second.
//
// SO THE MODEL IS LAYERED, NOT THREE PARALLEL ZONES.
//
//   1. GESTURES (global)   the base. All 21, and this is what happens anywhere
//                          on screen unless a zone overrides it.
//   2. ABOVE THE PAPER     the six SINGLE-FINGER gestures (tap, four swipes,
//                          the hold), defaulting to INHERIT (blank).
//   3. BELOW THE PAPER     the same six, the same default.
//   4. THE LEFT MARGIN     the same six again, the same default. Added
//                          2026-09-21, owner: *"add ios app setting entire
//                          left margin (top to bottom) as a separate zone for
//                          tapping (full configuration)."*
//
// THE LEFT MARGIN OVERLAPS THE OTHER TWO, AND IT YIELDS. Owner 2026-09-21,
// shown both readings with what each costs: *"carve the corner out -- Above
// wins there."* So the margin is the left strip BETWEEN the two bands, notched
// at both ends, and `zoneFor()` asks the Y question first.
//
// The argument for the other reading is recorded because it is not silly and
// will be made again: "entire left margin (top to bottom)" describes an
// uninterrupted strip, and the stated use for a zone override is switching a
// gesture OFF where a thumb sets it off by accident -- a suppression with two
// holes at the corners does not fully suppress. That cost is real and is the
// price of this ruling.
//
// What it buys is that NOTHING at shipped defaults moves. The top-left corner
// stays AbovePaper, where the hold ships bound to Power and is the one row
// that fires OUTSIDE zen; under the other reading that corner would have
// inherited the global Hold and the gesture would have been lost there.
//
// THE PRICE OF THAT, stated rather than discovered later: the top-left corner
// -- roughly 34 x 68 pt on a phone -- used to be AbovePaper, where the hold
// ships bound to Power and fires OUTSIDE zen. It is LeftMargin now, so a hold
// there takes the (blank) LeftMargin row and inherits the global Hold: in zen
// it SELECTS instead of powering off, and out of zen it does nothing at all.
// THAT IS THE WHOLE CHANGE at the shipped defaults -- the tap and the four
// swipes inherit the same actions in either zone, and the bottom-left corner
// was already inheriting them from Below, so nothing else moves. Power is
// unchanged across the rest of the band above the paper.
// That is a behavior change on a shipped default, and it is the owner's to
// reverse: pointing Left Margin -> Hold at Power restores the action in the
// corner (though not the outside-zen gate, which firesOutsideZen() keys on
// Gesture::HoldAbove alone).
//
// **THERE IS NO "ON THE PAPER".** The paper is simply where nothing overrides,
// so the global binding applies -- there is no concept, no row, no key and no
// branch for it anywhere. An earlier shape of this header hardcoded the paper's
// behavior as a fixed third case; that was wrong and is gone.
//
// MULTI-FINGER HAS NO ZONE OVERRIDE, by ruling: a two-finger tap is the same
// gesture wherever it lands. Neither do the seven MOTION rows -- the shake, the
// two volume buttons and the four tilts -- none of which has a landing point at
// all. 21 global rows + 17 zone rows = 38 (11 zone rows until 2026-09-21, when
// the left margin added its six).
//
// ELEVEN, NOT TWELVE: there is no "Swipe Down above the paper" row (owner
// ruling 2026-09-02, "drop the Above/Below swipe rows that cannot fire"). A
// swipe is zoned where UIKit RECOGNIZES it, ~50 pt of travel past the landing
// point, and the band above the paper is 68 pt tall on a phone with iOS
// owning its top edge -- so a downward swipe that starts in it has crossed
// into the paper before it is a swipe at all. The row offered a binding that
// could not be performed. Its mirror, "Swipe Up below the paper", STAYS: the
// band below the paper is at least twice the top band (136 pt on the phone,
// the pad band when the pad is up), so an upward swipe started in its lower
// half recognizes inside it. One row was dropped on measurement, not two on
// symmetry. A missing override row is not a special case anywhere: zoneGesture
// answers Count and the global binding applies, exactly as it does for the
// paper itself.
//
// BLANK AND "NOTHING" ARE DIFFERENT VALUES, and this is the part most likely to
// be got wrong:
//
//   Inherit   fall through to the global binding. The DEFAULT for every zone
//             row, and the only reason the shipped defaults reproduce what the
//             app already did.
//   Nothing   an EXPLICIT override meaning "do nothing in this zone", which is
//             how a gesture is disabled in one region while it keeps working
//             everywhere else. A real use: the owner has twice reported
//             gestures firing accidentally, and the margins are where that
//             happens.
//
// The global group has no Inherit -- there is nothing to inherit from -- so its
// rows offer the actions plus Nothing.
//
// THE RULES THE OWNER SET, and the ones he set are the only ones here:
//
//  * A GESTURE MAY BE BOUND TO NOTHING, including every gesture at once. There
//    is no guard anywhere in this file and none is wanted.
//  * TWO GESTURES MAY SHARE ONE ACTION. No conflict detection, no moving, no
//    refusal. Each gesture independently resolves its own action and nothing
//    here needs to know what any other gesture holds.
//  * THE ZEN ACTIONS ARE ORDINARY BINDINGS (owner 2026-08-28: *"zen is
//    toggleable in settings. drop this concern."*). Zen has its own switch in
//    Settings.app, so nothing about it is special-cased, protected or warned
//    about here.
//  * ZEN SCOPE IS A PROPERTY OF THE GESTURE (AND, for a single-finger one, ITS
//    ZONE), and never of the action bound to it: you configure WHAT a gesture
//    does, never WHEN it does it. TWO rows fire outside zen: the one-finger
//    hold ABOVE the paper, and the SHAKE (added 2026-08-29, owner: "making
//    shake gesture work in single-finger mode" -- his own term for not-zen).
//    It was one case from 2026-08-28 (when the trim took the three-finger tap)
//    until this. Note the GATE for the hold is the zone's even when the ACTION
//    came from the global layer: a hold above the paper set to Inherit still
//    fires out of zen, doing whatever the global Hold says. The shake has no
//    zone -- it is always-on outright, in both `firesOutsideZen(Gesture)` and
//    the recognizer file's first-responder assertion.
//
// WHY THIS IS A HEADER AND NOT AN IF-LADDER IN THE RECOGNIZERS. Every way it
// can be wrong is SILENT on a device, and none of them can be driven off-device
// at all -- UIKit recognizers live above SDL, where no input script and no
// simctl can synthesize a touch. A gesture that stops firing reads as the phone
// not delivering it; a gesture that fires the WRONG button reads as the reader
// misbehaving; a binding lost across an update reads as a setting that never
// saved. So the rule is pure, clock-free, free of SDL and UIKit types, and
// truth-tabled in tests/gesture_bindings_test.cpp. Same reason as
// ios/ZenHoldRouting.h beside it, src/HostKeyboardState.h and src/PanelSource.h.
namespace gesturebind {

// WHAT A GESTURE CAN BE POINTED AT.
//
// The vocabulary is the FIRMWARE'S BUTTONS -- the owner was explicit that this
// is the right vocabulary -- plus Nothing, plus the host actions that have no
// button at all. Two of those are here because the shipped defaults have to
// reproduce today's behavior exactly: today's hold above the paper toggles zen
// and today's shake steps the font family, neither expressible as a button
// press, so without them no default could state what the app already does.
// Inherit is the eleventh and belongs only to a zone row.
//
// FontFamilyStepBack (12th, appended 2026-08-29) is the odd one out: it is
// OFFERED so a gesture CAN be pointed at "previous font", but nothing ships
// bound to it and it is not fully wired -- see the case in
// ios/CrossPointZenRecognizers.mm's performGestureAction for what is missing
// and why (the firmware's own host channel has no direction to give it).
//
// OpenActionMenu (13th, appended 2026-09-01, T-027) opens Manage Files' per-
// item action menu, today reachable on a device only by held Confirm (~1000
// ms) -- FileManagerActivity.cpp's CONFIRM_HOLD_MS, untouched by the
// 2026-09-01 hold-for-action ruling in docs/hold-gestures.md. Fully wired,
// unlike FontFamilyStepBack above: performGestureAction() dispatches it to
// HalGPIO::injectOpenActionMenu() and FileManagerActivity polls the matching
// consume every loop() -- see crosspoint-reader's src/OpenActionMenuChannel.h
// contract note there. OFFERED with NO DEFAULT BINDING (every row's default
// is unchanged by this addition): the owner picks which gesture, if any, he
// wants it on. It is also SCREEN-SCOPED where nothing else in this table is
// -- the channel is polled only in FileManagerActivity, so a gesture bound to
// it fires as a no-op everywhere else. That is not a bug in this file; see
// the channel contract and CrossPointZenRecognizers.mm's dispatch log for how
// that is made diagnosable rather than silent.
//
// STORED AS AN INTEGER in NSUserDefaults, so this list APPENDS and never
// inserts or re-points: changing what a number means silently changes what a
// saved choice selects. The display ORDER in Root.plist is independent of the
// integer, which is what lets the rows be grouped and sorted freely. Inherit is
// 11 rather than 0 for exactly that reason -- it arrived after the other ten.
//
// UNSET IS 0, AND THAT IS LOAD-BEARING -- for the packaging fault, not for the
// ordinary untouched key. `-integerForKey:` searches the REGISTRATION domain as
// well as the persistent one, and CrossPointPrefs.mm builds that domain out of
// Root.plist's own DefaultValues, so an untouched row normally answers with its
// shipped value rather than with 0. What answers 0 is a store with no
// registration domain at all: an unreadable `Settings.bundle`, which is a real
// packaging fault with its own branch in `ensureDefaults()`. If 0 meant Nothing,
// that fault would disable EVERY GESTURE IN THE APP, silently. It means "use
// this row's built-in default" instead, so the worst a lost store can do is
// render the app exactly as it shipped.
//
// The corollary matters for diagnostics and is easy to get wrong: the VALUE
// cannot tell you whether the owner set a binding, because the shipped default
// and a deliberate choice of the same action are the same integer. Ask
// `CrossPointPrefs_gestureBindingIsExplicit`, which reads the persistent domain.
enum class Action : int {
  Unset = 0,  // never stored deliberately; resolves to the row's default
  Nothing = 1,
  Back = 2,
  Confirm = 3,
  Left = 4,
  Right = 5,
  Up = 6,
  Down = 7,
  Power = 8,
  ToggleZen = 9,
  FontFamilyStep = 10,
  Inherit = 11,  // zone rows only: fall through to the global binding
  FontFamilyStepBack = 12,  // previous reading font family; appended, not
                             // inserted -- see the comment above this enum
  OpenActionMenu = 13,  // Manage Files' per-item action menu; appended, not
                         // inserted -- see the comment above this enum
  FullRefresh = 14,  // e-ink mode's host-side full refresh (spike
                     // 2026-09-25, src/EinkPanel.h); appended, not inserted
};

// The firmware button indices, mirrored from HalGPIO::BTN_* so this header can
// stay free of the HAL. The recognizer that consumes them static_asserts the
// pair, so a renumbering on either side fails the build rather than pressing
// the wrong key.
constexpr int kNoButton = -1;
constexpr int kBtnBack = 0;
constexpr int kBtnConfirm = 1;
constexpr int kBtnLeft = 2;
constexpr int kBtnRight = 3;
constexpr int kBtnUp = 4;
constexpr int kBtnDown = 5;
constexpr int kBtnPower = 6;

// Which button an action presses, or kNoButton for the four that press none.
constexpr int buttonFor(Action a) {
  switch (a) {
    case Action::Back: return kBtnBack;
    case Action::Confirm: return kBtnConfirm;
    case Action::Left: return kBtnLeft;
    case Action::Right: return kBtnRight;
    case Action::Up: return kBtnUp;
    case Action::Down: return kBtnDown;
    case Action::Power: return kBtnPower;
    default: return kNoButton;
  }
}

// THE PICCO APP (owner 2026-11-27: "add ios app settings for volume and all
// other possible gestures from crosspoint x3; put zen mode in"). One table
// serves both apps; what differs is said here and nowhere else.
//
//   * WHICH KEY AN ACTION PRESSES. The Picco firmware sends logical Right and
//     Left from the rocker (BTN_UP upper, BTN_DOWN lower; PiccoInput.h
//     rockerRoute) and reads nothing from slots 2 and 3, so Right and Left
//     press the rocker, and Up and Down press the X3's side pair on the two
//     host-only slots the app's firmware reads for them (HalGPIO.h
//     BTN_HOST_SIDE_UP / _DOWN) -- font size in a book, a screenful in a list,
//     as on the X3. Back, Confirm and Power are the same indices.
//   * WHICH ROWS ARE OFFERED. Not the six one-finger GLOBAL rows: a one-finger
//     touch on the page is the firmware's own (its decoder fires the same
//     table those rows default to: tap and swipe left Right, swipe right Left,
//     swipe up Back, swipe down Confirm, hold Confirm). So on the Picco that
//     layer is fixed at its defaults, and a zone row left on Inherit does what
//     a touch on the page would.
//   * WHICH ROWS FIRE OUT OF ZEN. The X3's two, plus the volume rocker, which
//     has been the Picco app's rocker in every mode since 2026-11-25 and must
//     stay so until the owner rebinds it (its defaults, Right and Left, press
//     the rocker's upper and lower ends).
//
// Which app is being built is NOT decided here, so this header stays pure:
// ios/GestureDevice.h answers it from BoardConfig.h (gesturebind::kThisDevice).
enum class Device { X3, Picco };

// The Picco app's side-pair slots, mirrored from HalGPIO::BTN_HOST_SIDE_UP /
// _DOWN (static_asserted in CrossPointZenRecognizers.mm, Picco build).
constexpr int kPiccoBtnSideUp = 2;
constexpr int kPiccoBtnSideDown = 3;

constexpr int buttonFor(Action a, Device d) {
  if (d == Device::X3) return buttonFor(a);
  switch (a) {
    case Action::Right: return kBtnUp;    // the rocker's upper end: next
    case Action::Left: return kBtnDown;   // the rocker's lower end: previous
    case Action::Up: return kPiccoBtnSideUp;
    case Action::Down: return kPiccoBtnSideDown;
    default: return buttonFor(a);         // Back, Confirm, Power; or none
  }
}

constexpr const char* actionName(Action a) {
  switch (a) {
    case Action::Unset: return "unset";
    case Action::Nothing: return "nothing";
    case Action::Back: return "back";
    case Action::Confirm: return "confirm";
    case Action::Left: return "left";
    case Action::Right: return "right";
    case Action::Up: return "up";
    case Action::Down: return "down";
    case Action::Power: return "power";
    case Action::ToggleZen: return "toggle zen";
    case Action::FontFamilyStep: return "font family step";
    case Action::Inherit: return "inherit";
    case Action::FontFamilyStepBack: return "font family step back";
    case Action::OpenActionMenu: return "open action menu";
    case Action::FullRefresh: return "full refresh";
  }
  return "?";
}

// Every action a GLOBAL row offers, in the order the rows list them. Unset is
// deliberately absent (a read-time fallback, not a choice) and so is Inherit
// (there is nothing above the global layer to inherit from).
//
// POWER IS STILL OFFERED even though nothing defaults to it any more: the trim
// took the four-finger tap that carried it, and removing the ACTION as well
// would be removing a capability the owner never asked to lose.
//
// FontFamilyStepBack is offered LAST (appended 2026-08-29) for the same
// reason Power stays offered with no default: a gesture may be pointed at it
// even though nothing ships bound to it. Appended at the end of both lists
// rather than beside FontFamilyStep, because the display ORDER here is
// independent of the stored integer and putting a new row anywhere but the
// end is how a hand-edited list drifts from "append only".
//
// OpenActionMenu is offered LAST-of-all (appended 2026-09-01) by the same
// rule: it may be pointed at, nothing defaults to it, and it goes at the end
// of both lists rather than beside anything else.
//
// FullRefresh is offered LAST (appended 2026-09-25, the e-ink mode spike) by
// the same rule. NOTHING DEFAULTS TO IT, the shake included: the shake ships
// bound to ToggleZen and moving that default would change what an existing
// install does on a shake, so the owner binds it himself. It does nothing
// while e-ink mode is off, and logs so.
constexpr Action kGlobalActions[] = {
    Action::Nothing,   Action::Back,  Action::Confirm, Action::Left,
    Action::Right,     Action::Up,    Action::Down,    Action::Power,
    Action::ToggleZen, Action::FontFamilyStep, Action::FontFamilyStepBack,
    Action::OpenActionMenu, Action::FullRefresh,
};
constexpr int kGlobalActionCount =
    static_cast<int>(sizeof(kGlobalActions) / sizeof(kGlobalActions[0]));

// Every action a ZONE row offers: Inherit FIRST, because it is the default and
// the row's resting state, then the same twelve.
constexpr Action kZoneActions[] = {
    Action::Inherit,   Action::Nothing, Action::Back,  Action::Confirm,
    Action::Left,      Action::Right,   Action::Up,    Action::Down,
    Action::Power,     Action::ToggleZen, Action::FontFamilyStep,
    Action::FontFamilyStepBack, Action::OpenActionMenu, Action::FullRefresh,
};
constexpr int kZoneActionCount =
    static_cast<int>(sizeof(kZoneActions) / sizeof(kZoneActions[0]));

// ---------------------------------------------------------------------------
// ZONES
// ---------------------------------------------------------------------------

// Where a single finger landed, relative to the paper.
//
// The boundaries are the geometry the layout already publishes, in device
// pixels, and no new rect was invented for this:
//
//   paperTopPx      g_cardTopPx -- where black ends and paper begins. Published
//                   on every layout pass in BOTH modes, so the question has an
//                   answer on the launch before zen has ever been entered. This
//                   is the SAME boundary the one-finger hold already split on.
//   paperBottomPx   the bottom edge of the paper (g_zenRowTopPx, the old rocker
//                   row's top), also published by layoutPad in both modes.
//   pageLeftPx      the PAGE's left edge (SimulatorOverlay::panelLeftPx(), the
//                   same number g_zenPanel.x is built from and the same one the
//                   pad and the read-aloud painter already anchor to), recorded
//                   on every present in both modes.
//
// THE LEFT BOUNDARY IS THE PAGE'S, NOT THE PAPER'S, and that is deliberate
// rather than a near miss. On the phone the SHEET bleeds to the glass -- the
// pad's field is the page's own paper tone by design (measured 215,233,211
// against 215,233,211), so the paper has no left edge there at all and a
// paper-derived boundary would be 0, i.e. no left-margin zone on the device
// the owner reads on. What the eye and the thumb actually meet on the left is
// the strip of blank paper beside the PAGE, which is what this measures. On
// the tablet the same number sits inside the card's own margin, so the zone
// there is the black surround plus the card's gap -- still "left of the page",
// still one definition.
//
// 2026-10-09: in ZEN on the phone the caller passes the C32 paper's left edge
// instead (owner, "Paper's edge"), because that paper does have one -- one
// circle past the words. zenPageLeftPx() in ios/CrossPointIOSShim.cpp decides.
//
// SUPERSEDED 2026-12-03 on a book page (owner: "make left margin all the space
// to the left of text not just space left of page"): there the caller passes
// the TEXT's left edge, textLeftPx() below, so the strip of page and paper
// beside the words is margin too. Off a book page, and on the turned page's
// landscape, the edges above still apply.
//
// `Neither` is geometrically the paper, and that is all it is: a landing point
// no override covers, so the global binding applies. It is deliberately NOT
// named for the paper, because naming it would invite a behavior to be attached
// to it -- which is exactly the mistake the owner corrected. It doubles as the
// table's marker for a row that is not a zone override at all.
enum class Zone {
  AbovePaper,
  Neither,
  BelowPaper,
  // 2026-09-21. Appended rather than placed in spatial order because nothing
  // persists a Zone (only the ACTION integers and the row KEYS are stored), so
  // the only cost of a position is churn in the tables that walk this enum.
  LeftMargin,
};

// Whole phrases, not adjectives: these go straight into the `[zen]` log lines,
// and "tap neither the paper" is what an adjective produced.
constexpr const char* zoneName(Zone z) {
  return z == Zone::AbovePaper   ? "above the paper"
         : z == Zone::BelowPaper ? "below the paper"
         : z == Zone::LeftMargin ? "in the left margin"
                                 : "in no override zone";
}

// WHERE THE TEXT STARTS, in device px: the page's left edge plus the reader's
// published left inset, scaled from framebuffer px by the presented factor
// (the same mapping the zen paper uses: presented page height over the
// framebuffer's portrait height). `pageLeftPx` itself when there is no book
// page or nothing measured yet, so the degenerate cases below stay what they
// were. A negative inset counts as none: the zone never ends left of the page.
constexpr float textLeftPx(float pageLeftPx, bool onBookPage, int insetLeftFbPx,
                           float fbPortraitH, float presentedH) {
  if (!onBookPage || pageLeftPx <= 0.0f || fbPortraitH <= 0.0f || presentedH <= 0.0f)
    return pageLeftPx;
  const float inset = insetLeftFbPx > 0 ? static_cast<float>(insetLeftFbPx) : 0.0f;
  return pageLeftPx + inset * presentedH / fbPortraitH;
}

// A DEGENERATE BOTTOM EDGE LEAVES ONLY THE TOP BOUNDARY, deliberately. If
// paperBottomPx is not below paperTopPx -- which is what both boundaries read
// before the first layout pass -- there is no below-the-paper zone at all and
// everything from the top boundary down is Neither. A geometry that has not
// been measured yet must not invent a zone out of a zero.
//
// NOTE THIS IS THE PRE-FIRST-PASS CASE ONLY, and not the tablet -- and, since
// 2026-08-29, only half true of the tablet even before the first pass. The
// shim's `zenPaperBottomPx()` falls back to the PANEL's bottom edge when no
// rocker row has been published -- the same fallback the zen painter itself
// uses -- so on the tablet path, which STILL publishes no `g_zenRowTopPx` (it
// has no rocker row below the panel to target; the pad rows sit in the side
// margins), the first present leaves paperBottom at the page's bottom: a
// below-the-paper zone that is real and is measured against the page rather
// than a rocker row. With the shipped defaults nothing follows from it, since
// every Below row is blank and inherits, but it is not "no such zone" and an
// editor relying on that would be wrong.
//
// `g_cardTopPx`, THE TOP BOUNDARY, IS DIFFERENT: `layoutPadTablet` now
// publishes it too (the tablet's own paper-card top, added the same day this
// paragraph was corrected -- see the "AN AREA ABOVE THE PAPER" comment in
// CrossPointIOSShim.cpp), so paperTopPx is no longer pinned at 0 on a tablet
// and the AbovePaper zone -- previously unreachable there, since yPx is never
// negative -- is now real. `HoldAbove`'s "toggle zen" default is the one row
// that fires outside zen, so a hold at the top of an iPad screen can now
// toggle zen where it previously could not. Flagged as a behavior change,
// not decided here.
// A DEGENERATE LEFT EDGE LEAVES NO LEFT-MARGIN ZONE, by the same rule and for
// the same reason: pageLeftPx is 0 before the first present, and a zero must
// not become a zone. It cannot go the other way either -- xPx is never
// negative -- so the `> 0` guard is the whole of it.
//
// THE Y QUESTION IS ASKED FIRST, which is the precedence ruling in one line:
// the two BANDS win their overlap with the left margin, so the margin is the
// left strip BETWEEN them rather than a strip past them. Owner 2026-09-21,
// shown both readings and what each costs: *"carve the corner out -- Above
// wins there."* The strip is therefore notched at both ends, and the price of
// THAT is stated where the gain is: a gesture switched off in the margin still
// fires in its two corners, which is the case a zone override exists for. The
// gain is that NOTHING at shipped defaults moves -- the top-left corner keeps
// `HoldAbove`, whose Power default is the one row that fires outside zen.
constexpr Zone zoneFor(float xPx, float yPx, float pageLeftPx, float paperTopPx,
                       float paperBottomPx) {
  if (yPx < paperTopPx) return Zone::AbovePaper;
  if (paperBottomPx > paperTopPx && yPx >= paperBottomPx)
    return Zone::BelowPaper;
  if (pageLeftPx > 0.0f && xPx < pageLeftPx) return Zone::LeftMargin;
  return Zone::Neither;
}

// THE SIX SINGLE-FINGER GESTURES -- the only ones a zone may override.
//
// It was four before 2026-08-28 (tap, the two horizontal swipes, the hold); the
// two VERTICAL swipes joined them, so the count per zone went 4 -> 6 and the
// zone rows 8 -> 12.
enum class OneFinger {
  Tap,
  SwipeLeft,
  SwipeRight,
  SwipeUp,
  SwipeDown,
  Hold,
  Count,
};

constexpr const char* oneFingerName(OneFinger k) {
  switch (k) {
    case OneFinger::Tap: return "tap";
    case OneFinger::SwipeLeft: return "swipe left";
    case OneFinger::SwipeRight: return "swipe right";
    case OneFinger::SwipeUp: return "swipe up";
    case OneFinger::SwipeDown: return "swipe down";
    case OneFinger::Hold: return "hold";
    case OneFinger::Count: break;
  }
  return "?";
}

// WHICH UIKIT RECOGNIZER CLASS A ROW NEEDS. The recognizer file installs one
// object per (family, fingers, parameter) and this is how it knows which.
enum class Family : int {
  Tap,        // UITapGestureRecognizer, one tap
  Swipe,      // UISwipeGestureRecognizer, one direction each
  LongPress,  // UILongPressGestureRecognizer
  Pinch,      // UIPinchGestureRecognizer -- ONE object serves two rows, and
              // WHICH of the two is decided from the measured scale at firing
              // time, not from a field here: the table would then hold a second
              // copy of a fact only UIKit can answer.
  Shake,      // not a recognizer at all: a UIResponder motion event
  Button,     // the hardware volume rocker. No recognizer either: an
              // AVAudioSession.outputVolume KVO change, direction read off the
              // sign, level restored through a hidden MPVolumeView. See
              // ios/VolumePageTurn.h -- that header still owns the mechanism;
              // what changed 2026-09-06 is only WHERE the press is routed.
  Tilt,       // CoreMotion gravity vector. One object serves all four rows and
              // WHICH fires is decided from the measured axis at firing time,
              // the same way one UIPinchGestureRecognizer serves Pinch and
              // Spread. See ios/TiltGestures.h for the arming rule.
};

// A swipe's direction.
enum class Dir : int { None, Left, Right, Up, Down };

constexpr const char* dirName(Dir d) {
  switch (d) {
    case Dir::Left: return "left";
    case Dir::Right: return "right";
    case Dir::Up: return "up";
    case Dir::Down: return "down";
    case Dir::None: break;
  }
  return "none";
}

// WHICH SETTINGS.APP GROUP A ROW APPEARS IN.
//
// 38 rows in one flat list is a long scroll with no landmarks, so the global
// layer is sub-grouped BY FINGER COUNT -- the one partition a hand can feel,
// and the one that lets every row inside a group drop its "Two-Finger" prefix
// and read as a short verb. Pinch and rotation sit in Two Fingers because that
// is what they are; the shake has a group of its own because it is not a touch.
enum class Group : int {
  OneFinger,
  TwoFingers,
  Device,
  AbovePaper,
  BelowPaper,
  LeftMargin,
  Count,
};

constexpr int kGroupCount = static_cast<int>(Group::Count);

constexpr const char* groupTitle(Group g) {
  switch (g) {
    case Group::OneFinger: return "Gestures — One Finger";
    case Group::TwoFingers: return "Gestures — Two Fingers";
    case Group::Device: return "Gestures — Motion";
    case Group::AbovePaper: return "Above the Paper";
    case Group::BelowPaper: return "Below the Paper";
    case Group::LeftMargin: return "The Left Margin";
    case Group::Count: break;
  }
  return "?";
}

// EVERY CONFIGURABLE ROW.
//
// Ordered exactly as Settings.app lists them, which is what lets the plist
// generator and the positional test walk one sequence rather than two. The
// order is NOT persisted -- a binding is stored under the row's string KEY, and
// the ACTION integers are the only numbers that must never move -- so this
// enum may be re-sorted freely, and was, when the set was re-cut on 2026-08-28.
enum class Gesture : int {
  // ONE FINGER -- the only rows a zone may override.
  TapGlobal,
  SwipeLeftGlobal,
  SwipeRightGlobal,
  SwipeUpGlobal,
  SwipeDownGlobal,
  HoldGlobal,
  // TWO FINGERS -- pinch and rotation ride here; both are two-finger gestures.
  TwoFingerTap,
  TwoFingerSwipeLeft,
  TwoFingerSwipeRight,
  TwoFingerSwipeUp,
  TwoFingerSwipeDown,
  TwoFingerHold,
  Pinch,
  Spread,
  // No RotateClockwise / RotateCounterClockwise -- dropped 2026-09-06, owner
  // ruling "drop two finger rotate gestures". The UIRotationGestureRecognizer
  // went with them, and Family::Rotate with that. A device-level rotation was
  // considered as a replacement in the same ruling and declined; the four
  // tilts below are what was taken instead.
  // THE DEVICE ITSELF -- no touch, no landing point, so no zone override.
  Shake,
  VolumeUp,
  VolumeDown,
  TiltLeft,
  TiltRight,
  TiltForward,
  TiltBack,
  // ABOVE THE PAPER -- overrides, blank by default.
  TapAbove,
  SwipeLeftAbove,
  SwipeRightAbove,
  SwipeUpAbove,
  // No SwipeDownAbove -- dropped 2026-09-02; "ELEVEN, NOT TWELVE" above.
  HoldAbove,
  // BELOW THE PAPER -- overrides, blank by default.
  TapBelow,
  SwipeLeftBelow,
  SwipeRightBelow,
  SwipeUpBelow,
  SwipeDownBelow,
  HoldBelow,
  // THE LEFT MARGIN -- overrides, blank by default. All six, per the owner's
  // "(full configuration)"; see the note beside the rows for the two that are
  // measured as unlikely to recognize inside a phone's 34 pt strip.
  TapLeftMargin,
  SwipeLeftLeftMargin,
  SwipeRightLeftMargin,
  SwipeUpLeftMargin,
  SwipeDownLeftMargin,
  HoldLeftMargin,
  Count,
};

constexpr int kGestureCount = static_cast<int>(Gesture::Count);

// ONE ROW, ONE PLACE -- key, log name, Settings.app title, recognizer shape,
// zone, and the default. The three parallel switch statements this replaced
// drifted within a day of being written, which is the same argument
// src/SimulatorDials.h makes for the surface dials.
struct Row {
  Gesture gesture;
  Family family;
  int fingers;     // 0 for the shake, which has none
  Dir dir;         // a swipe's direction. None elsewhere.
  OneFinger kind;  // the single-finger kind this row configures, or Count
  Zone zone;       // Neither for a global row
  const char* key;    // the NSUserDefaults key AND the Root.plist row's Key
  const char* name;   // what the [zen] log calls it
  const char* title;  // what Settings.app calls it, inside its group
  Action def;
};

constexpr Row kRows[] = {
  // ONE FINGER -- the only rows a zone may override.
    {Gesture::TapGlobal, Family::Tap, 1, Dir::None, OneFinger::Tap, Zone::Neither, "gestureTap", "tap", "Tap", Action::Right},
    {Gesture::SwipeLeftGlobal, Family::Swipe, 1, Dir::Left, OneFinger::SwipeLeft, Zone::Neither, "gestureSwipeLeft", "swipe left", "Swipe Left", Action::Right},
    {Gesture::SwipeRightGlobal, Family::Swipe, 1, Dir::Right, OneFinger::SwipeRight, Zone::Neither, "gestureSwipeRight", "swipe right", "Swipe Right", Action::Left},
    {Gesture::SwipeUpGlobal, Family::Swipe, 1, Dir::Up, OneFinger::SwipeUp, Zone::Neither, "gestureSwipeUp", "swipe up", "Swipe Up", Action::Back},
    {Gesture::SwipeDownGlobal, Family::Swipe, 1, Dir::Down, OneFinger::SwipeDown, Zone::Neither, "gestureSwipeDown", "swipe down", "Swipe Down", Action::Confirm},
    {Gesture::HoldGlobal, Family::LongPress, 1, Dir::None, OneFinger::Hold, Zone::Neither, "gestureHold", "hold", "Hold", Action::Confirm},
  // TWO FINGERS -- pinch and rotation ride here; both are two-finger gestures.
    {Gesture::TwoFingerTap, Family::Tap, 2, Dir::None, OneFinger::Count, Zone::Neither, "gestureTwoFingerTap", "2-finger tap", "Tap", Action::Confirm},
    {Gesture::TwoFingerSwipeLeft, Family::Swipe, 2, Dir::Left, OneFinger::Count, Zone::Neither, "gestureTwoFingerSwipeLeft", "2-finger swipe left", "Swipe Left", Action::Down},
    {Gesture::TwoFingerSwipeRight, Family::Swipe, 2, Dir::Right, OneFinger::Count, Zone::Neither, "gestureTwoFingerSwipeRight", "2-finger swipe right", "Swipe Right", Action::Up},
    {Gesture::TwoFingerSwipeUp, Family::Swipe, 2, Dir::Up, OneFinger::Count, Zone::Neither, "gestureTwoFingerSwipeUp", "2-finger swipe up", "Swipe Up", Action::Back},
    {Gesture::TwoFingerSwipeDown, Family::Swipe, 2, Dir::Down, OneFinger::Count, Zone::Neither, "gestureTwoFingerSwipeDown", "2-finger swipe down", "Swipe Down", Action::Confirm},
    // FONT FAMILY STEP LANDED HERE 2026-09-06, when the shake took the zen
    // toggle and left the action with no default home. A two-finger hold is
    // deliberate and hard to perform by accident, it costs no CoreMotion
    // stream the way binding a tilt would, and binding it returns this row's
    // arbitration to stock UIKit (shipsInert stops granting simultaneity),
    // which is the well-understood case rather than the delegate's exception.
    {Gesture::TwoFingerHold, Family::LongPress, 2, Dir::None, OneFinger::Count, Zone::Neither, "gestureTwoFingerHold", "2-finger hold", "Hold", Action::FontFamilyStep},
    {Gesture::Pinch, Family::Pinch, 2, Dir::None, OneFinger::Count, Zone::Neither, "gesturePinch", "pinch", "Pinch", Action::Up},
    {Gesture::Spread, Family::Pinch, 2, Dir::None, OneFinger::Count, Zone::Neither, "gestureSpread", "spread", "Spread", Action::Down},
  // THE DEVICE ITSELF.
    {Gesture::Shake, Family::Shake, 0, Dir::None, OneFinger::Count, Zone::Neither, "gestureShake", "shake", "Shake", Action::ToggleZen},
    // The volume rocker, BOUND BY DEFAULT to the page turn it replaced (owner
    // 2026-09-06, "volume up and down needs to be included too. replacing
    // existing settings section"): up is the next page, down the previous --
    // the mapping the retired volumeButtonsTurnPages switch had when it was
    // switched on.
    //
    // THIS REVERSES THE OPT-IN, and the reason for the opt-in has not gone
    // away: App Store review has rejected apps for taking the volume rocker
    // over, and holding the audio session is now the DEFAULT state rather than
    // something the owner asked for (needsVolumeSession() is true out of the
    // box). Setting both rows to Nothing restores the old shipped behaviour
    // exactly -- the session is then never held and the volume bezel behaves
    // as it always did -- so the escape hatch is a binding rather than a
    // switch, which is the whole point of the move.
    {Gesture::VolumeUp, Family::Button, 0, Dir::None, OneFinger::Count, Zone::Neither, "gestureVolumeUp", "volume up", "Volume Up", Action::Right},
    {Gesture::VolumeDown, Family::Button, 0, Dir::None, OneFinger::Count, Zone::Neither, "gestureVolumeDown", "volume down", "Volume Down", Action::Left},
    // The four tilts, off CoreMotion's gravity vector. Also Nothing by
    // default: motion updates cost battery and a reader lying on their side is
    // already tilted, so nothing arms until a row is bound.
    {Gesture::TiltLeft, Family::Tilt, 0, Dir::Left, OneFinger::Count, Zone::Neither, "gestureTiltLeft", "tilt left", "Tilt Left", Action::Nothing},
    {Gesture::TiltRight, Family::Tilt, 0, Dir::Right, OneFinger::Count, Zone::Neither, "gestureTiltRight", "tilt right", "Tilt Right", Action::Nothing},
    {Gesture::TiltForward, Family::Tilt, 0, Dir::Up, OneFinger::Count, Zone::Neither, "gestureTiltForward", "tilt forward", "Tilt Forward", Action::Nothing},
    {Gesture::TiltBack, Family::Tilt, 0, Dir::Down, OneFinger::Count, Zone::Neither, "gestureTiltBack", "tilt back", "Tilt Back", Action::Nothing},
  // ABOVE THE PAPER -- overrides, blank by default.
    {Gesture::TapAbove, Family::Tap, 1, Dir::None, OneFinger::Tap, Zone::AbovePaper, "gestureTapAbove", "tap above the paper", "Tap", Action::Inherit},
    {Gesture::SwipeLeftAbove, Family::Swipe, 1, Dir::Left, OneFinger::SwipeLeft, Zone::AbovePaper, "gestureSwipeLeftAbove", "swipe left above the paper", "Swipe Left", Action::Inherit},
    {Gesture::SwipeRightAbove, Family::Swipe, 1, Dir::Right, OneFinger::SwipeRight, Zone::AbovePaper, "gestureSwipeRightAbove", "swipe right above the paper", "Swipe Right", Action::Inherit},
    {Gesture::SwipeUpAbove, Family::Swipe, 1, Dir::Up, OneFinger::SwipeUp, Zone::AbovePaper, "gestureSwipeUpAbove", "swipe up above the paper", "Swipe Up", Action::Inherit},
    {Gesture::HoldAbove, Family::LongPress, 1, Dir::None, OneFinger::Hold, Zone::AbovePaper, "gestureHoldAbove", "hold above the paper", "Hold", Action::Power},
  // BELOW THE PAPER -- overrides, blank by default.
    {Gesture::TapBelow, Family::Tap, 1, Dir::None, OneFinger::Tap, Zone::BelowPaper, "gestureTapBelow", "tap below the paper", "Tap", Action::Inherit},
    {Gesture::SwipeLeftBelow, Family::Swipe, 1, Dir::Left, OneFinger::SwipeLeft, Zone::BelowPaper, "gestureSwipeLeftBelow", "swipe left below the paper", "Swipe Left", Action::Inherit},
    {Gesture::SwipeRightBelow, Family::Swipe, 1, Dir::Right, OneFinger::SwipeRight, Zone::BelowPaper, "gestureSwipeRightBelow", "swipe right below the paper", "Swipe Right", Action::Inherit},
    {Gesture::SwipeUpBelow, Family::Swipe, 1, Dir::Up, OneFinger::SwipeUp, Zone::BelowPaper, "gestureSwipeUpBelow", "swipe up below the paper", "Swipe Up", Action::Inherit},
    {Gesture::SwipeDownBelow, Family::Swipe, 1, Dir::Down, OneFinger::SwipeDown, Zone::BelowPaper, "gestureSwipeDownBelow", "swipe down below the paper", "Swipe Down", Action::Inherit},
    {Gesture::HoldBelow, Family::LongPress, 1, Dir::None, OneFinger::Hold, Zone::BelowPaper, "gestureHoldBelow", "hold below the paper", "Hold", Action::Inherit},
  // THE LEFT MARGIN -- overrides, blank by default (2026-09-21).
  //
  // ALL SIX, unlike the band above the paper, which is five. The owner asked
  // for "(full configuration)" and a removed row is a capability nobody can
  // reach, so they all ship -- but the 2026-09-02 measurement that dropped
  // `SwipeDownAbove` applies to two of these and is recorded here rather than
  // left for someone to rediscover. A swipe is zoned where UIKit RECOGNIZES
  // it, ~50 pt of travel past the landing point, and this strip is ~34 pt wide
  // on a phone (102 device px of a 1260 px screen at a 1056 px page): a swipe
  // LEFT started in it runs out of screen before it is a swipe, and a swipe
  // RIGHT started in it is recognized on the paper and zoned there. The two
  // VERTICAL swipes barely move in x and recognize inside the strip; the tap
  // and the hold have no travel at all. On a TABLET the margin is wide enough
  // for all four, which is why these are shipped rather than dropped -- the
  // rows are not dead, they are dead on one device class. Flagged to the owner
  // as a ruling to make, not decided here.
  //
  // The keys carry the full `LeftMargin` suffix rather than a shorter `Margin`
  // because a key is persisted and can never be renamed: if a RIGHT margin is
  // ever asked for, `gestureTapMargin` would be the wrong name forever.
    {Gesture::TapLeftMargin, Family::Tap, 1, Dir::None, OneFinger::Tap, Zone::LeftMargin, "gestureTapLeftMargin", "tap in the left margin", "Tap", Action::Inherit},
    {Gesture::SwipeLeftLeftMargin, Family::Swipe, 1, Dir::Left, OneFinger::SwipeLeft, Zone::LeftMargin, "gestureSwipeLeftLeftMargin", "swipe left in the left margin", "Swipe Left", Action::Inherit},
    {Gesture::SwipeRightLeftMargin, Family::Swipe, 1, Dir::Right, OneFinger::SwipeRight, Zone::LeftMargin, "gestureSwipeRightLeftMargin", "swipe right in the left margin", "Swipe Right", Action::Inherit},
    {Gesture::SwipeUpLeftMargin, Family::Swipe, 1, Dir::Up, OneFinger::SwipeUp, Zone::LeftMargin, "gestureSwipeUpLeftMargin", "swipe up in the left margin", "Swipe Up", Action::Inherit},
    {Gesture::SwipeDownLeftMargin, Family::Swipe, 1, Dir::Down, OneFinger::SwipeDown, Zone::LeftMargin, "gestureSwipeDownLeftMargin", "swipe down in the left margin", "Swipe Down", Action::Inherit},
    {Gesture::HoldLeftMargin, Family::LongPress, 1, Dir::None, OneFinger::Hold, Zone::LeftMargin, "gestureHoldLeftMargin", "hold in the left margin", "Hold", Action::Inherit},
};

static_assert(sizeof(kRows) / sizeof(kRows[0]) == kGestureCount,
              "every Gesture needs exactly one row");

// The table is INDEXED BY THE ENUM, so a row that drifts out of order would
// hand every lookup the wrong answer -- silently, and on a phone. Checked at
// compile time rather than trusted.
constexpr bool rowsAreInEnumOrder() {
  for (int i = 0; i < kGestureCount; ++i)
    if (static_cast<int>(kRows[i].gesture) != i) return false;
  return true;
}
static_assert(rowsAreInEnumOrder(), "kRows must be indexed by Gesture");

// A row that cannot exist, so every accessor has something safe to return for
// Gesture::Count and for an integer from outside the enum.
constexpr Row kNoRow = {Gesture::Count, Family::Shake, 0,  Dir::None, OneFinger::Count,
                        Zone::Neither,  "",            "?", "?",       Action::Nothing};

constexpr const Row& row(Gesture g) {
  return (static_cast<int>(g) >= 0 && static_cast<int>(g) < kGestureCount)
             ? kRows[static_cast<int>(g)]
             : kNoRow;
}

// Is this a ZONE row (an override that may be blank), or a GLOBAL one?
constexpr bool isZoneRow(Gesture g) { return row(g).zone != Zone::Neither; }

constexpr const char* key(Gesture g) { return row(g).key; }
constexpr const char* gestureName(Gesture g) { return row(g).name; }
constexpr const char* rowTitle(Gesture g) { return row(g).title; }

// WHICH GROUP A ROW IS IN, derived rather than stored: the group is entirely a
// function of the zone, the family and the finger count, and a stored copy is
// one more thing that can disagree with the row beside it.
constexpr Group groupOf(Gesture g) {
  const Row& r = row(g);
  if (r.zone == Zone::AbovePaper) return Group::AbovePaper;
  if (r.zone == Zone::BelowPaper) return Group::BelowPaper;
  if (r.zone == Zone::LeftMargin) return Group::LeftMargin;
  if (r.family == Family::Shake || r.family == Family::Button ||
      r.family == Family::Tilt)
    return Group::Device;
  return r.fingers <= 1 ? Group::OneFinger : Group::TwoFingers;
}

// THE DEFAULTS REPRODUCE THE PREVIOUS BUILD, MINUS WHAT THE TRIM REMOVED.
//
// An install that never opens Settings.app must behave as build 157 did, with
// exactly two intended exceptions: the 3-finger tap and the 4-finger tap no
// longer exist, so they no longer fire. Twelve global rows carry the live
// mapping they replaced; the five gestures the re-cut ADDED (the two
// one-finger vertical swipes, the two-finger hold, both rotations) are Nothing,
// and every zone row is blank:
//
//   tap / swipe left  -> Right    CrossPointZenRecognizers.mm swipe:, and the
//   swipe right       -> Left     SDL deliberate tap in CrossPointIOSShim.cpp
//                                 (Verb::Down -> BTN_RIGHT). Neither was
//                                 position-aware, so one global binding is the
//                                 whole of what they did.
//   hold              -> Confirm  the zen long-press select.
//   2-swipe left/right -> Down/Up    the font-size pair (swipe:)
//   2-swipe up/down    -> Back/Confirm
//   2-finger tap       -> Confirm    twoTap:
//   pinch / spread     -> Up/Down    pinch:
//   shake              -> ToggleZen        CPXShakeCatcher motionEnded:
//
// **HoldAbove IS THE ONE ZONE ROW THAT IS NOT BLANK.** The reason is only the
// one that applies to every other default here: a one-finger hold ABOVE the
// paper is POWER (2026-09-06), while the same hold anywhere else selects, and
// those are two actions for one gesture -- no single global binding can state
// both. Left blank it would inherit Confirm, and the hold above the paper
// would stop doing what it does now.
//
// IT USED TO TOGGLE ZEN, and the swap is worth reading with the shake's:
// 2026-09-06 moved zen onto the SHAKE and power onto this row. Both rows fire
// outside zen (firesOutsideZen), which is what keeps each reachable from a
// screen that shows nothing -- and it is why the shake had to take zen rather
// than some ordinary row, since a row that only fires inside zen could never
// get you in. It is an ordinary row: point it anywhere, or at
// Nothing, and nothing here objects.
constexpr Action defaultAction(Gesture g) { return row(g).def; }

// DOES THIS GLOBAL ROW SHIP INERT?
//
// Exactly the five gestures the 2026-08-28 re-cut ADDED: the two one-finger
// vertical swipes, the two-finger hold, and both rotations. Asked as a question
// about the DEFAULT rather than about the live binding, so the answer is a
// constant of the build and nothing has to be rebuilt when a binding changes.
//
// WHAT IT IS FOR, and it is not decoration. A recognizer that is installed can
// PREVENT another from recognizing -- UIGestureRecognizer's
// -canPreventGestureRecognizer: defaults to YES -- and pinch and rotation are
// both continuous two-finger gestures, so a real pinch (which always carries a
// few degrees of twist) can be arbitrated to rotation instead. With rotation
// shipping inert that would silently cost the owner the pinch binding he
// already has, on a gesture he has reported as not working once before. The
// same holds for a slow two-finger swipe that pauses long enough to begin the
// new two-finger hold.
//
// So the recognizer file grants simultaneity to any pair where either side
// ships inert: **a gesture that ships doing nothing may never prevent one that
// ships doing something.** Between two rows that both ship bound the answer is
// NO, which is exactly what UIKit does with no delegate at all -- so arbitration
// among the gestures that existed before the re-cut is untouched, which is what
// makes the parity claim above true of the RECOGNIZERS and not only of the
// table.
//
// The road not taken, priced: installing a recognizer only for a BOUND row
// would also fix it, and it is what an earlier draft did -- but a conditional
// set has to be rebuilt when the bindings move, Settings.app edits arrive while
// the app is backgrounded with no notification to hang a rebuild on, and the
// whole apparatus was removed on 2026-08-28 once the double-tap it existed for
// left the set. This is the version that needs no rebuild.
constexpr bool shipsInert(Gesture g) {
  // `Count` is what rowOf() answers for a recognizer this file did not
  // install, and kNoRow's default is Nothing -- so without this guard the
  // delegate would say YES to any foreign recognizer, granting it
  // simultaneity with every shipped gesture. None exists today (SDL installs
  // none on its view); the guard is so that stays a fact about SDL rather
  // than about this function (docs/ux-navigation-audit-2026-09-02.md, 6).
  if (g == Gesture::Count) return false;
  return !isZoneRow(g) && defaultAction(g) == Action::Nothing;
}

// Is this integer one of the actions the row offers?
constexpr bool isOffered(Gesture g, int stored) {
  if (stored == static_cast<int>(Action::Inherit)) return isZoneRow(g);
  for (int i = 0; i < kGlobalActionCount; ++i)
    if (static_cast<int>(kGlobalActions[i]) == stored) return true;
  return false;
}

// A STORED INTEGER, RESOLVED TO WHAT THE ROW HOLDS. Anything the row does not
// offer -- 0 from an unwritten key, a value from a restored backup, a
// hand-edited plist, a row this build does not have, and Inherit stored against
// a GLOBAL row where it would mean nothing -- falls back to that row's default.
// That is the safe direction, and it is the same one panelpalette::resolve takes
// for an unknown preset: an unreadable store renders the app as it shipped
// rather than as a device with no gestures.
//
// Note this may return Action::Inherit. That is not an action; it is the
// answer "this zone does not override", and only the layered resolution below
// may consume it.
constexpr Action resolve(Gesture g, int stored) {
  if (!isOffered(g, stored)) return defaultAction(g);
  return static_cast<Action>(stored);
}

// The GLOBAL row for a single-finger gesture. Always exists for a real kind.
//
// The `Count` guard is not decoration. Without it the scan matches the first row
// whose `kind` is Count -- the two-finger tap -- so `globalGesture(Count)`
// answered `TwoFingerTap` and `oneFingerAction(Count, ...)` answered `confirm`.
// No caller passes Count today (all three were checked), but this is a header
// whose whole reason for existing is that every wrong answer in it is silent on
// a phone, and its sibling zoneGesture() has carried the same guard all along.
constexpr Gesture globalGesture(OneFinger k) {
  if (k == OneFinger::Count) return Gesture::Count;
  for (int i = 0; i < kGestureCount; ++i)
    if (kRows[i].kind == k && kRows[i].zone == Zone::Neither)
      return kRows[i].gesture;
  return Gesture::Count;
}

// The ZONE OVERRIDE row, or Gesture::Count where there is none -- which is
// every gesture in Zone::Neither, and every two-finger row and the shake
// everywhere.
constexpr Gesture zoneGesture(OneFinger k, Zone z) {
  if (z == Zone::Neither || k == OneFinger::Count) return Gesture::Count;
  for (int i = 0; i < kGestureCount; ++i)
    if (kRows[i].kind == k && kRows[i].zone == z) return kRows[i].gesture;
  return Gesture::Count;
}

// The zone override for a GLOBAL row, by the row rather than by the kind.
constexpr Gesture zoneRowFor(Gesture globalRow, Zone z) {
  return zoneGesture(row(globalRow).kind, z);
}

// DOES THIS GESTURE FIRE WHILE ZEN IS OFF?
//
// Fixed at today's answer, and never a function of the action bound to it.
// TWO rows are true: the one-finger hold ABOVE the paper, and the SHAKE
// (2026-08-29, owner: "making shake gesture work in single-finger mode" --
// his term for not-zen, per docs/zen-mode.md). It was ONE from 2026-08-28
// (when the trim removed the three-finger tap) until this. Everything else
// lives on the zen-only recognizer set or on the SDL classifier's `zenBefore`
// gate.
//
// For the hold this is keyed on the ZONE ROW rather than on the global one,
// which is the whole subtlety there: a hold above the paper set to Inherit
// takes its ACTION from the global layer and its GATE from here, so it still
// fires out of zen. The gate travels with the landing point, not with the
// binding. The shake has no landing point and no zone row at all -- it is
// simply always on, unconditionally, in both this function and the recognizer
// file's first-responder assertion (CrossPointZenRecognizers.mm).
constexpr bool firesOutsideZen(Gesture g) {
  return g == Gesture::HoldAbove || g == Gesture::Shake;
}

// The Picco app adds the volume rocker (see Device above).
constexpr bool firesOutsideZen(Gesture g, Device d) {
  return firesOutsideZen(g) ||
         (d == Device::Picco &&
          (g == Gesture::VolumeUp || g == Gesture::VolumeDown));
}

constexpr bool firesOutsideZen(OneFinger k, Zone z) {
  const Gesture zg = zoneGesture(k, z);
  return zg != Gesture::Count && firesOutsideZen(zg);
}

// IS THIS ROW ON THIS APP'S SETTINGS PAGE? Everything on the X3; everything
// but the six one-finger global rows on the Picco (see Device above).
constexpr bool offeredOn(Gesture g, Device d) {
  if (g == Gesture::Count) return false;
  if (d == Device::X3) return true;
  return isZoneRow(g) || row(g).kind == OneFinger::Count;
}

// A MULTI-FINGER GESTURE. One layer, no zone, one stored integer.
constexpr Action actionFor(Gesture g, bool zenOn, int stored,
                           Device d = Device::X3) {
  if (!zenOn && !firesOutsideZen(g, d)) return Action::Nothing;
  const Action a = resolve(g, stored);
  // Inherit can only reach here from a hand-edited plist against a global row,
  // and resolve() has already rejected that -- but a zone row passed to this
  // overload would be a caller bug, and answering "inherit" as if it were an
  // action is the one way it could go unnoticed.
  return a == Action::Inherit ? Action::Nothing : a;
}

// A SINGLE-FINGER GESTURE. THE WHOLE LAYERED RULE.
//
//   if the zone has an override row and that row is not blank -> the override
//   otherwise                                                 -> the global
//
// `zoneStored` is the value read for zoneGesture(k, z) and is ignored where
// there is no such row; `globalStored` is the value read for globalGesture(k).
// Both are fetched by the caller because only the caller can touch
// NSUserDefaults -- this file decides, it does not read.
//
// On the Picco the global layer is not offered (offeredOn), so `globalStored`
// is ignored there and the row's default answers: the table the firmware's
// own decoder fires for a touch on the page.
constexpr Action oneFingerAction(OneFinger k, Zone z, bool zenOn,
                                 int zoneStored, int globalStored,
                                 Device d = Device::X3) {
  if (!zenOn && !firesOutsideZen(k, z)) return Action::Nothing;
  const Gesture zg = zoneGesture(k, z);
  if (zg != Gesture::Count) {
    const Action za = resolve(zg, zoneStored);
    if (za != Action::Inherit) return za;
  }
  const Action ga = resolve(globalGesture(k),
                            d == Device::Picco ? 0 : globalStored);
  // The global layer can never itself say Inherit (isOffered rejects it for a
  // global row), so this is belt and braces against a future edit that makes it
  // possible: an Inherit escaping into the recognizers would be dispatched as
  // an unknown action and swallowed.
  return ga == Action::Inherit ? Action::Nothing : ga;
}

}  // namespace gesturebind
