"""Sanity checks of the reference model against classic snooker behaviour (doc section 1.9)."""
import math
from constants import *
from snooker_ref import *


def scene(cue, target=None):
    ph = Physics()
    for q in ph.b:
        q.active = 0
    ph.b[0] = Ball(round(cue[0] * MM), round(cue[1] * MM), 1)
    if target:
        ph.b[1] = Ball(round(target[0] * MM), round(target[1] * MM), 1)
    return ph


def run(ph, limit=3000):
    n = 0
    while ph.moving() and n < limit:
        ph.frame()
        n += 1
    return n


def speed(mps):
    return round(mps * 1000 / 480 * (1 << Q_VEL))


def pos(q):
    return q.x / MM, q.y / MM


fails = 0


def check(name, ok, detail):
    global fails
    print(f"{'PASS' if ok else 'FAIL'}  {name}: {detail}")
    fails += 0 if ok else 1


# Unit vector accuracy of the co-rotating CORDIC.
worst = 0
for k in range(720):
    ang = math.radians(k / 2 + 0.1)
    x, y = round(1e6 * math.cos(ang)), round(1e6 * math.sin(ang))
    mag, c, s = cordic_vec(x, y)
    err = abs((math.atan2(s, c) - ang + math.pi) % (2 * math.pi) - math.pi)
    worst = max(worst, err)
check("CORDIC direction", math.degrees(worst) < 0.01, f"worst {math.degrees(worst):.5f} deg")
c, s = cordic_rot(bam(30))
check("CORDIC rotate", abs(c / 65536 - math.cos(math.radians(30))) < 5e-4 and abs(s / 65536 - 0.5) < 5e-4,
      f"cos {c/65536:.5f} sin {s/65536:.5f}")

# b = 0.4 starts in pure rolling, so slip is gone within one substep.
ph = scene((800, 889))
ph.shot(0, 0, round(0.4 * 65536), speed(2.0))
ph.substep()
q = ph.b[0]
check("natural roll", q.vx == q.wx and q.vy == q.wy, f"v={q.vx} w={q.wx}")

# Stun, draw and follow on a straight full-ball hit.
results = {}
for name, b in (("stun", 0.0), ("draw", -0.5), ("follow", 0.8)):
    ph = scene((1000, 889), (1400, 889))
    ph.shot(0, 0, round(b * 65536), speed(3.0))
    run(ph)
    hit = next(e for e in ph.events if e[0] == "ball")
    results[name] = (pos(ph.b[0])[0] - hit[3] / MM, pos(ph.b[1])[0])
stun, draw, follow = results["stun"][0], results["draw"][0], results["follow"][0]
check("draw goes back", draw < -100, f"cue moved {draw:.1f} mm after contact")
check("follow goes on", follow > 100, f"cue moved {follow:.1f} mm after contact")
check("stun order", draw < stun < follow, f"draw {draw:.1f} < stun {stun:.1f} < follow {follow:.1f}")

# Stun, measured right at contact: the spin picked up on the way is small, so the cue ball nearly stops.
ph = scene((1000, 889), (1400, 889))
ph.shot(0, 0, 0, speed(6.0))
before = 0
while not any(e[0] == "ball" for e in ph.events):
    before = ph.b[0].vx
    ph.substep()
check("stun stops cue at contact", abs(ph.b[0].vx) < 0.05 * before, f"cue speed {ph.b[0].vx/before*100:.1f}% of incoming")
check("stun passes speed to target", ph.b[1].vx > 0.9 * before, f"target speed {ph.b[1].vx/before*100:.1f}% of incoming")

# 30 degree rule: rolling cue ball, half-ball hit, no throw.
params = dict(PARAMS, MU_B=0)
ph = Physics(params)
for q in ph.b:
    q.active = 0
ph.b[0] = Ball(round(500 * MM), round(889 * MM), 1)
ph.b[1] = Ball(round(1500 * MM), round((889 + 26.25) * MM), 1)
ph.shot(0, 0, round(0.4 * 65536), speed(2.5))
while not any(e[0] == "ball" for e in ph.events):
    ph.substep()
tgt_ang = abs(math.degrees(math.atan2(ph.b[1].vy, ph.b[1].vx)))
for _ in range(8 * 150):
    ph.substep()
    cue = ph.b[0]
    if abs(cue.vx - cue.wx) < 200 and abs(cue.vy - cue.wy) < 200:
        break
cue_ang = abs(math.degrees(math.atan2(cue.vy, cue.vx)))
check("half ball target", abs(tgt_ang - 30) < 1.0, f"target {tgt_ang:.2f} deg (theory 30)")
check("30 degree rule", 25 < cue_ang < 37, f"cue {cue_ang:.2f} deg after rolling resumes")

# Straight potting: ball goes through the corner mouth and scores once.
ph = scene((1000, 1000))
ph.shot(bam(math.degrees(math.atan2(-1000, -1000))), 0, 0, speed(3.0))
run(ph)
pockets = [e for e in ph.events if e[0] == "pocket"]
check("corner pot", len(pockets) == 1 and pockets[0][2] == 0 and not ph.b[0].active, str(pockets[:1]))

# Rounded jaws (doc 3.3).
ph = scene((1784.5, 600))
ph.shot(bam(-90), 0, 0, speed(2.0))
run(ph)
pockets = [e for e in ph.events if e[0] == "pocket"]
check("middle pot", len(pockets) == 1 and pockets[0][2] == 1, str(pockets[:1]))

# Running close along the cushion the near arc bends away, so the ball meets the far jaw of the corner.
ph = scene((700, 27))
ph.shot(bam(180), 0, 0, speed(2.0))
while ph.moving() and not any(e[0] == "cushion" for e in ph.events):
    ph.substep()
hit = next(e for e in ph.events if e[0] == "cushion")
reach = (JAW_RC + RADIUS) / MM
dist = math.hypot(hit[3] / MM + 100, hit[4] / MM - 102)
check("far jaw contact", abs(hit[3] / MM - 1.5) < 2 and hit[2] == 0, f"x={hit[3]/MM:.1f} mm rail={hit[2]}")
check("jaw position", abs(dist - reach) < 0.01, f"distance from arc centre {dist:.3f}, reach {reach:.3f}")

# Hitting the near arc head on throws the ball back out, away from the pocket.
ph = scene((400, 400))
ph.shot(bam(math.degrees(math.atan2(-380, -340))), 0, 0, speed(2.0))
while ph.moving() and not any(e[0] == "cushion" for e in ph.events):
    ph.substep()
hit = next(e for e in ph.events if e[0] == "cushion")
dist = math.hypot(hit[3] / MM - 102, hit[4] / MM + 100)
check("near jaw contact", hit[3] < 102 * MM and abs(dist - reach) < 0.01 and ph.b[0].vy > 0,
      f"x={hit[3]/MM:.1f} y={hit[4]/MM:.1f} vy={ph.b[0].vy}")

# The opening is 86 mm: on the line through the middle of the mouth the ball drops, well off it the jaw refuses.
results = []
for off in (0, 50):
    ph = scene((600 + off, 600 - off))
    ph.shot(bam(math.degrees(math.atan2(-(600 - off), -(600 + off)) if off == 0 else math.atan2(-(600 - off) - off, -(600 + off) + off))), 0, 0, speed(3.0))
    run(ph)
    results.append(any(e[0] == "pocket" for e in ph.events))
check("corner mouth accepts and refuses", results[0] and not results[1], str(results))

# Energy: a cushion or a jaw cannot speed a ball up.
ok = True
hits = 0
ph = scene((1000, 300))
ph.shot(bam(math.degrees(math.atan2(-300, -930))), 0, 0, speed(3.0))
while ph.moving():
    s0 = math.hypot(ph.b[0].vx, ph.b[0].vy)
    n0 = len(ph.events)
    ph.substep()
    if len(ph.events) > n0 and ph.events[-1][0] == "cushion":
        hits += 1
        ok = ok and math.hypot(ph.b[0].vx, ph.b[0].vy) <= s0 * 1.0001
check("cushion and jaw lose speed", ok and hits > 0, f"{hits} contacts")

# Game rule: spin and power must not move the pot line. Cue ball and object ball leave the same way for all of them.
def first_contact(a, b, v, params=None):
    ph = Physics(params)
    for q in ph.b:
        q.active = 0
    ph.b[0] = Ball(round(1000 * MM), round(500 * MM), 1)
    ph.b[1] = Ball(round(1600 * MM), round(650 * MM), 1)
    ang = math.degrees(math.atan2(150 + 20, 600))
    ph.shot(bam(ang), round(a * 65536), round(b * 65536), speed(v))
    start = math.degrees(math.atan2(ph.b[0].vy, ph.b[0].vx))
    while not any(e[0] == "ball" for e in ph.events):
        ph.substep()
    return start, math.degrees(math.atan2(ph.b[1].vy, ph.b[1].vx)), ang


base = first_contact(0.0, 0.0, 3.0)
worst_cue = worst_obj = 0.0
for a in (-0.8, -0.4, 0.0, 0.4, 0.8):
    for b in (-0.5, 0.0, 0.5):
        for v in (1.0, 2.5, 6.0):
            cue, obj, ang = first_contact(a, b, v)
            worst_cue = max(worst_cue, abs(cue - ang))
            worst_obj = max(worst_obj, abs(obj - base[1]))
check("cue ball leaves along the aim line", worst_cue < 0.01, f"worst {worst_cue:.4f} deg")
check("object ball line ignores spin and power", worst_obj < 0.1, f"worst {worst_obj:.4f} deg")

real = dict(PARAMS, KSQ=bam(3.0), SPIN_THROW=1)
cue, obj, ang = first_contact(0.8, 0.0, 2.5, real)
check("realistic settings still deflect", abs(cue - ang) > 1.0 and abs(obj - base[1]) > 0.1,
      f"cue off by {abs(cue - ang):.2f} deg, object off by {abs(obj - base[1]):.2f} deg")

# Side spin changes the rebound angle off a cushion.
angles = {}
for name, a in (("none", 0.0), ("left", 0.6), ("right", -0.6)):
    ph = scene((1000, 700))
    ph.shot(bam(-60), round(a * 65536), 0, speed(1.2))
    while not any(e[0] == "cushion" for e in ph.events) and ph.moving():
        ph.substep()
    angles[name] = math.degrees(math.atan2(ph.b[0].vy, ph.b[0].vx))
check("side spin rebound", angles["left"] != angles["right"], str({k: round(v, 1) for k, v in angles.items()}))

# Break shot finishes and stays on the table.
ph = Physics()
ph.shot(bam(-1), 0, round(0.1 * 65536), speed(6.0))
n = run(ph)
inside = all((not q.active) or (0 <= q.x <= TABLE_W and 0 <= q.y <= TABLE_H) for q in ph.b)
check("break terminates", not ph.moving() and inside, f"{n} frames, {len(ph.events)} events")

print("FAILS:", fails)
raise SystemExit(1 if fails else 0)
