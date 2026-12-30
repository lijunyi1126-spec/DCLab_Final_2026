"""Write sim/vec/scenes.mem for tb_physics and sim/vec/expected_trace.txt from the reference model.

Each scene: N_BALLS (22) balls x 8 words (x y vx vy wx wy s active), then psi a b v0 cos_a sin_a nframes.
"""
import math
import os
from constants import *
from snooker_ref import *

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "sim", "vec")


def speed(mps):
    return round(mps * 1000 / 480 * (1 << Q_VEL))


def q16(x):
    return round(x * 65536)


def table_full():
    return [(x, y, 1) for x, y in initial_positions()]


def two(cue, target=None):
    balls = [(0, 0, 0)] * N_BALLS
    balls[0] = (round(cue[0] * MM), round(cue[1] * MM), 1)
    if target:
        balls[1] = (round(target[0] * MM), round(target[1] * MM), 1)
    return balls


SCENES = [
    ("break", table_full(), bam(-1), 0.0, 0.1, 6.0, 700),
    ("stun", two((1000, 889), (1400, 889)), 0, 0.0, 0.0, 2.0, 240),
    ("draw", two((1000, 889), (1400, 889)), 0, 0.0, -0.5, 2.0, 300),
    ("follow", two((1000, 889), (1400, 889)), 0, 0.0, 0.8, 2.0, 300),
    ("cut_side", two((1000, 700), (1600, 900)), bam(18), 0.6, 0.0, 3.0, 300),
    ("corner_pot", two((1000, 1000)), bam(math.degrees(math.atan2(-1000, -1000))), 0.0, 0.0, 3.0, 120),
    ("cushion_side", two((1000, 700)), bam(-60), -0.6, 0.0, 1.2, 240),
    ("jaw_corner_run", two((700, 30)), bam(180), 0.0, 0.0, 2.0, 120),
    ("jaw_corner_spin", two((400, 400)), bam(math.degrees(math.atan2(-380, -340))), 0.5, 0.2, 3.0, 200),
    ("jaw_top_right", two((3000, 1400)), bam(math.degrees(math.atan2(358, 480))), -0.4, -0.2, 4.0, 240),
    ("jaw_mid", two((1500, 500)), bam(math.degrees(math.atan2(-480, 215))), -0.3, 0.0, 3.0, 200),
    ("mid_pot", two((1784.5, 500)), bam(-90), 0.0, 0.0, 2.0, 120),
    ("realistic_spin", two((1000, 700), (1600, 900)), bam(18), 0.6, 0.0, 3.0, 300),
]


def main():
    os.makedirs(ROOT, exist_ok=True)
    words = []
    lines = []
    for idx, (name, balls, psi, a, b, v, frames) in enumerate(SCENES):
        ph = Physics(dict(PARAMS, KSQ=bam(3.0), SPIN_THROW=1) if name == "realistic_spin" else None)
        ph.b = [Ball(x, y, act) for x, y, act in balls]
        for x, y, act in balls:
            words += [x, y, 0, 0, 0, 0, 0, act]
        v0, qa, qb = speed(v), q16(a), q16(b)
        words += [psi, qa, qb, v0, 65536, 0, frames]
        ph.shot(psi, qa, qb, v0)
        for f in range(frames):
            ph.frame()
            for k, q in enumerate(ph.b):
                vals = (q.x, q.y, q.vx, q.vy, q.wx, q.wy, q.s, q.active)
                lines.append(f"{idx} {f} {k} " + " ".join(f"{v & 0xFFFFFFFF:08x}" for v in vals))
        print(f"{name}: {frames} frames, {[e[0][0] for e in ph.events]}")
    with open(os.path.join(ROOT, "scenes.mem"), "w", newline="\n") as fh:
        for w in words:
            fh.write(f"{w & 0xFFFFFFFF:08x}\n")
    with open(os.path.join(ROOT, "expected_trace.txt"), "w", newline="\n") as fh:
        fh.write("\n".join(lines) + "\n")
    with open(os.path.join(ROOT, "scene_names.txt"), "w", newline="\n") as fh:
        fh.write("\n".join(s[0] for s in SCENES) + "\n")
    print("scenes:", len(SCENES), "trace lines:", len(lines))


if __name__ == "__main__":
    main()
