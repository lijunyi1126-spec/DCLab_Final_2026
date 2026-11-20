"""Fixed-point physics reference, written from the design doc for comparison with physics_core.sv.

Every operation order, shift and rounding here mirrors the RTL, so traces must match bit for bit.
"""
from constants import *


def s32(v):
    v &= 0xFFFFFFFF
    return v - (1 << 32) if v & 0x80000000 else v


def s18(v):
    v &= 0x3FFFF
    return v - (1 << 18) if v & 0x20000 else v


def mulq(a, b):
    return s32((s32(a) * s18(b)) >> 16)


def mulraw(a, b):
    return s32(a) * s18(b)


def x25(v):
    return s32((v << 1) + (v >> 1))


def _sat18(v):
    return max(-131072, min(131071, v))


def cordic_vec(a, b):
    """Vectoring with a co-rotated unit vector: returns (K*|v|, cos, sin) with no angle accumulator."""
    a, b = s32(a), s32(b)
    x, y = a << CORDIC_G, b << CORDIC_G
    xb, yb = CORDIC_INV_INT, 0
    if a < 0:
        x, y, xb = -x, -y, -xb
    for i in range(CORDIC_N):
        if y >= 0:
            x, y = x + (y >> i), y - (x >> i)
            xb, yb = xb - (yb >> i), yb + (xb >> i)
        else:
            x, y = x - (y >> i), y + (x >> i)
            xb, yb = xb + (yb >> i), yb - (xb >> i)
    return s32(x >> CORDIC_G), _sat18(xb >> CORDIC_G), _sat18(yb >> CORDIC_G)


def cordic_rot(z):
    """Binary angle (2^32 = one turn) to (cos, sin) in Q16."""
    z = s32(z)
    xb, yb = CORDIC_INV_INT, 0
    if ((z >> 31) & 1) != ((z >> 30) & 1):
        z = s32(z ^ 0x80000000)
        xb = -xb
    for i in range(CORDIC_N):
        if z >= 0:
            xb, yb = xb - (yb >> i), yb + (xb >> i)
            z -= ATAN[i]
        else:
            xb, yb = xb + (yb >> i), yb - (xb >> i)
            z += ATAN[i]
    return _sat18(xb >> CORDIC_G), _sat18(yb >> CORDIC_G)


class Ball:
    __slots__ = ("x", "y", "vx", "vy", "wx", "wy", "s", "active")

    def __init__(self, x=0, y=0, active=0):
        self.x, self.y = x, y
        self.vx = self.vy = self.wx = self.wy = self.s = 0
        self.active = active


class Physics:
    def __init__(self, params=None):
        self.p = dict(PARAMS if params is None else params)
        self.init_table()
        self.events = []

    def init_table(self):
        self.b = [Ball(x, y, 1) for x, y in initial_positions()]

    def shot(self, psi, a, b, v0, cos_a=65536, sin_a=0, ball=0):
        p = self.p
        psi2 = s32(psi - mulq(p["KSQ"], a))
        c, s = cordic_rot(psi)
        c2, s2 = cordic_rot(psi2)
        v = mulq(v0, cos_a)
        vx = mulq(v, c2)
        vy = mulq(v, s2)
        v25 = x25(v0)
        bb = mulq(mulq(v25, b), cos_a)
        t2 = mulq(v25, a)
        aa = mulq(t2, sin_a)
        sp = s32(-mulq(t2, cos_a))
        wx = s32(mulq(bb, c) - mulq(aa, s))
        wy = s32(mulq(bb, s) + mulq(aa, c))
        q = self.b[ball]
        q.vx, q.vy, q.wx, q.wy, q.s = vx, vy, wx, wy, sp

    def moving(self):
        return any(q.active and (q.vx or q.vy or q.wx or q.wy) for q in self.b)

    def _ball_step(self, idx):
        p, q = self.p, self.b[idx]
        q.x = s32(q.x + (q.vx >> 4))
        q.y = s32(q.y + (q.vy >> 4))
        if not (q.vx or q.vy or q.wx or q.wy):
            q.s = 0
            return
        ux, uy = s32(q.vx - q.wx), s32(q.vy - q.wy)
        if ux == 0 and uy == 0:
            mag, cx, cy = cordic_vec(q.vx, q.vy)
            if mulq(mag, INV_K) <= p["KR"]:
                q.vx = q.vy = q.wx = q.wy = 0
            else:
                q.vx = s32(q.vx - mulq(p["KR"], cx))
                q.vy = s32(q.vy - mulq(p["KR"], cy))
                q.wx, q.wy = q.vx, q.vy
        else:
            mag, cx, cy = cordic_vec(ux, uy)
            ks = p["KS"]
            if mulq(mag, INV_K) > (ks << 1) + ks + (ks >> 1):
                fx, fy = mulq(ks, cx), mulq(ks, cy)
                q.vx, q.vy = s32(q.vx - fx), s32(q.vy - fy)
                q.wx, q.wy = s32(q.wx + x25(fx)), s32(q.wy + x25(fy))
            else:
                nx = mulq(s32(5 * q.vx + 2 * q.wx), ONE_7)
                ny = mulq(s32(5 * q.vy + 2 * q.wy), ONE_7)
                q.vx, q.wx, q.vy, q.wy = nx, nx, ny, ny
        if q.s > p["KZ"]:
            q.s -= p["KZ"]
        elif q.s < -p["KZ"]:
            q.s += p["KZ"]
        else:
            q.s = 0
        for rail in range(4):
            self._rail(idx, rail)
        self._jaw(idx)
        if q.x < 0 or q.x > TABLE_W or q.y < 0 or q.y > TABLE_H:
            col = 0 if q.x < TABLE_W // 3 else (2 if q.x > 2 * (TABLE_W // 3) else 1)
            row = 0 if q.y < TABLE_H // 2 else 1
            self.events.append(("pocket", idx, row * 3 + col, q.x, q.y))
            q.active = 0
            q.vx = q.vy = q.wx = q.wy = q.s = 0

    def _rail(self, idx, rail):
        p, q = self.p, self.b[idx]
        mc, mm = p["MOUTH_C"], p["MOUTH_M"]
        y_mouth = q.y < mc or q.y > TABLE_H - mc
        x_mouth = q.x < mc or q.x > TABLE_W - mc or abs(q.x - (TABLE_W >> 1)) < mm
        if rail == 0:
            hit = q.x < RADIUS and q.vx < 0 and not y_mouth
            vn, vt, wn = -q.vx, -q.vy, -q.wx
        elif rail == 1:
            hit = q.x > TABLE_W - RADIUS and q.vx > 0 and not y_mouth
            vn, vt, wn = q.vx, q.vy, q.wx
        elif rail == 2:
            hit = q.y < RADIUS and q.vy < 0 and not x_mouth
            vn, vt, wn = -q.vy, q.vx, -q.wy
        else:
            hit = q.y > TABLE_H - RADIUS and q.vy > 0 and not x_mouth
            vn, vt, wn = q.vy, -q.vx, q.wy
        if not hit:
            return
        jn = mulq(vn, p["EC1"])
        slip = s32(vt + q.s)
        js = min(mulq(abs(slip), TWO_7), mulq(jn, p["MU_C"]))
        j = js if slip >= 0 else -js
        vn2, vt2 = s32(vn - jn), s32(vt - j)
        q.s = s32(q.s - x25(j))
        wn2 = mulq(wn, p["KW"])
        if rail == 0:
            q.x, q.vx, q.vy, q.wx = RADIUS, -vn2, -vt2, -wn2
        elif rail == 1:
            q.x, q.vx, q.vy, q.wx = TABLE_W - RADIUS, vn2, vt2, wn2
        elif rail == 2:
            q.y, q.vy, q.vx, q.wy = RADIUS, -vn2, vt2, -wn2
        else:
            q.y, q.vy, q.vx, q.wy = TABLE_H - RADIUS, vn2, -vt2, wn2
        self.events.append(("cushion", idx, rail, q.x, q.y))

    def _jaw_select(self, q):
        """The one jaw this ball can touch: (centre x, centre y, reach, rail), or None."""
        mc, mm = self.p["MOUTH_C"], self.p["MOUTH_M"]
        left, low = q.x < TABLE_W >> 1, q.y < TABLE_H >> 1
        fx = q.x if left else s32(TABLE_W - q.x)
        fy = q.y if low else s32(TABLE_H - q.y)
        xm = s32(q.x - (TABLE_W >> 1))
        if fy < RADIUS and abs(xm) < mm:
            jx = (TABLE_W >> 1) + (mm if xm >= 0 else -mm)
            return jx, (-JAW_RM if low else TABLE_H + JAW_RM), JAW_RM + RADIUS, 2 if low else 3
        if fy < RADIUS and fx < mc and fx >= fy:
            jx = mc if left else TABLE_W - mc
            return jx, (-JAW_RC if low else TABLE_H + JAW_RC), JAW_RC + RADIUS, 2 if low else 3
        if fx < RADIUS and fy < mc and fy > fx:
            jy = mc if low else TABLE_H - mc
            return (-JAW_RC if left else TABLE_W + JAW_RC), jy, JAW_RC + RADIUS, 0 if left else 1
        return None

    def _jaw(self, idx):
        """Fixed arc: same impulse as a cushion, with the normal running from the arc centre to the ball."""
        p, q = self.p, self.b[idx]
        sel = self._jaw_select(q)
        if sel is None:
            return
        jx, jy, reach, rail = sel
        mag, cx, cy = cordic_vec(s32(q.x - jx), s32(q.y - jy))
        dist = mulq(mag, INV_K)
        if dist >= reach:
            return
        vd = s32(mulq(q.vx, cx) + mulq(q.vy, cy))
        if vd >= 0:
            return
        vn = s32(-vd)
        vt = s32(mulq(q.vx, cy) - mulq(q.vy, cx))
        wn = s32(-s32(mulq(q.wx, cx) + mulq(q.wy, cy)))
        jn = mulq(vn, p["EC1"])
        slip = s32(vt + q.s)
        js = min(mulq(abs(slip), TWO_7), mulq(jn, p["MU_C"]))
        j = js if slip >= 0 else -js
        vn2, vt2 = s32(vn - jn), s32(vt - j)
        q.s = s32(q.s - x25(j))
        dw = s32(mulq(wn, p["KW"]) - wn)
        q.vx = s32(mulq(vn2, -cx) + mulq(vt2, cy))
        q.vy = s32(mulq(vn2, -cy) + mulq(vt2, -cx))
        q.wx = s32(q.wx + mulq(dw, -cx))
        q.wy = s32(q.wy + mulq(dw, -cy))
        push = s32(reach - dist)
        q.x = s32(q.x + mulq(push, cx))
        q.y = s32(q.y + mulq(push, cy))
        self.events.append(("cushion", idx, rail, q.x, q.y))

    def _pair(self, i, j):
        a, b, p = self.b[i], self.b[j], self.p
        if not (a.active and b.active):
            return
        dx, dy = s32(b.x - a.x), s32(b.y - a.y)
        if not (abs(dx) < DIAM and abs(dy) < DIAM):
            return
        mag, cx, cy = cordic_vec(dx, dy)
        if mulq(mag, INV_K) >= DIAM:
            return
        rvx, rvy = s32(a.vx - b.vx), s32(a.vy - b.vy)
        if s32(mulq(rvx, cx) + mulq(rvy, cy)) <= 0:
            return
        lo, hi = 0, 64
        for _ in range(6):
            mid = (lo + hi) >> 1
            ddx = s32(dx + mulq(rvx >> 4, mid << 10))
            ddy = s32(dy + mulq(rvy >> 4, mid << 10))
            if mulraw(ddx >> 6, ddx >> 6) + mulraw(ddy >> 6, ddy >> 6) < DIAM2_Q20:
                lo = mid
            else:
                hi = mid
        h = hi << 10
        a.x = s32(a.x - mulq(a.vx >> 4, h))
        a.y = s32(a.y - mulq(a.vy >> 4, h))
        b.x = s32(b.x - mulq(b.vx >> 4, h))
        b.y = s32(b.y - mulq(b.vy >> 4, h))
        mag, cx, cy = cordic_vec(s32(b.x - a.x), s32(b.y - a.y))
        dist = mulq(mag, INV_K)
        if dist < DIAM:
            push = (DIAM - dist) >> 1
            a.x = s32(a.x - mulq(push, cx))
            a.y = s32(a.y - mulq(push, cy))
            b.x = s32(b.x + mulq(push, cx))
            b.y = s32(b.y + mulq(push, cy))
        vn = s32(mulq(rvx, cx) + mulq(rvy, cy))
        if vn <= 0:
            return
        jn = mulq(vn, p["EB_HALF"])
        tx, ty = -cy, cx
        vt = s32(mulq(rvx, tx) + mulq(rvy, ty))
        slip = s32(vt + a.s + b.s) if p["SPIN_THROW"] else vt
        js = min(mulq(abs(slip), ONE_7), mulq(jn, p["MU_B"]))
        jt = js if slip >= 0 else -js
        ix = s32(mulq(jn, cx) + mulq(jt, tx))
        iy = s32(mulq(jn, cy) + mulq(jt, ty))
        a.vx, a.vy = s32(a.vx - ix), s32(a.vy - iy)
        b.vx, b.vy = s32(b.vx + ix), s32(b.vy + iy)
        a.s = s32(a.s - x25(jt))
        b.s = s32(b.s - x25(jt))
        self.events.append(("ball", i, j, a.x, a.y, b.x, b.y))

    def substep(self):
        for i in range(N_BALLS):
            if self.b[i].active:
                self._ball_step(i)
        for i in range(N_BALLS - 1):
            for j in range(i + 1, N_BALLS):
                self._pair(i, j)

    def frame(self):
        for _ in range(SUBSTEPS):
            self.substep()
