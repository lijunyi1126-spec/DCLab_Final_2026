"""Expected prediction lines from the reference model, printed in the tb_system PRED format.

Stop rules follow doc 5.2: segment 1 ends at the cue ball's first event, segment 2 at the first event of
the ball it hit. Run with the same ball positions as tb_system.
"""
from constants import *
from snooker_ref import *

V_PRED = 13107200


def predict(balls, psi):
    ph = Physics()
    ph.b = [Ball(x, y, a) for x, y, a in balls]
    s1 = (ph.b[0].x, ph.b[0].y)
    ph.shot(psi, 0, 0, V_PRED)
    e1 = s2 = e2 = None
    tgt = None
    n = 0
    seen = 0
    while n < 8000:
        ph.substep()
        n += 1
        done = False
        for ev in ph.events[seen:]:
            if tgt is None and e1 is None:
                if ev[0] == "ball" and ev[1] == 0:
                    e1 = (ev[3], ev[4])
                    s2 = (ev[5], ev[6])
                    tgt = ev[2]
                elif ev[0] != "ball" and ev[1] == 0:
                    e1 = (ev[3], ev[4])
                    done = True
            elif tgt is not None and e2 is None:
                if ev[0] == "ball" and tgt in (ev[1], ev[2]):
                    e2 = (ev[3], ev[4]) if ev[1] == tgt else (ev[5], ev[6])
                    done = True
                elif ev[0] != "ball" and ev[1] == tgt:
                    e2 = (ev[3], ev[4])
                    done = True
        seen = len(ph.events)
        if done:
            break
        q = ph.b[0] if tgt is None else ph.b[tgt]
        if not q.active or not (q.vx or q.vy or q.wx or q.wy):
            if tgt is None:
                e1 = (q.x, q.y)
            else:
                e2 = (q.x, q.y)
            break
    out = [f"psub={n}"]
    for s, e in ((s1, e1), (s2, e2)):
        if s is None:
            out.append("seg none")
            continue
        mag, c, sn = cordic_vec(e[0] - s[0], e[1] - s[1])
        out.append(f"{s[0]} {s[1]} {c} {sn} {mulq(mag, INV_K)}")
    return " | ".join(out)


full = [(x, y, 1) for x, y in initial_positions()]
print("break", predict(full, 0))
pot = list(full)
pot[0] = (3100 << 16, 1309 << 16, 1)
pot[1] = (3300 << 16, 1509 << 16, 1)
print("pot", predict(pot, 0x20000000))
