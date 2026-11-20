"""Measure ball positions in captured frames and compare with the doc's camera formulas (floating point).

Run tb_system first. Each ball's u, top edge and half width must be within the tolerance.
"""
import math
import os
import sys
import numpy as np
from PIL import Image
from constants import *

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "sim", "out")


def load(name):
    return np.asarray(Image.open(os.path.join(ROOT, name + ".png")).convert("RGB")).astype(int)


def expected_low(x, y, cue, psi_deg):
    cam = CAM_LOW
    f = focal(cam["fov"])
    th = math.radians(cam["theta"])
    c, s = math.cos(math.radians(psi_deg)), math.sin(math.radians(psi_deg))
    cx, cy = cue[0] - cam["back"] * c, cue[1] - cam["back"] * s
    dx, dy = x - cx, y - cy
    fwd, lat = dx * c + dy * s, dx * s - dy * c
    R = RADIUS / MM
    zc = fwd * math.cos(th) + (cam["h"] - R) * math.sin(th)
    return SCREEN_W / 2 + lat * f / zc, SCREEN_H / 2 + f * ((cam["h"] - R) * math.cos(th) - fwd * math.sin(th)) / zc, R * f / zc


def expected_top(x, y):
    f = focal(CAM_TOP["fov"])
    s = f / CAM_TOP["h"]
    return SCREEN_W / 2 + (x - 1784.5) * s, SCREEN_H / 2 - (y - 889) * s, RADIUS / MM * s


def measure(img, mask_fn, box, min_row):
    """Return centre u, top edge v and half width of a ball; rows narrower than min_row (aim line) are ignored."""
    u0, v0, u1, v1 = box
    sub = img[v0:v1, u0:u1]
    mask = mask_fn(sub[:, :, 0], sub[:, :, 1], sub[:, :, 2])
    rows = np.nonzero(mask.sum(axis=1) >= min_row)[0]
    if len(rows) == 0:
        return None
    mask = mask[rows[0]:]
    us = np.nonzero(mask.any(axis=0))[0]
    return (us.min() + us.max()) / 2 + u0, rows[0] + v0 - 0.5, (us.max() - us.min() + 1) / 2


fails = 0


def check(label, got, exp, tol):
    """The underside of a ball is dark and escapes the colour mask, so the lit top edge is compared."""
    global fails
    top_exp = exp[1] - exp[2]
    if got is None:
        print(f"FAIL  {label}: not found, expected u={exp[0]:.1f} top={top_exp:.1f}")
        fails += 1
        return
    ok = abs(got[0] - exp[0]) <= tol and abs(got[1] - top_exp) <= tol and abs(got[2] - exp[2]) <= tol
    print(f"{'PASS' if ok else 'FAIL'}  {label}: u {got[0]:.1f}/{exp[0]:.1f}  top {got[1]:.1f}/{top_exp:.1f}  r {got[2]:.1f}/{exp[2]:.1f}")
    fails += 0 if ok else 1


def box_around(exp, pad):
    return (max(0, int(exp[0] - exp[2] - pad)), max(0, int(exp[1] - exp[2] - pad)),
            min(SCREEN_W, int(exp[0] + exp[2] + pad)), min(SCREEN_H, int(exp[1] + exp[2] + pad)))


pos = {n: (p[0] / MM, p[1] / MM) for n, p in zip(range(N_BALLS), initial_positions())}
is_blue = lambda r, g, b: (b > 90) & (b > 2 * r) & (b > g + 30)
is_yellow = lambda r, g, b: (r > 120) & (g > 100) & (b < 110) & (g > b + 40)
is_white = lambda r, g, b: (r > 110) & (g > 110) & (b > 100)
is_brown = lambda r, g, b: (r > g + 25) & (g >= b) & (r > 60)

low = load("f1_low_aim")
cue = pos[0]
for name, idx, fn in (("low cue", 0, is_white), ("low blue", 10, is_blue),
                      ("low yellow", 7, is_yellow), ("low brown", 9, is_brown)):
    exp = expected_low(pos[idx][0], pos[idx][1], cue, 0.0)
    check(name, measure(low, fn, box_around(exp, 3), 5), exp, 1.5)

top = load("f2_top_aim")
for name, idx, fn in (("top blue", 10, is_blue), ("top yellow", 7, is_yellow), ("top brown", 9, is_brown)):
    exp = expected_top(pos[idx][0], pos[idx][1])
    check(name, measure(top, fn, box_around(exp, 1), 1), exp, 1.5)

print("FAILS:", fails)
sys.exit(1 if fails else 0)
