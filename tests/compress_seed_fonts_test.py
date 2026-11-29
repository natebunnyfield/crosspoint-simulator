#!/usr/bin/env python3
"""tools/compress_seed_fonts.py keeps its output a MIRROR of its input.

The iOS bundler globs the compressed copy in the build directory, not the seed
tree, so anything left behind there ships. Before 2026-11-29 the script only
ever added: a family removed from the seed tree stayed in the copy from the
previous build, and the next deploy either bundled megabytes nobody asked for
or was refused by the configure gate's unclaimed-family check with the source
tree looking perfectly right. Each case below fails against that version.

Fixtures are synthesised in a temp directory; no seed tree, no firmware.
"""

import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

TOOL = Path(__file__).resolve().parent.parent / "tools" / "compress_seed_fonts.py"
FAILS = 0


def check(name, ok, detail=""):
    global FAILS
    print(f"{'PASS' if ok else 'FAIL'}  {name}{'  ' + detail if detail and not ok else ''}")
    if not ok:
        FAILS += 1


def font(path: Path, payload=b"glyphs" * 4000):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(payload)


def run(inp: Path, out: Path, *extra):
    r = subprocess.run([sys.executable, str(TOOL), "--input", str(inp), "--output", str(out),
                        "--quiet", *extra], capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr


def tree(root: Path):
    return sorted(str(p.relative_to(root)) for p in root.rglob("*") if p.is_file())


with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    inp, out = tmp / "seed", tmp / "cpz"
    for fam in ("Alpha", "Beta"):
        font(inp / fam / f"{fam}_12.cpfont")
        font(inp / fam / "2x" / f"{fam}_12.cpfont")
        font(inp / fam / "3x" / f"{fam}_12.cpfont")
    (inp / "Alpha" / "LICENSE.txt").write_text("ofl")

    rc, log = run(inp, out, "--max-tier", "2")
    check("first run succeeds", rc == 0, log)
    check("first run mirrors both families up to the tier",
          tree(out) == ["Alpha/2x/Alpha_12.cpfont", "Alpha/Alpha_12.cpfont", "Alpha/LICENSE.txt",
                        "Beta/2x/Beta_12.cpfont", "Beta/Beta_12.cpfont"], str(tree(out)))
    check("first run prunes nothing", "0 pruned" in log, log)

    # A family leaves the seed tree. Its compressed copy must leave too.
    for p in sorted((inp / "Beta").rglob("*"), reverse=True):
        p.unlink() if p.is_file() else p.rmdir()
    (inp / "Beta").rmdir()
    (out / "Alpha" / "Alpha_12.cpfont.tmp").write_bytes(b"killed mid-write")
    rc, log = run(inp, out, "--max-tier", "2")
    check("second run succeeds", rc == 0, log)
    check("the removed family is gone from the output", not (out / "Beta").exists(), str(tree(out)))
    check("a leftover .tmp is gone", not (out / "Alpha" / "Alpha_12.cpfont.tmp").exists())
    check("the family that stayed is untouched",
          tree(out) == ["Alpha/2x/Alpha_12.cpfont", "Alpha/Alpha_12.cpfont", "Alpha/LICENSE.txt"],
          str(tree(out)))
    check("the summary counts what was pruned", "3 pruned" in log, log)

    # Lowering the tier removes the tier that is no longer wanted.
    rc, log = run(inp, out, "--max-tier", "1")
    check("a tier above --max-tier is pruned",
          tree(out) == ["Alpha/Alpha_12.cpfont", "Alpha/LICENSE.txt"], str(tree(out)))

    # Still incremental: an unchanged run rewrites nothing and prunes nothing.
    before = {p: (out / p).stat().st_mtime_ns for p in tree(out)}
    time.sleep(0.05)
    rc, log = run(inp, out, "--max-tier", "1")
    after = {p: (out / p).stat().st_mtime_ns for p in tree(out)}
    check("an unchanged run touches no file", before == after and "0 written" in log and "0 pruned" in log, log)

    # Overlapping trees are never pruned: the input's own files would look like strays.
    nested_in = out / "nested-seed"
    font(nested_in / "Gamma" / "Gamma_12.cpfont")
    rc, log = run(nested_in, out)
    check("an input inside the output is not pruned", (nested_in / "Gamma" / "Gamma_12.cpfont").exists()
          and (out / "Alpha" / "Alpha_12.cpfont").exists(), log)

    inplace = tmp / "inplace"
    font(inplace / "Delta" / "Delta_12.cpfont")
    rc, log = run(inplace, inplace)
    check("in place: nothing is removed", rc == 0 and tree(inplace) == ["Delta/Delta_12.cpfont"], log)

if FAILS:
    print(f"{FAILS} check(s) failed")
    sys.exit(1)
print("compress_seed_fonts: mirror checks passed")
