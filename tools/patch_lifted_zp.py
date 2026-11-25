#!/usr/bin/env python3
"""Zero-product float forms at the Edge Geometry sites where the lean RZ fm/fnms take their fix-up most of the time.

Edge normalises vectors with frsqest + fi; for a zero-length vector that gives an extended-range word (frsqest of
0 has biased exponent 255), and the following multiplies are 0 x extended: the host gives NaN, so the lean RZ
form (spu__rzl_fm / spu__rzl_fma) takes its fix-up branch. A Blighttown profile had 27% of CF8's samples in
those fix-up blocks, reached from the 8 spu_fm at the top of its loop, and 7% of 4D68's from one spu_fnms. The
spu_fm_zp / spu_fnms_zp forms (spu_helpers.h) give zero-product lanes in line, bit for bit what the fix-up
gives; on data without zero factors they cost a few instructions more, so they go only to the listed sites.

Sites are chosen by exact match of the (region-patched, register-local) statement inside the named function, and
each must match exactly once there; a site that is not found is reported and left alone (it only costs speed).
Run after patch_lifted_regions.py (mac/setup.sh lift). Idempotent.

    python tools/patch_lifted_zp.py port/spu/job_F78892CDA94E44F0/spu_recomp.c
"""
import re
import sys
from pathlib import Path

MARK = "/* patch_lifted_zp */"
SITES = {
    # CF8: the 8 multiplies by the splatted fi(rsqrt) result at the top of the loop (block 0xCF8)
    "00000CF8": [
        "r13 = spu_fm(r16, r6);", "r16 = spu_fm(r17, r5);", "r18 = spu_fm(r38, r4);", "r79 = spu_fm(r37, r3);",
        "r78 = spu_fm(r39, r41);", "r77 = spu_fm(r40, r2);", "r76 = spu_fm(r42, r17);", "r15 = spu_fm(r43, r10);",
    ],
    # 4D68: the fnms that produces r90 (r8 an and-mask)
    "00004D68": ["r90 = spu_fnms(r8, r70, r3);"],
}
FN_RE = re.compile(r"^void \w+_spu_func_([0-9A-F]+)\(spu_context\* ctx\) \{\s*$")


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    src = Path(sys.argv[1])
    text = src.read_text()
    if MARK in text:
        print("patch_lifted_zp: already applied")
        return 0
    lines = text.split("\n")
    spans, cur = {}, None
    for i, ln in enumerate(lines):
        m = FN_RE.match(ln)
        if m:
            cur = m.group(1); spans[cur] = [i, None]
        elif cur is not None and ln == "}":
            spans[cur][1] = i; cur = None
    n = 0
    for fn, stmts in SITES.items():
        if fn not in spans or spans[fn][1] is None:
            print(f"patch_lifted_zp: function {fn} not found, its sites skipped", file=sys.stderr)
            continue
        a, b = spans[fn]
        for st in stmts:
            hits = [i for i in range(a + 1, b) if lines[i].strip() == st]
            if len(hits) != 1:
                print(f"patch_lifted_zp: {fn}: '{st}' found {len(hits)} times, left alone", file=sys.stderr)
                continue
            i = hits[0]
            new = re.sub(r"\bspu_(fm|fma|fms|fnms)\(", r"spu_\1_zp(", lines[i], count=1)
            lines[i] = new + " " + MARK
            n += 1
            print(f"patch_lifted_zp: {fn} line {i + 1}: {new.strip()}")
    src.write_text("\n".join(lines))
    print(f"patch_lifted_zp: {n} site(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
