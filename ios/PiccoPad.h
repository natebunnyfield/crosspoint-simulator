#pragma once

// THE PICCO PAD'S OPTIONAL UP/DOWN PAIR, decided purely (tests/picco_pad_test.cpp).
//
// Owner 2026-11-27, asking "where is up down button group in picco app?", then:
// "just match x3 app and make it an ios app setting (default off)". So, with
// Settings > Buttons > Up/Down Buttons on, the Picco app shows the X3 pad's
// Up|Down pair in the place the X3 pad gives it -- the row the Picco's rocker
// vacated when it moved up into the arrows' slot (CrossPointIOSShim.cpp
// layoutPad, Picco block) -- pressing the X3's side pair
// (HalGPIO::BTN_HOST_SIDE_UP / _DOWN): font size on a tap and family on a hold
// in a book, Up and Down elsewhere, as on the X3.
//
// Three rules, each silent on a phone if wrong:
//   * OFF places nothing, so the pad is today's pixel for pixel.
//   * IT NEVER SITS ON ANOTHER CONTROL (owner: it must not overlap or displace
//     POWER, the slide switch, the keyboard chip, Select or the rocker). A
//     collision refuses the pair and names the control. One layout moves
//     instead: fitPair below, on a narrow phone.
//   * Up is the LEFT half, as on the X3 pad -- not the Picco rocker's swapped
//     halves (layoutPad: the rocker's left half is previous there).
//
// Free of SDL so it can be host-tested; the shim converts SDL_FRect.
namespace piccopad {

struct Rect {
  float x = 0, y = 0, w = 0, h = 0;
};

constexpr bool empty(Rect r) { return r.w <= 0.0f || r.h <= 0.0f; }

// Strict overlap: rects that only share an edge do not overlap (the pad's
// fused pairs abut by construction).
constexpr bool overlaps(Rect a, Rect b) {
  return !empty(a) && !empty(b) && a.x < b.x + b.w && b.x < a.x + a.w &&
         a.y < b.y + b.h && b.y < a.y + a.h;
}

struct Pair {
  bool placed = false;
  Rect up{};    // the LEFT half: presses the side Up key
  Rect down{};  // the RIGHT half: presses the side Down key
  int collidesWith = -1;  // index into `others` of the first collision, or -1
};

// `x3Up` / `x3Down`: where the X3 pad puts its Up and Down halves in this
// layout (layoutPadImpl's kPadUp / kPadDown, before the Picco block moves the
// rocker). `others`: every control the pair must stay clear of.
constexpr Pair sidePair(bool enabled, Rect x3Up, Rect x3Down,
                        const Rect* others, int count) {
  Pair p{};
  if (!enabled || empty(x3Up) || empty(x3Down)) return p;
  for (int i = 0; i < count; ++i) {
    if (overlaps(x3Up, others[i]) || overlaps(x3Down, others[i])) {
      p.collidesWith = i;
      return p;
    }
  }
  p.placed = true;
  p.up = x3Up;
  p.down = x3Down;
  return p;
}

// THE 320 PT PHONE (Display Zoom; owner 2026-12-02, picked from pictures: "C,
// both columns"). On the 5-column grid the pair's place runs into the slide
// switch. Where the pair is refused, both columns move out by `move` (the
// thumb-reach inset) and the pair is tried again (the rule is the refusal, not
// a width: by a probe of the portrait geometry it is every width under 368 pt); if it still does not fit,
// nothing moves. A pair that fits moves nothing. `move` 0 never moves: the
// tablet and the turned landscape pass that.
//
// `others` is in this order, and the sign is each one's column: POWER, the
// slide switch, the keyboard chip (centered, stays), Select, the rocker's two
// halves.
constexpr int kOthers = 6;
struct Fit {
  bool moved = false;
  Pair pair{};
  Rect others[kOthers]{};
};
constexpr Rect shifted(Rect r, float dx) {
  if (!empty(r)) r.x += dx;
  return r;
}
constexpr Fit fitPair(bool enabled, Rect x3Up, Rect x3Down,
                      const Rect (&others)[kOthers], float move) {
  constexpr float kSide[kOthers] = {-1.0f, -1.0f, 0.0f, -1.0f, 1.0f, 1.0f};
  Fit f{};
  for (int i = 0; i < kOthers; ++i) f.others[i] = others[i];
  f.pair = sidePair(enabled, x3Up, x3Down, others, kOthers);
  if (f.pair.placed || f.pair.collidesWith < 0 || move <= 0.0f) return f;
  Rect out[kOthers]{};
  for (int i = 0; i < kOthers; ++i) out[i] = shifted(others[i], kSide[i] * move);
  const Pair p = sidePair(enabled, shifted(x3Up, move), shifted(x3Down, move), out, kOthers);
  if (!p.placed) return f;
  f.moved = true;
  f.pair = p;
  for (int i = 0; i < kOthers; ++i) f.others[i] = out[i];
  return f;
}

}  // namespace piccopad
