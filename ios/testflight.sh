#!/usr/bin/env bash
#
# Archive, export and upload CrossPoint X3 to TestFlight.
#
#   ios/testflight.sh            archive + export + upload
#   ios/testflight.sh --no-upload    stop after producing the IPA
#   ios/testflight.sh --adhoc        same gates and archive, then an AD HOC export
#                                    staged in build/ota/ for an over-the-air install
#                                    from https://soup.taild108cf.ts.net/x3/ (no
#                                    upload, no tag). docs/ad-hoc-install-2026-10-11.md
#                                    -- an ad hoc build will NOT install over a
#                                    TestFlight copy, and deleting the app wipes the
#                                    card and both credentials.
#
# Prerequisites, in the order they bite:
#
# 1. An App Store Connect *app record* for the bundle ID below. The ASC API
#    refuses to create one ("The resource 'apps' does not allow 'CREATE'"), so it
#    is a one-time manual step at https://appstoreconnect.apple.com → Apps → +.
#    Without it, altool fails with rc 19 "Cannot determine the Apple ID from
#    Bundle ID", which is the same code it returns for an expired paid-developer
#    agreement — check both before believing either.
# 2. An Apple Distribution certificate AND ITS PRIVATE KEY in the login
#    keychain. The key is the half that bites, because it never leaves the Mac
#    that made the CSR: the certificate can be alive on the account and
#    downloadable while this machine cannot sign with it at all.
#    Symptom, seen 2026-09-06 on `soup` (the mini set up 2026-09-03): archive
#    dies with
#        CodeSign ... errSecInternalComponent
#    against the *Apple Development* identity, because automatic signing found
#    no distribution identity and fell back. `security find-identity -v -p
#    codesigning` listed one Development cert issued 2026-09-04 -- the day
#    Xcode first signed in here -- while the account held a DISTRIBUTION cert
#    valid to 2027-05-16 whose key was still on the previous Mac.
#    Two fixes: export that identity from the old Mac (Keychain Access ->
#    My Certificates -> export .p12) and import it here, which keeps one cert
#    for both machines; or make a second one in Xcode (Settings -> Accounts ->
#    Manage Certificates -> + -> Apple Distribution), which needs a free slot.
#    `-allowProvisioningUpdates` does NOT cover this: it creates development
#    certs and profiles, not distribution certs.
# 3. The App Store Connect API key at ASC_KEY_PATH.
#
# The bundle ID is already registered in the developer portal (id G42B2FV8A8).

set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIRMWARE_DIR="${CROSSPOINT_FIRMWARE_DIR:-$HOME/src/crosspoint-reader}"

# WHICH APP. X3 (default) or PICCO, the second app built from the same source
# (docs/picco-touch-on-ios-2026-11-25.md). Each is its own bundle id, App Store
# Connect app, build directory, desktop canary and tag namespace, so a Picco
# deploy can never number, tag or overwrite anything of the X3's.
#   CROSSPOINT_IOS_DEVICE=PICCO ios/testflight.sh
DEVICE="${CROSSPOINT_IOS_DEVICE:-X3}"
case "$DEVICE" in
  X3)
    BUNDLE_ID="com.natebunnyfield.crosspoint.x3"
    APP_NAME="CrossPoint X3"
    DEVICE_DEFINE="SIMULATOR_DEVICE_X3"
    CANARY_ENV="simulator"
    TAG_PREFIX=""            # build-N / version-X.Y.Z, as always
    BUILD_SUBDIR="ios-dev"
    ARCHIVE_NAME="CrossPointX3"
    EXPORT_SUBDIR="export"
    ;;
  PICCO)
    BUNDLE_ID="com.natebunnyfield.crosspoint.picco"
    APP_NAME="CrossPoint Picco"
    DEVICE_DEFINE="SIMULATOR_DEVICE_PICCO"
    CANARY_ENV="simulator_picco"
    TAG_PREFIX="picco-"      # picco-build-N / picco-version-X.Y.Z
    BUILD_SUBDIR="ios-picco"
    ARCHIVE_NAME="CrossPointPicco"
    EXPORT_SUBDIR="export-picco"
    ;;
  *)
    echo "ERROR: CROSSPOINT_IOS_DEVICE must be X3 or PICCO, not '$DEVICE'" >&2
    exit 1
    ;;
esac
TEAM_ID="887M8FR447"
ASC_KEY_ID="92428LY4AJ"
ASC_ISSUER="69a6de73-c01e-47e3-e053-5b8c7c11a4d1"
ASC_KEY_PATH="$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8"

BUILD_DIR="$REPO/build/$BUILD_SUBDIR"
ARCHIVE="$REPO/build/$ARCHIVE_NAME.xcarchive"
EXPORT_DIR="$REPO/build/$EXPORT_SUBDIR"
IPA="$EXPORT_DIR/CrossPointX3.ipa"

UPLOAD=1
ADHOC=0
[[ "${1:-}" == "--no-upload" ]] && UPLOAD=0
[[ "${1:-}" == "--adhoc" ]] && { UPLOAD=0; ADHOC=1; }
if [[ $ADHOC -eq 1 && "$DEVICE" != "X3" ]]; then
  echo "ERROR: --adhoc serves the X3 app only (build/ota, the /x3 URL)" >&2
  exit 1
fi
# Where the phone fetches an ad hoc build from. The served directory is
# build/ota/; something must serve it at this URL (see the doc above).
OTA_DIR="$REPO/build/ota"
OTA_URL="${CROSSPOINT_OTA_URL:-https://soup.taild108cf.ts.net/x3}"

AUTH=(-allowProvisioningUpdates
      -authenticationKeyPath "$ASC_KEY_PATH"
      -authenticationKeyID "$ASC_KEY_ID"
      -authenticationKeyIssuerID "$ASC_ISSUER")

say() { printf '\n=== %s ===\n' "$1"; }

# Phone notification via ntfy.sh, same topic and pattern as crds-ios
# scripts/notify.sh. Delivery is best-effort and never fails the deploy.
NTFY_TOPIC="${CROSSPOINT_NTFY_TOPIC:-crds-ios-natebunnyfield-9k3m2p7v}"
notify() { # notify <priority> <tag> <title> <body>
  curl -s -m 10 \
    -H "Title: $3" -H "Priority: $1" -H "Tags: $2" -d "$4" \
    "https://ntfy.sh/$NTFY_TOPIC" >/dev/null 2>&1 || true
}

[[ -f "$ASC_KEY_PATH" ]] || { echo "ERROR: no ASC key at $ASC_KEY_PATH"; exit 1; }

# pio lives outside PATH in non-login shells (a direct wrapper invocation, an
# agent shell). The osascript -> Terminal route gets the login profile, which
# is why the same script finds it there. Resolve the standard install
# locations before declaring the canary red for the wrong reason.
if ! command -v pio >/dev/null; then
  for candidate in "$HOME/.platformio/penv/bin" "$HOME/.local/bin" \
                   /opt/homebrew/bin /usr/local/bin; do
    if [[ -x "$candidate/pio" ]]; then
      export PATH="$candidate:$PATH"
      echo "pio resolved at $candidate/pio"
      break
    fi
  done
fi
command -v pio >/dev/null || {
  echo "ERROR: pio not found on PATH or in known install locations."
  echo "  Install PlatformIO, or run via osascript ios/deploy.applescript"
  echo "  (Terminal's login shell carries your full PATH)."
  exit 1
}

say "Desktop canary"
# The desktop build is the canary: green desktop + red iOS means the harness is
# wrong, both red means the HAL drifted. Catch it here rather than 140 TUs into
# an archive.
( cd "$FIRMWARE_DIR" && pio run -e "$CANARY_ENV" >/dev/null ) \
  && echo "desktop OK" \
  || { echo "ERROR: desktop build is red — fix that before shipping."; exit 1; }

say "Source set freshness"
# The iOS source set is GENERATED from the firmware's compile database, and the
# archive is the only thing that reads it. Desktop PlatformIO globs its sources,
# so a firmware TU added without regenerating builds green on the desktop,
# passes the canary above and the device-profile gate below, and then fails at
# the LINK several minutes into the archive:
#
#   Undefined symbols for architecture arm64:
#     "EditorFontSelectionActivity::EditorFontSelectionActivity(...)"
#     "mdrender::drawLine(...)"
#
# That cost a full deploy round trip. CLAUDE.md has said to regenerate since
# before it happened, which is the point: a documented step nobody runs is not a
# gate.
#
# Compares the compile database against the committed list rather than
# regenerating and diffing -- gen_cmake_sources.py --output does NOT write an
# equivalent file (it omits the simulator block entirely), so a whole-file diff
# is a guaranteed false positive and would block every deploy. What is checked
# here is the one invariant that matters: every firmware TU the desktop compiles
# is in CROSSPOINT_FW_SOURCES, minus the declared iOS exclusions.
( cd "$FIRMWARE_DIR" && pio run -e simulator -t compiledb >/dev/null 2>&1 ) || {
  echo "ERROR: could not generate the firmware compile database."; exit 1; }
python3 - "$FIRMWARE_DIR" "$REPO" <<'PYGATE' || exit 1
import json, os, re, sys
fw_dir, repo = os.path.realpath(sys.argv[1]), sys.argv[2]

with open(os.path.join(fw_dir, "compile_commands.json")) as f:
    db = json.load(f)
compiled = set()
for e in db:
    src = os.path.realpath(os.path.join(e.get("directory", fw_dir), e["file"]))
    if src.startswith(fw_dir + os.sep) and src.endswith((".c", ".cpp")):
        compiled.add(os.path.relpath(src, fw_dir))

sources_text = open(os.path.join(repo, "cmake/CrossPointSources.cmake")).read()
listed = set(re.findall(r"^\s+(\S+\.(?:c|cpp))\s*$", sources_text, re.M))

# The scan above is deliberately whole-file and stays that way: scoping it to one
# set() block would start firing on any path that legitimately appears in both
# lists, and this gate was written to never block a deploy it did not have to.
# The cost of that looseness is that it cannot tell WHICH block a path landed in,
# so it passed -- printing "source set is current (125 firmware TUs compiled, all
# listed)" -- on a generated file whose CROSSPOINT_FW_SOURCES was empty and whose
# CROSSPOINT_SIM_SOURCES held all 125 firmware paths. tools/gen_cmake_sources.py
# resolved relative compile-db paths against the process cwd and could produce
# exactly that, silently, with exit status 0. It refuses to now; this is the
# second line of defense, at the point of use. Independent of the comparison
# below, so it cannot introduce a false positive there.
# Anchored on a line that is exactly ")" so a genuinely EMPTY block matches as
# empty; `(.*?)\n\)` cannot match one and runs on into the next set(), reporting
# a count from the wrong list.
fw_block = re.search(r"set\(CROSSPOINT_FW_SOURCES\n(.*?)^\)$", sources_text, re.S | re.M)
n_fw_listed = len([l for l in fw_block.group(1).splitlines() if l.strip()]) if fw_block else 0
if n_fw_listed < 64:
    print(f"ERROR: cmake/CrossPointSources.cmake declares {n_fw_listed} firmware TUs")
    print("  (healthy is ~125). An empty or near-empty CROSSPOINT_FW_SOURCES is not a")
    print("  smaller build -- it is an archive that links nothing, or one quietly")
    print("  missing whole features. The file was generated from the wrong tree.")
    print()
    print("  Fix:")
    print(f"    cd {fw_dir} && pio run -e simulator -t compiledb")
    print(f"    python3 {repo}/tools/gen_cmake_sources.py \\")
    print(f"      --firmware-dir . --compile-db compile_commands.json")
    sys.exit(1)

excl_path = os.path.join(repo, "cmake/CrossPointIOSExclusions.cmake")
excluded = set()
if os.path.exists(excl_path):
    excluded = set(re.findall(r"(\S+\.(?:c|cpp))", open(excl_path).read()))

missing = sorted(compiled - listed - excluded)
if missing:
    print("ERROR: cmake/CrossPointSources.cmake is STALE. These firmware TUs are")
    print("  compiled on the desktop but absent from the iOS source set, so the")
    print("  archive will fail at the link:")
    for m in missing:
        print("    " + m)
    print()
    print("  Fix:")
    print(f"    cd {fw_dir} && pio run -e simulator -t compiledb")
    print(f"    python3 {repo}/tools/gen_cmake_sources.py \\")
    print(f"      --firmware-dir {fw_dir} --compile-db compile_commands.json")
    sys.exit(1)
print(f"source set is current ({len(compiled)} firmware TUs compiled, "
      f"{n_fw_listed} listed in CROSSPOINT_FW_SOURCES)")
PYGATE

say "Version"
# Build number = one past the highest number ANYONE has used, so re-uploads
# never collide. CFBundleVersion must be unique for a marketing version and
# Apple rejects a repeat outright.
#
# ASKING APP STORE CONNECT IS THE POINT, and local tags alone are not enough.
# This script tags build-N on success, but the GitHub Actions workflow computes
# its own numbers and does not push tags back, so on 2026-09-14 local tags
# reached 194 while ASC already held 195-200 from CI. This script chose 195,
# which had been taken since 2026-09-12, and Apple silently assigned 201 --
# leaving tag build-195 pointing at the commit that actually shipped as 201.
# Uploads kept succeeding, so nothing went red; the tags just stopped answering
# "which commit is on my phone", which is the only reason they exist.
#
# So: take the max of the local tags and ASC's own latest build. Self-correcting
# whoever uploaded last and by whatever route. The key is the same .p8 the
# upload authenticates with, and the interpreter probe is the same one the
# processing watch needs -- ~/.zshenv replaces PATH for zsh scripts, so plain
# `python3` here is often a homebrew one with no PyJWT (see the watch below).
#
# NON-FATAL BY DESIGN. If the query cannot run -- no PyJWT anywhere, network
# down, credentials rotated -- fall back to the tags and say so. A deploy must
# not be blocked by a number it can usually guess correctly; the worst case is
# the behaviour we had before this block existed.
LAST_BUILD=$(git -C "$REPO" tag --list "${TAG_PREFIX}build-*" \
             | sed "s/^${TAG_PREFIX}build-//" | grep -E '^[0-9]+$' | sort -n | tail -1 || true)
LAST_BUILD=${LAST_BUILD:-0}

ASC_PY=""
for candidate in python3 /usr/bin/python3 "$HOME/.asdf/shims/python3" \
                 /opt/homebrew/bin/python3; do
  if command -v "$candidate" >/dev/null 2>&1 \
     && "$candidate" -c 'import jwt' >/dev/null 2>&1; then
    ASC_PY="$candidate"; break
  fi
done

ASC_LAST=""
if [ -n "$ASC_PY" ]; then
  ASC_LAST=$("$ASC_PY" - "$ASC_KEY_ID" "$ASC_ISSUER" "$ASC_KEY_PATH" "$BUNDLE_ID" <<'PYASC' 2>/dev/null
import jwt, time, json, sys, urllib.request
key_id, issuer, key_path, bundle = sys.argv[1:5]
try:
    key = open(key_path).read()
    def get(path):
        tok = jwt.encode({"iss": issuer, "exp": int(time.time()) + 1200,
                          "aud": "appstoreconnect-v1"}, key,
                         algorithm="ES256", headers={"kid": key_id})
        req = urllib.request.Request("https://api.appstoreconnect.apple.com" + path,
                                     headers={"Authorization": f"Bearer {tok}"})
        return json.load(urllib.request.urlopen(req, timeout=30))
    app_id = get(f"/v1/apps?filter[bundleId]={bundle}")["data"][0]["id"]
    # Sorted by -version, which ASC sorts NUMERICALLY for CFBundleVersion, but
    # take the max over the page rather than trusting the first row: the sort is
    # not documented as numeric and a lexicographic one would put 99 above 201.
    builds = get(f"/v1/builds?filter[app]={app_id}&limit=20&sort=-version")["data"]
    nums = [int(b["attributes"]["version"]) for b in builds
            if b["attributes"]["version"].isdigit()]
    print(max(nums) if nums else "")
except Exception:
    print("")
PYASC
)
fi

if [ -n "$ASC_LAST" ] && [ "$ASC_LAST" -gt "$LAST_BUILD" ] 2>/dev/null; then
  echo "App Store Connect's latest build is $ASC_LAST; local tags stop at $LAST_BUILD" \
       "(CI uploads do not push tags back) -- numbering from ASC"
  LAST_BUILD=$ASC_LAST
elif [ -z "$ASC_LAST" ]; then
  echo "could not ask App Store Connect for the latest build -- numbering from" \
       "local tags only ($LAST_BUILD). If Apple renumbers this upload, that is why."
fi
# An ad hoc build creates no tag and reaches no App Store Connect, so neither
# source above sees it: also number past the last one staged in build/ota.
# `|| true`: a machine that never staged an ad hoc build has no builds.log, awk
# exits 2, and under `set -euo pipefail` the deploy died here without a word
# (Food, 2026-11-19).
OTA_LAST=""
[[ "$DEVICE" == "X3" ]] && OTA_LAST=$(awk '{print $4}' "$REPO/build/ota/builds.log" 2>/dev/null | sort -n | tail -1 || true)
if [ -n "$OTA_LAST" ] && [ "$OTA_LAST" -gt "$LAST_BUILD" ] 2>/dev/null; then
  echo "last ad hoc build staged was $OTA_LAST -- numbering past it"
  LAST_BUILD=$OTA_LAST
fi
BUILD_NUMBER=$(( LAST_BUILD + 1 ))

# Marketing version is bumped only on demand. TestFlight's daily upload cap
# (error 90382) is per marketing version, so that is the lever when it trips —
# waiting a day is the wrong fix.
#
# THE VERSION MUST NEVER GO BACKWARDS (S-043). TestFlight orders by marketing
# version first, so builds 246-252 went up as 0.1.0 under 245's 0.1.1 and the
# phone kept offering 245 for a day. The floor is the higher of
# ios/MARKETING_VERSION (tracked) and every `version-X.Y.Z` tag this script
# leaves behind; unset means the floor, and a lower request is refused rather
# than shipped. Bumping via CROSSPOINT_MARKETING_VERSION tags the new version on
# success, so the bump becomes the next run's default without anyone
# remembering to pass it again.
MV_FLOOR=$( { [ -f "$REPO/ios/MARKETING_VERSION" ] && tr -d '[:space:]' < "$REPO/ios/MARKETING_VERSION"; echo
              git -C "$REPO" tag --list "${TAG_PREFIX}version-*" | sed "s/^${TAG_PREFIX}version-//"; } \
            | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1 || true)
MARKETING_VERSION="${CROSSPOINT_MARKETING_VERSION:-$MV_FLOOR}"
# X.Y.Z only: a two-part 0.2 would pass the floor, ship, and then be dropped
# by the floor's own filter, so the next run would go back to 0.1.1.
if [ -n "$MARKETING_VERSION" ] && ! echo "$MARKETING_VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
  echo "ERROR: marketing version '$MARKETING_VERSION' is not X.Y.Z" >&2
  exit 1
fi
if [ -z "$MARKETING_VERSION" ]; then
  echo "ERROR: no marketing version -- ios/MARKETING_VERSION is missing and no" \
       "version-* tag exists" >&2
  exit 1
fi
if [ -n "$MV_FLOOR" ] && [ "$MARKETING_VERSION" != "$MV_FLOOR" ] \
   && [ "$(printf '%s\n%s\n' "$MARKETING_VERSION" "$MV_FLOOR" | sort -V | head -1)" = "$MARKETING_VERSION" ]; then
  echo "ERROR: marketing version $MARKETING_VERSION is BELOW $MV_FLOOR, the highest" \
       "already shipped. TestFlight would list this build under the older ones" \
       "(S-043). Unset CROSSPOINT_MARKETING_VERSION or raise it." >&2
  exit 1
fi
echo "version $MARKETING_VERSION (floor $MV_FLOOR), build $BUILD_NUMBER"

say "Configure"
# Optional bundled fonts: point CROSSPOINT_SEED_FONTS_DIR at a
# build-sd-fonts.py output directory to ship those families inside the app
# (they seed the phone's fonts/ folder at launch). CI builds its own; local
# deploys opt in explicitly. The ${VAR[@]+...} guard keeps set -u happy on
# macOS's bash 3.2 when the array is empty.
# Private font trees. The owner's own unpublished families ship inside the app
# but must never be named in this public repo or in the firmware's public
# sd-fonts.yaml, so they cannot go through installed_families. Each line of the
# gitignored ios/private-fonts.local (or the colon-separated
# CROSSPOINT_PRIVATE_FONTS_DIRS) is a <Family>/*.cpfont tree. They are merged
# with the seed tree into build/seedfonts-merged, which becomes the tree this
# build bundles, and their family names go to CMake as
# CROSSPOINT_IOS_PRIVATE_FAMILIES, which claims them in the unclaimed-bundle
# gate. The shared simulator card is left alone. A family name in both trees
# is an error, not an override.
PRIVATE_FAMILIES=""
_private_dirs=()
if [[ -n "${CROSSPOINT_PRIVATE_FONTS_DIRS:-}" ]]; then
  IFS=':' read -r -a _private_dirs <<< "$CROSSPOINT_PRIVATE_FONTS_DIRS"
elif [[ -f "$REPO/ios/private-fonts.local" ]]; then
  while IFS= read -r _line; do
    [[ -z "$_line" || "$_line" == \#* ]] && continue
    _private_dirs+=("${_line/#\~/$HOME}")
  done < "$REPO/ios/private-fonts.local"
fi
# ONLY THE SHIPPED FAMILIES are taken from the seed tree. Owner 2026-11-29:
# "reduce crossfield fonts to coelacanth albo paix heros text cut edgar",
# everywhere. The seed tree is the shared simulator card (fs_/fonts in the
# primary firmware checkout), which still carries every family it was ever
# given; copying it whole would bundle nine families the reader no longer
# offers, and ios/CMakeLists.txt's unclaimed-bundle gate rightly refuses
# that. So the merge copies the families sd-fonts.yaml's installed_families
# names, plus the private trees, and nothing else. Same line grammar as the
# CMake gate's parser.
if [[ -n "${CROSSPOINT_SEED_FONTS_DIR:-}" ]]; then
  _sd_yaml="$FIRMWARE_DIR/lib/EpdFont/scripts/sd-fonts.yaml"
  _installed=$(awk '/^installed_families:/{f=1;next} f&&/^[A-Za-z]/{f=0} f&&/^  *- +[A-Za-z0-9_]+/{sub(/^  *- +/,"");sub(/[^A-Za-z0-9_].*/,"");print}' "$_sd_yaml")
  [[ -n "$_installed" ]] || { echo "ERROR: parsed no installed_families out of $_sd_yaml"; exit 1; }
  _merged="$REPO/build/seedfonts-merged"
  mkdir -p "$_merged"
  for _fam in "$_merged"/*/; do
    [[ -d "$_fam" ]] || continue
    _name="$(basename "$_fam")"
    echo "$_installed" | grep -qx "$_name" && continue
    rm -rf "${_merged:?}/$_name"
  done
  for _name in $_installed; do
    [[ -d "$CROSSPOINT_SEED_FONTS_DIR/$_name" ]] || continue  # the CMake gate names a missing one
    # -a keeps mtimes, so the compressor's per-file skip still works.
    rsync -a --delete "$CROSSPOINT_SEED_FONTS_DIR/$_name/" "$_merged/$_name/"
  done
  _skipped=$(cd "$CROSSPOINT_SEED_FONTS_DIR" && for d in */; do n="${d%/}"; echo "$_installed" | grep -qx "$n" || printf '%s ' "$n"; done)
  [[ -n "$_skipped" ]] && echo "seed fonts: not bundling $_skipped(not in installed_families)"
  _seed_source="$CROSSPOINT_SEED_FONTS_DIR"
  CROSSPOINT_SEED_FONTS_DIR="$_merged"
fi
if [[ ${#_private_dirs[@]} -gt 0 && -n "${CROSSPOINT_SEED_FONTS_DIR:-}" ]]; then
  for _pd in "${_private_dirs[@]}"; do
    [[ -d "$_pd" ]] || { echo "ERROR: private font tree $_pd is not a directory"; exit 1; }
    for _fam in "$_pd"/*/; do
      _name="$(basename "$_fam")"
      if [[ -e "$_seed_source/$_name" ]] && echo "$_installed" | grep -qx "$_name"; then
        echo "ERROR: family $_name is in both the seed tree and a private tree"
        exit 1
      fi
      rsync -a --delete "$_fam" "$_merged/$_name/"
      PRIVATE_FAMILIES="${PRIVATE_FAMILIES:+$PRIVATE_FAMILIES;}$_name"
    done
  done
  echo "seed fonts: merged $(echo "$PRIVATE_FAMILIES" | tr ';' '\n' | grep -c .) private famil(y/ies) into $_merged"
fi

SEED_FONTS_ARGS=()
if [[ -n "${CROSSPOINT_SEED_FONTS_DIR:-}" ]]; then
  SEED_FONTS_ARGS=(-DCROSSPOINT_IOS_SEED_FONTS_DIR="$CROSSPOINT_SEED_FONTS_DIR")
elif [[ "${CROSSPOINT_ALLOW_NO_FONTS:-0}" != "1" ]]; then
  # Build 13 shipped with an empty Resources/SeedFonts and nobody noticed until
  # the archive was opened by hand: the app still launches, still renders, and
  # silently falls back to the built-in Noto faces. For a reading app whose
  # whole point is its two curated faces, that is a broken build that looks
  # fine. CMake only errors when the directory is SET and empty, so an UNSET
  # variable was the one path with no guard on it at all. This is that guard.
  echo "ERROR: CROSSPOINT_SEED_FONTS_DIR is not set — the app would ship with"
  echo "  no .cpfont families and fall back to built-in Noto."
  echo "  Point it at a build-sd-fonts.py output tree (<Family>/*.cpfont, plus"
  echo "  <Family>/2x/*.cpfont for the 2x render scale the iOS target uses)."
  echo "  Deliberately shipping without them: CROSSPOINT_ALLOW_NO_FONTS=1"
  exit 1
fi
# -S pinned: with only -B, cmake takes the CALLER'S cwd as the source
# directory, so the deploy configured whatever directory the invoking shell
# happened to sit in. It worked for 15 builds because the shell happened to
# sit at the repo root; build 114's first attempt died with "build-simsdk
# does not appear to contain CMakeLists.txt" because the same shell had
# cd'd into the simulator-SDK build tree earlier in the session.
# CROSSPOINT_IOS_RENDER_SCALE is a CACHE variable, so a build dir configured
# before it changed keeps the OLD value forever and the source of truth in
# ios/CMakeLists.txt is silently overruled. Build 130 died on exactly that: the
# file said 2, the cache still said 3, and the identity gate below refused the
# archive. Passing it explicitly makes the file win every time, which is what a
# single source of truth has to mean.
CONFIGURE_SCALE=$(sed -n 's/^set(CROSSPOINT_IOS_RENDER_SCALE \([0-9][0-9]*\).*/\1/p' \
  "$REPO/ios/CMakeLists.txt" | head -1)
[[ -n "$CONFIGURE_SCALE" ]] || { echo "ERROR: cannot read CROSSPOINT_IOS_RENDER_SCALE from ios/CMakeLists.txt"; exit 1; }

# THE FIFTH GATE, and the first one that looks at the DATA rather than the code.
#
# A TestFlight build on 2026-08-26 shipped InknutJunicode with its L slot
# drawing at half size -- every letter separated by a gap, obvious to the owner
# in one glance.
# `.../InknutJunicode/2x/InknutJunicode_14.cpfont` was a 14 ppem render where a
# 28 ppem one belonged: the 2x cut of the 7 pt slot, left under the wrong name
# by a build that aborted before it could rename its outputs. 2 x 7 = 14, and
# 14 pt is itself a slot in that ramp, so the orphan landed on exactly the path
# SdCardFontManager::hiResCompanionPath looks for and LOADED WITH NO ERROR.
# The advance grid comes from the 1x file and the ink from the companion, so
# the spacing was right and the ink filled half of it.
#
# Every gate above passed that build. The host suites passed, the ESP32 build
# passed, this script's own checks passed, the app launched and rendered.
# crosspoint-reader/docs/inknut-l-slot-2026-08-26.md is the account.
#
# tools/validate_seed_fonts.py judges the tree off each file's own 32-byte
# header and style TOC: a hi-res tier's advanceY, ascender and descender must
# be its tier's multiple of the 1x base within 3 px (the worst rounding a real
# build produces is 1), every slot the recipe names must exist at every shipped
# tier and nothing else may, the ramp must ascend, and the charset must not
# have gone stale. ~0.1 s for the whole eight-family tree.
#
# ios/CMakeLists.txt runs the same script at configure time, which is the
# un-skippable copy -- every iOS build configures. It runs HERE as well for two
# reasons: the Configure step below sends cmake's stdout to /dev/null, so that
# copy's verdict would be invisible on a deploy; and this fails in a tenth of a
# second at the top rather than a minute in, before the ~40 s compression pass.
# Placed after CONFIGURE_SCALE resolves, because --max-tier must be the SAME
# ceiling the bundler uses: validating tiers the build excludes would fail on
# the known-stale 3x trees, and skipping a tier the build DOES bundle is the
# hole this gate exists to close. Skipped entirely for a deliberate
# CROSSPOINT_ALLOW_NO_FONTS=1 build, which has no tree to judge.
if [[ -n "${CROSSPOINT_SEED_FONTS_DIR:-}" ]]; then
  say "Verify seed fonts"
  python3 "$REPO/tools/validate_seed_fonts.py" \
    "$CROSSPOINT_SEED_FONTS_DIR" \
    --recipe "$FIRMWARE_DIR/lib/EpdFont/scripts/sd-fonts.yaml" \
    --max-tier "$CONFIGURE_SCALE" \
    --quiet || {
    echo
    echo "  The tree above is what CROSSPOINT_SEED_FONTS_DIR points at, and it is"
    echo "  what the archive would bundle. Rebuild the family it names:"
    echo "    cd $FIRMWARE_DIR/lib/EpdFont/scripts"
    echo "    python3 build-sd-fonts.py --only <Family> --scale $CONFIGURE_SCALE \\"
    echo "      --output-dir $CROSSPOINT_SEED_FONTS_DIR"
    echo "  then re-run this deploy. There is no override: a wrong-size .cpfont"
    echo "  renders successfully and looks broken, and no other gate here sees it."
    exit 1
  }
fi


cmake -S "$REPO" -B "$BUILD_DIR" -G Xcode \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCROSSPOINT_IOS_RENDER_SCALE="$CONFIGURE_SCALE" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCROSSPOINT_FIRMWARE_DIR="$FIRMWARE_DIR" \
  -DCROSSPOINT_BUILD_FIRMWARE=ON \
  -DCROSSPOINT_IOS_TEAM_ID="$TEAM_ID" \
  -DCROSSPOINT_IOS_DEVICE="$DEVICE" \
  -DCROSSPOINT_IOS_BUNDLE_ID="$BUNDLE_ID" \
  -DCROSSPOINT_IOS_MARKETING_VERSION="$MARKETING_VERSION" \
  -DCROSSPOINT_IOS_BUILD_NUMBER="$BUILD_NUMBER" \
  -DCROSSPOINT_IOS_PRIVATE_FAMILIES="$PRIVATE_FAMILIES" \
  ${SEED_FONTS_ARGS[@]+"${SEED_FONTS_ARGS[@]}"} >/dev/null

say "Verify device profile"
# The app impersonates an X3, and the firmware + HAL are compiled into the
# crosspoint_core LIBRARY target, not the app target. Builds 1-27 shipped with
# SIMULATOR_DEVICE_X3 on the app target only, so the library built an X4:
# HalClock never armed, and every calendar sleep screen silently fell back to
# the stock logo screen. It compiles, links, launches and looks fine.
#
# ios/CMakeLists.txt now fails the configure if a define lands on the app
# target alone, and the harness aborts at boot if its constants disagree with
# the library's. This is the third gate, on the one thing that must be true of
# a shipped build: check the generated project, so no future refactor of how
# the define is set can ship a wrong-device archive.
PBXPROJ="$BUILD_DIR/crosspoint_simulator.xcodeproj/project.pbxproj"
[[ -f "$PBXPROJ" ]] || { echo "ERROR: no project at $PBXPROJ"; exit 1; }
# Ask xcodebuild what crosspoint_core actually resolves, rather than scanning
# the pbxproj text. The previous check regex'd EVERY
# GCC_PREPROCESSOR_DEFINITIONS block and passed if ANY of them mentioned the
# define, with no way to tell which target a block belonged to -- which is
# exactly the bug it exists to catch. A define set PRIVATE on the app target
# alone still puts the string in a block, so the guard went green on the broken
# build. -showBuildSettings is scoped to the target and reports what the
# compiler is actually handed. Costs ~2s.
#
# Render scale is checked alongside the device because it is the same class of
# failure: ~15 TestFlight builds shipped 1x glyphs while the pbxproj read 2x.
CORE_DEFS=$(xcodebuild -project "$BUILD_DIR/crosspoint_simulator.xcodeproj" \
              -target crosspoint_core -configuration Release -showBuildSettings 2>/dev/null \
            | grep -E '^[[:space:]]*GCC_PREPROCESSOR_DEFINITIONS =' || true)
# The expected scale is READ from ios/CMakeLists.txt rather than written here.
# Hardcoding "=2" meant that raising the scale failed this gate with a message
# claiming the build was missing a define it had deliberately changed -- the
# guard accusing the fix. What must be verified is that the compiler agrees with
# the CMakeLists, whatever value that names.
EXPECTED_SCALE=$(sed -n 's/^set(CROSSPOINT_IOS_RENDER_SCALE \([0-9][0-9]*\).*/\1/p' \
                   "$REPO/ios/CMakeLists.txt" | head -n 1)
if [[ -z "$EXPECTED_SCALE" ]]; then
  echo "ERROR: could not read CROSSPOINT_RENDER_SCALE from ios/CMakeLists.txt" >&2
  exit 1
fi

MISSING=""
DEVICE_DEFINES=("$DEVICE_DEFINE")
[[ "$DEVICE" == "PICCO" ]] && DEVICE_DEFINES+=("FREEINK_DEVICE_PICCO=1")
for d in "${DEVICE_DEFINES[@]}" "CROSSPOINT_RENDER_SCALE=$EXPECTED_SCALE"; do
  case "$CORE_DEFS" in
    *"$d"*) ;;
    *) MISSING="$MISSING $d" ;;
  esac
done
if [[ -z "$MISSING" ]]; then
  echo "  crosspoint_core carries ${DEVICE_DEFINES[*]} and CROSSPOINT_RENDER_SCALE=$EXPECTED_SCALE"
else
  echo "ERROR: crosspoint_core is missing:$MISSING"
  echo "  These are the defines the FIRMWARE compiles against, so the archive"
  echo "  would ship a binary whose halves disagree. Without SIMULATOR_DEVICE_X3"
  echo "  the firmware builds an X4: no RTC, wrong panel geometry (800x480 vs"
  echo "  792x528), and calendar sleep screens fall back to the stock logo"
  echo "  screen. Without CROSSPOINT_RENDER_SCALE=$EXPECTED_SCALE it ships 1x glyphs."
  echo "  Both have shipped before. Set the define on crosspoint_core (PUBLIC),"
  echo "  never PRIVATE on the app target."
  exit 1
fi

# FOURTH GATE: the firmware checkout must carry the host CHANNELS this build's
# features consume. Build 127 shipped with the ship worktree one commit behind
# the page-identity publish, so HalGPIO::publishReaderPageIdentity was never
# called; SimulatorOverlay::readerPageIdentity returned false on every page and
# pageSheetSeed() fell back to its per-LAUNCH constant. Result on the phone: the
# same paper flaws on the home screen and on every page of every book, with
# nothing in any log to say why -- the fallback is a legitimate branch for
# pre-channel firmware, which is exactly what made it invisible.
#
# A channel is only real when BOTH halves exist, so check the caller, not the
# inline no-op in lib/hal (which is present in every firmware ever built).
say "Verify firmware channels"
MISSING_CHANNELS=()
for call in publishReaderPageIdentity publishReadAloudPage; do
  if ! grep -rq "$call" "$FIRMWARE_DIR/src/" 2>/dev/null; then
    MISSING_CHANNELS+=("$call")
  fi
done
if (( ${#MISSING_CHANNELS[@]} )); then
  echo "ERROR: the firmware at $FIRMWARE_DIR never calls:"
  printf '  %s\n' "${MISSING_CHANNELS[@]}"
  echo
  echo "  These are host-capability channels the simulator consumes. The"
  echo "  consumer side degrades SILENTLY to a fallback when a channel is"
  echo "  never published, so this ships as a feature that quietly does"
  echo "  nothing (build 127: one paper sheet for the entire app)."
  echo "  Advance the firmware checkout before deploying."
  exit 1
fi
echo "  firmware publishes every channel this build consumes"

say "Archive"
rm -rf "$ARCHIVE"
xcodebuild archive \
  -project "$BUILD_DIR/crosspoint_simulator.xcodeproj" \
  -scheme CrossPointX3 \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  "${AUTH[@]}" | tail -5

say "Verify bundled fonts match the seed tree"
# WHAT SHIPS MUST BE WHAT WAS BUILT, FILE FOR FILE.
#
# The seed fonts reach the app through file(GLOB) in ios/CMakeLists.txt, and a
# glob is evaluated when CMake CONFIGURES -- its result is then baked into the
# generated project. Build 159 shipped NINE Inknut files (7/8/9/10/11/12/14/16/
# 18) from a tree that held only the six of the re-fitted ramp: the glob had not
# re-run since the ramp moved. The app then copied the three orphans back onto
# the owner's card on every launch, so deleting them by hand could never win,
# and the family had nine installed sizes against six slot names.
#
# CONFIGURE_DEPENDS now makes the glob re-check itself, and this gate proves it
# did rather than trusting that it did. It is a set comparison, not a count: a
# count matches when one file is swapped for another.
if [[ -n "${CROSSPOINT_SEED_FONTS_DIR:-}" ]]; then
  _app="$ARCHIVE/Products/Applications/CrossPointX3.app"
  _shipped=$(cd "$_app/SeedFonts" 2>/dev/null && find . -name '*.cpfont' | sed 's|^\./||' | sort)
  # 3x is built into the tree but deliberately not bundled (render scale is
  # frozen at 2), so it is excluded from the expectation rather than from the
  # comparison -- an unexpected 3x file in the app would still fail.
  _expect=$(cd "$CROSSPOINT_SEED_FONTS_DIR" && find . -name '*.cpfont' \
              | sed 's|^\./||' | grep -v '/3x/' | sort)
  if [[ "$_shipped" != "$_expect" ]]; then
    echo "ERROR: the archived app's fonts do not match the seed tree."
    echo "  tree: $CROSSPOINT_SEED_FONTS_DIR"
    echo "  app:  $_app/SeedFonts"
    echo "  Files in the APP that the tree does not have (these would be copied"
    echo "  onto every card and could not be deleted):"
    comm -23 <(echo "$_shipped") <(echo "$_expect") | sed 's/^/    /'
    echo "  Files in the TREE the app is missing:"
    comm -13 <(echo "$_shipped") <(echo "$_expect") | sed 's/^/    /'
    echo "  Fix: rm -rf $BUILD_DIR and re-run, so CMake re-globs from scratch."
    exit 1
  fi
  echo "  $(echo "$_shipped" | wc -l | tr -d ' ') .cpfont files, set matches the tree"
fi

say "Collect dSYM"
# The archive's dSYMs/ comes out EMPTY on its own, and that is a CMake artifact
# rather than a missing setting: CMake pins CONFIGURATION_BUILD_DIR to its own
# build tree, so DWARF_DSYM_FOLDER_PATH lands outside the archive's products
# path and Xcode's collector never sees it. The .app still reaches the archive
# because it goes through INSTALL_PATH; the dSYM has no such route. So copy it
# in, and PROVE it belongs to the binary that shipped -- a mismatched UUID
# symbolicates nothing while looking exactly like a dSYM that works.
#
# Not cosmetic: build 110's device crash (2026-08-21) had to be read off a
# disassembly because these archives carried no symbols at all.
DSYM_SRC="$BUILD_DIR/ios/Release-iphoneos/CrossPointX3.app.dSYM"
if [[ ! -d "$DSYM_SRC" ]]; then
  echo "ERROR: no dSYM at $DSYM_SRC — DEBUG_INFORMATION_FORMAT is not producing one."
  exit 1
fi
mkdir -p "$ARCHIVE/dSYMs"
rm -rf "$ARCHIVE/dSYMs/CrossPointX3.app.dSYM"
cp -R "$DSYM_SRC" "$ARCHIVE/dSYMs/"
APP_UUID=$(otool -l "$ARCHIVE/Products/Applications/CrossPointX3.app/CrossPointX3"            | grep -A2 LC_UUID | awk '/uuid/{print $2}')
DSYM_UUID=$(dwarfdump --uuid "$ARCHIVE/dSYMs/CrossPointX3.app.dSYM" | awk '{print $2}')
if [[ -z "$APP_UUID" || "$APP_UUID" != "$DSYM_UUID" ]]; then
  echo "ERROR: dSYM UUID $DSYM_UUID does not match the binary's $APP_UUID."
  exit 1
fi
# And that it covers the FIRMWARE, not just the harness. crosspoint_core is 144
# of the 162 TUs; an archive whose dSYM has only the harness in it is the
# stripped-static-library failure (see ios/CMakeLists.txt STRIP_INSTALLED_PRODUCT).
DSYM_CUS=$(dwarfdump --debug-info "$ARCHIVE/dSYMs/CrossPointX3.app.dSYM" 2>/dev/null            | grep -c DW_TAG_compile_unit || true)
if (( DSYM_CUS < 100 )); then
  echo "ERROR: dSYM carries only $DSYM_CUS compile units — the firmware is missing from it."
  exit 1
fi
echo "  dSYM $APP_UUID, $DSYM_CUS compile units, $(du -sh "$ARCHIVE/dSYMs" | cut -f1)"

say "Export IPA"
rm -rf "$EXPORT_DIR"
EXPORT_OPTIONS="$REPO/ios/ExportOptions.plist"
if [[ $ADHOC -eq 1 ]]; then
  # The manifest URLs live in the export options, so write a copy with them.
  EXPORT_OPTIONS="$REPO/build/ExportOptions-AdHoc.plist"
  sed -e "s|@OTA_URL@|$OTA_URL|g" "$REPO/ios/ExportOptions-AdHoc.plist.in" > "$EXPORT_OPTIONS"
fi
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportOptionsPlist "$EXPORT_OPTIONS" \
  -exportPath "$EXPORT_DIR" \
  "${AUTH[@]}" | tail -5

# Xcode names the IPA after CFBundleName, not the target, so it lands as
# "CrossPoint X3.ipa" -- with a space. Glob rather than assume the target name.
IPA=$(find "$EXPORT_DIR" -maxdepth 1 -name '*.ipa' | head -1)
[[ -n "$IPA" && -f "$IPA" ]] || {
  echo "ERROR: no .ipa in $EXPORT_DIR"; ls -la "$EXPORT_DIR" || true; exit 1; }
echo "IPA: $IPA ($(du -h "$IPA" | cut -f1))"

say "Verify purpose strings"
# The gate itself lives in ios/verify-purpose-strings.sh, shared with the
# TestFlight iOS workflow since 2026-09-05: the workflow carried an older,
# unconditional copy that demanded NSCameraUsageDescription and failed run
# 21 on a key Info.plist.in deliberately omits. One check, two callers.
"$REPO/ios/verify-purpose-strings.sh" "$IPA"

if [[ $ADHOC -eq 1 ]]; then
  say "Stage ad hoc build"
  mkdir -p "$OTA_DIR"
  # Fixed name, because the manifest's appURL names it.
  cp "$IPA" "$OTA_DIR/CrossPointX3.ipa.part" && mv "$OTA_DIR/CrossPointX3.ipa.part" "$OTA_DIR/CrossPointX3.ipa"
  cp "$EXPORT_DIR/manifest.plist" "$OTA_DIR/manifest.plist"
  _icon="$REPO/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
  sips -z 57 57 "$_icon" --out "$OTA_DIR/icon57.png" >/dev/null
  sips -z 512 512 "$_icon" --out "$OTA_DIR/icon512.png" >/dev/null
  _sha=$(git -C "$REPO" rev-parse --short HEAD)
  cat > "$OTA_DIR/index.html" <<HTML
<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><title>CrossPoint X3</title>
<body style="font:20px -apple-system;padding:24px">
<p>CrossPoint X3 $MARKETING_VERSION ($BUILD_NUMBER), ad hoc, commit $_sha, $(date '+%Y-%m-%d %H:%M')</p>
<p><a href="itms-services://?action=download-manifest&amp;url=$OTA_URL/manifest.plist">Install</a></p>
<p style="font-size:15px">Will not install over a TestFlight copy. Deleting the app erases the card and both credentials.</p>
</body>
HTML
  echo "$(date '+%Y-%m-%d %H:%M') build $BUILD_NUMBER $MARKETING_VERSION $_sha" >> "$OTA_DIR/builds.log"
  if curl -s -o /dev/null -f "$OTA_URL/manifest.plist"; then
    echo "  served at $OTA_URL/"
  else
    echo "  WARNING: $OTA_URL/manifest.plist does not answer -- start the server (docs/ad-hoc-install-2026-10-11.md)"
  fi
  notify 4 rocket "CrossPoint X3 $MARKETING_VERSION ($BUILD_NUMBER) ad hoc ready" "$OTA_URL/"
  exit 0
fi

if [[ $UPLOAD -eq 0 ]]; then
  say "Stopping before upload (--no-upload)"
  exit 0
fi

say "Upload to TestFlight"
set +e
OUT=$(xcrun altool --upload-app -f "$IPA" -t ios \
        --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER" 2>&1)
RC=$?
set -e
echo "$OUT"

if [[ $RC -ne 0 ]]; then
  echo
  echo "ERROR: upload failed (rc=$RC)."
  if [[ $RC -eq 19 ]] || echo "$OUT" | grep -q "Apple ID"; then
    echo "  rc 19 has two common causes and altool does not distinguish them:"
    echo "    a) no App Store Connect app record for $BUNDLE_ID — create it at"
    echo "       https://appstoreconnect.apple.com → Apps → + → New App"
    echo "    b) a paid-developer agreement needs re-accepting (the API reports"
    echo "       403 FORBIDDEN.REQUIRED_AGREEMENTS_MISSING_OR_EXPIRED)"
  fi
  if echo "$OUT" | grep -q "90382"; then
    echo "  Error 90382 is the daily upload cap, and it is scoped PER MARKETING"
    echo "  VERSION — do not wait a day. Re-run with a bumped version:"
    echo "      CROSSPOINT_MARKETING_VERSION=$(echo "$MARKETING_VERSION" |
            awk -F. '{printf "%d.%d.%d", $1, $2, $3+1}') $0"
  fi
  notify 4 warning "$APP_NAME upload FAILED (rc=$RC)" \
    "$(echo "$OUT" | grep -m2 -i 'error\|ITMS' || echo 'see terminal for details')"
  exit $RC
fi

# Tag the build so the next run's build number picks up from here, and push the
# tag so remote observers (agents, other machines) can see the upload happened.
BUILD_TAG="${TAG_PREFIX}build-$BUILD_NUMBER"
git -C "$REPO" tag "$BUILD_TAG" 2>/dev/null \
  && echo "tagged $BUILD_TAG"
git -C "$REPO" push origin "$BUILD_TAG" 2>/dev/null \
  && echo "pushed $BUILD_TAG" \
  || echo "tag push failed (non-fatal) — push it later: git push origin $BUILD_TAG"
# Record the marketing version as the new floor (S-043); a no-op when it exists.
VERSION_TAG="${TAG_PREFIX}version-$MARKETING_VERSION"
if ! git -C "$REPO" rev-parse -q --verify "refs/tags/$VERSION_TAG" >/dev/null; then
  git -C "$REPO" tag "$VERSION_TAG" 2>/dev/null \
    && git -C "$REPO" push origin "$VERSION_TAG" 2>/dev/null \
    && echo "tagged and pushed $VERSION_TAG (the new floor)" \
    || echo "version tag push failed (non-fatal) -- push it later: git push origin $VERSION_TAG"
fi

say "Uploaded"
notify 4 rocket "$APP_NAME $MARKETING_VERSION ($BUILD_NUMBER) uploaded" \
  "Watching TestFlight processing; a second ping lands when it is installable."

# MEASURE the processing wait instead of estimating it (owner 2026-08-21:
# "look at testflight times and improve estimates"). The ASC API exposes no
# processed-at timestamp, only the build's current processingState -- so the
# only honest number is a live poll from upload end to VALID. Non-fatal
# throughout: the upload above already succeeded, and a polling failure must
# not turn a green deploy red.
say "TestFlight processing"
UPLOAD_END=$(date +%s)
set +e
# The poll needs PyJWT, and `python3` here is NOT the one an interactive
# shell gets: ~/.zshenv REPLACES PATH (homebrew first, no asdf shim) for every
# zsh script, so this #!/bin/zsh chain resolves /opt/homebrew/bin/python3,
# which has no jwt -- the interpreter the watcher was proved on (build 116)
# was the asdf one, from an agent shell. Every deploy since then ended in
# `ModuleNotFoundError: No module named 'jwt'` after the tag, non-fatal by
# design, so nothing went red and the "installable" ping never fired (owner
# pasted the build-169 tail, 2026-09-03). Probe for an interpreter that can
# import it rather than pinning one path, since which of the three has the
# module is an accident of pip history.
WATCH_PY=""
for candidate in python3 /usr/bin/python3 "$HOME/.asdf/shims/python3" \
                 /opt/homebrew/bin/python3; do
  if command -v "$candidate" >/dev/null 2>&1 \
     && "$candidate" -c 'import jwt' >/dev/null 2>&1; then
    WATCH_PY="$candidate"; break
  fi
done
if [ -z "$WATCH_PY" ]; then
  echo "no python3 with PyJWT on this Mac -- skipping the processing watch" \
       "(pip install pyjwt into one of: $(command -v python3), /usr/bin/python3)"
  false
else
echo "processing watch via $WATCH_PY"
"$WATCH_PY" - "$BUILD_NUMBER" "$UPLOAD_END" "$BUNDLE_ID" <<'PYWATCH'
import jwt, time, json, sys, urllib.request
build, t_up, bundle = sys.argv[1], int(sys.argv[2]), sys.argv[3]
KEY_ID, ISSUER = "92428LY4AJ", "69a6de73-c01e-47e3-e053-5b8c7c11a4d1"
key = open(f"/Users/natebunnyfield/.appstoreconnect/private_keys/AuthKey_{KEY_ID}.p8").read()
def get(path):
    tok = jwt.encode({"iss": ISSUER, "exp": int(time.time()) + 1200,
                      "aud": "appstoreconnect-v1"}, key,
                     algorithm="ES256", headers={"kid": KEY_ID})
    req = urllib.request.Request("https://api.appstoreconnect.apple.com" + path,
                                 headers={"Authorization": f"Bearer {tok}"})
    return json.load(urllib.request.urlopen(req, timeout=30))
app_id = get(f"/v1/apps?filter[bundleId]={bundle}")["data"][0]["id"]
while time.time() - t_up < 2400:  # 40 min ceiling, then give up loudly
    try:
        bs = get(f"/v1/builds?filter[app]={app_id}&filter[version]={build}"
                 "&fields[builds]=processingState")
        state = bs["data"][0]["attributes"]["processingState"] if bs["data"] else "NOT LISTED"
    except Exception as e:
        state = f"poll error {e}"
    mins = (time.time() - t_up) / 60
    print(f"  {mins:5.1f} min  {state}", flush=True)
    if state == "VALID":
        print(f"installable after {mins:.1f} min from upload end")
        sys.exit(0)
    if state in ("INVALID", "FAILED"):
        print(f"processing ended {state} after {mins:.1f} min")
        sys.exit(1)
    time.sleep(30)
print("still not VALID after 40 min -- check TestFlight")
sys.exit(1)
PYWATCH
fi
WATCH_RC=$?
set -e
ELAPSED_MIN=$(( ($(date +%s) - UPLOAD_END) / 60 ))
if [ "$WATCH_RC" -eq 0 ]; then
  notify 4 white_check_mark "$APP_NAME build $BUILD_NUMBER installable" \
    "TestFlight processed it in ${ELAPSED_MIN} min."
else
  notify 4 warning "$APP_NAME build $BUILD_NUMBER: processing unconfirmed" \
    "Not VALID after ${ELAPSED_MIN} min of polling -- check the TestFlight app."
fi
