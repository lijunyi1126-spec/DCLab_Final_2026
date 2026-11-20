"""Search the reference model for centre-ball opening shots that pot a coloured ball.

The angle grid is what the cue controller can actually reach: whole counts of 0.1 degree from psi = 0.
Prints each shot with the score the board should show afterwards.
"""
import math
import time
from constants import *
from snooker_ref import *

GAIN_PSI = 1193046
V_SCALE = 2185
LIMIT_S = 240


def run(count, mm_s, to_end):
    ph = Physics()
    ph.shot((count * GAIN_PSI) & 0xFFFFFFFF, 0, 0, mm_s * V_SCALE)
    frames = 0
    while ph.moving() and frames < 2000:
        ph.frame()
        frames += 1
        if not to_end and any(e[0] == "pocket" for e in ph.events):
            break
    return ph, frames


def main():
    t0 = time.time()
    pos = initial_positions()
    cue = pos[0]
    found = []
    for tgt in range(7, 13):
        ang = math.degrees(math.atan2(pos[tgt][1] - cue[1], pos[tgt][0] - cue[0]))
        dist = math.hypot(pos[tgt][0] - cue[0], pos[tgt][1] - cue[1]) / MM
        spread = math.degrees(math.asin(min(1.0, 52.5 / dist)))
        base = round(ang * 10)
        for off in range(-round(spread * 10), round(spread * 10) + 1, 4):
            for mm_s in (2500, 4000):
                if time.time() - t0 > LIMIT_S:
                    break
                ph, _ = run(base + off, mm_s, False)
                pots = [e for e in ph.events if e[0] == "pocket"]
                if not pots or pots[0][1] == 0:
                    continue
                ph, frames = run(base + off, mm_s, True)
                pots = [e for e in ph.events if e[0] == "pocket"]
                score = sum(BALL_VALUE[e[1]] for e in pots)
                cue_pot = any(e[1] == 0 for e in pots)
                found.append((score, base + off, mm_s, frames, [e[1] for e in pots], cue_pot))
                print(f"count={base + off} ({(base + off) / 10:.1f} deg) speed={mm_s} frames={frames} "
                      f"potted={[e[1] for e in pots]} cue_potted={cue_pot} score={score}", flush=True)
    print("search time", round(time.time() - t0), "s; found", len(found))


if __name__ == "__main__":
    main()
