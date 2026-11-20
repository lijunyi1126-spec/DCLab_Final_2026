"""Compare sim/out/rtl_trace.txt with sim/vec/expected_trace.txt; report the first differing frame and ball."""
import os
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "sim")
FIELDS = ["x", "y", "vx", "vy", "wx", "wy", "s", "active"]


def main():
    exp = open(os.path.join(ROOT, "vec", "expected_trace.txt")).read().split("\n")
    got = open(os.path.join(ROOT, "out", "rtl_trace.txt")).read().split("\n")
    exp = [l for l in exp if l.strip()]
    got = [l for l in got if l.strip()]
    if len(exp) != len(got):
        print(f"LINE COUNT DIFFERS: expected {len(exp)} rtl {len(got)}")
    bad = 0
    first = {}
    for e, g in zip(exp, got):
        if e != g:
            bad += 1
            scene = e.split()[0]
            first.setdefault(scene, (e, g))
    print(f"compared {min(len(exp), len(got))} lines, {bad} differ")
    for scene, (e, g) in first.items():
        ef, gf = e.split(), g.split()
        diff = [FIELDS[i] for i in range(8) if ef[3 + i] != gf[3 + i]]
        print(f"  {scene}: first diff frame {ef[1]} ball {ef[2]} fields {diff}")
        print(f"    exp {e}\n    rtl {g}")
    ok = bad == 0 and len(exp) == len(got)
    print("TRACE MATCH" if ok else "TRACE MISMATCH")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
