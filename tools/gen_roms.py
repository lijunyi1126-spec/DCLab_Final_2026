"""Generate rtl/gen/snooker_gen_pkg.sv and the .mem ROM images.

ROM A (two per scanline, half a line apart): {valid, t Q16 [23:0], F Q16 [31:0]}; address {top, v}.
ROM B (fwd -> projection, low camera): see the field list in `rom_b`.
Shade ROM: {bounce[3:0], spec[7:0], diffuse[7:0]}; address {top, ty[5:0], tx[5:0]}.
"""
import math
import os
import random
from constants import *

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "rtl", "gen")


def clamp(v, lo, hi):
    return max(lo, min(hi, v))


def fld(v, bits):
    return int(v) & ((1 << bits) - 1)


def srgb_lin(c):
    c /= 255.0
    lin = c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    return clamp(round(lin * 1023), 0, 1023)


def color(r, g, b):
    return (srgb_lin(r), srgb_lin(g), srgb_lin(b))


def write_mem(name, words, digits):
    with open(os.path.join(ROOT, name), "w", newline="\n") as f:
        for w in words:
            f.write(f"{w:0{digits}x}\n")


def rom_a(offset):
    out = []
    for top in (0, 1):
        cam = CAM_TOP if top else CAM_LOW
        f = focal(cam["fov"])
        th = math.radians(cam["theta"])
        for line in range(1024):
            if line >= SCREEN_H:
                out.append(0)
                continue
            v = line + offset - SCREEN_H / 2
            den = v * math.cos(th) + f * math.sin(th)
            valid = 0
            t = big_f = 0.0
            if den > 1e-3:
                t = cam["h"] / den
                big_f = t * (f * math.cos(th) - v * math.sin(th))
                valid = 1 if big_f < 9000.0 and t < 200.0 else 0
            word = (valid << 56) | (fld(round(t * 65536) if valid else 0, 24) << 32) | fld(round(big_f * 65536) if valid else 0, 32)
            out.append(word)
    return out


def rom_b():
    """{a_s Q4[9:0], rsv Q4[11:0], vs Q4[14:0], inv Q8[13:0], r Q4[11:0], s Q14[17:0], vc Q4[14:0], valid}."""
    cam = CAM_LOW
    f = focal(cam["fov"])
    h = cam["h"]
    th = math.radians(cam["theta"])
    R = RADIUS / MM
    ct, st = math.cos(th), math.sin(th)

    def v_ground(fwd):
        return SCREEN_H / 2 + f * (h * ct - fwd * st) / (fwd * ct + h * st)

    out = []
    for i in range(ROMB_DEPTH):
        fwd = i * ROMB_STEP_MM + ROMB_STEP_MM / 2
        zc = fwd * ct + (h - R) * st
        if zc < NEAR_CLIP:
            out.append(0)
            continue
        vc = SCREEN_H / 2 + f * ((h - R) * ct - fwd * st) / zc
        if vc >= SCREEN_H + 25:   # ball centre below the screen: too close to the camera to draw
            out.append(0)
            continue
        s = f / zc
        r = R * s
        inv = 32.0 / r
        vs = min(v_ground(fwd), 1000.0)
        s0 = f / (fwd * ct + h * st)
        rate = abs(v_ground(fwd + 1) - v_ground(fwd - 1)) / 2
        ratio = s0 / max(rate, 1e-3)       # horizontal over vertical scale of a ground circle
        a_s = clamp(ratio * ratio, 1.0, 63.0)
        rs = 1.375 * r
        rsv = rs / math.sqrt(a_s)
        w = 0
        pos = 0
        for val, bits in (
            (1, 1), (round(vc * 16), 15), (min(round(s * 16384), 131071), 18), (min(round(r * 16), 4095), 12),
            (min(round(inv * 256), 16383), 14), (round(vs * 16), 15), (min(round(rsv * 16) + 8, 4095), 12),
            (round(a_s * 16), 10),
        ):
            w |= fld(val, bits) << pos
            pos += bits
        out.append(w)
    return out


def rom_shade():
    out = []
    for top in (0, 1):
        el = math.radians(CAM_TOP["theta"] if top else CAM_LOW["theta"])
        # Screen axes in world terms: right = (1,0,0); screen up and view (towards camera).
        view = (0.0, -math.cos(el), math.sin(el))
        up = (0.0, math.sin(el), math.cos(el))
        lamp = (0.0, 0.0, 1.0)
        half = [view[i] + lamp[i] for i in range(3)]
        hl = math.sqrt(sum(c * c for c in half))
        half = [c / hl for c in half]
        for ty in range(64):
            for tx in range(64):
                nx = (tx + 0.5 - 32) / 32
                ny = -(ty + 0.5 - 32) / 32           # texture y grows downwards on screen
                rr = nx * nx + ny * ny
                nz = math.sqrt(max(0.0, 1.0 - min(rr, 1.0)))
                n = [nx if i == 0 else 0.0 for i in range(3)]
                n = [n[i] + ny * up[i] + nz * view[i] for i in range(3)]
                ndl = max(0.0, sum(n[i] * lamp[i] for i in range(3)))
                diff = 0.16 + 0.84 * ndl
                ndh = max(0.0, sum(n[i] * half[i] for i in range(3)))
                spec = 0.85 * ndh ** 90 + 0.20 * ndh ** 16
                fres = (1.0 - nz) ** 4 * 0.20
                bounce = max(0.0, -n[2]) * 0.55
                word = (fld(clamp(round(bounce * 15), 0, 15), 4) << 16)
                word |= fld(clamp(round((spec + fres) * 255), 0, 255), 8) << 8
                word |= fld(clamp(round(diff * 255), 0, 255), 8)
                out.append(word)
    return out


def rom_light():
    lx = []
    for i in range(64):
        xmm = i * 64 - 200.0
        d = (xmm - 1784.5) / 2100.0
        lx.append(clamp(round(255 * (1.0 - 0.19 * d * d * 2.2)), 205, 255))
    ly = []
    for i in range(64):
        ymm = i * 64 - 200.0
        d = (ymm - 889.0) / 1150.0
        ly.append(clamp(round(255 * (1.0 - 0.15 * d * d * 2.0)), 205, 255))
    return lx, ly


def rom_noise():
    rng = random.Random(1234)
    return [rng.randrange(16) for _ in range(64 * 64)]


def rom_gamma():
    out = []
    for i in range(1024):
        lin = i / 1023.0
        s = 12.92 * lin if lin <= 0.0031308 else 1.055 * lin ** (1 / 2.4) - 0.055
        out.append(clamp(round(s * 255), 0, 255))
    return out


def gen_pkg():
    pos = initial_positions()
    cols = [
        color(235, 232, 220), color(190, 18, 22), color(235, 196, 30), color(16, 120, 60),
        color(120, 66, 30), color(22, 62, 170), color(240, 130, 170), color(22, 22, 26),
    ]
    mats = dict(
        FELT=color(46, 156, 92), LINE=color(215, 235, 215), RAIL_TOP=color(18, 84, 46),
        WOOD=color(112, 62, 30), BRASS=color(200, 160, 80), FLOOR=color(144, 238, 144), WALL=color(135, 206, 235),
        AIM=color(240, 240, 240), PRED1=color(250, 230, 90), PRED2=color(120, 220, 250), STICK=color(190, 140, 80),
        TIP=color(70, 110, 220), HUD=color(240, 240, 240), MINI=color(20, 70, 44), MINIB=color(150, 150, 150),
        CAMDOT=color(250, 230, 60),
    )
    side, lining = color(34, 120, 72), color(96, 62, 38)
    cl = CAM_LOW
    ct = CAM_TOP
    k1_low = round((cl["h"] - CUSHION_H) / cl["h"] * 65536)
    k1_top = round((ct["h"] - CUSHION_H) / ct["h"] * 65536)
    f_top = focal(ct["fov"])
    s_top = f_top / ct["h"]
    r_top = RADIUS / MM * s_top
    L = []
    w = L.append
    w("// Generated by tools/gen_roms.py. Do not edit.")
    w("package snooker_gen_pkg;")
    w(f"  localparam int CORDIC_N = {CORDIC_N};")
    w(f"  localparam int CORDIC_G = {CORDIC_G};")
    w(f"  localparam int CORDIC_W = {CORDIC_W};")
    w(f"  localparam logic signed [39:0] CORDIC_INV = 40'sd{CORDIC_INV_INT};")
    w(f"  localparam logic signed [17:0] INV_K = 18'sd{INV_K};")
    w(f"  localparam logic signed [17:0] ONE_7 = 18'sd{ONE_7};")
    w(f"  localparam logic signed [17:0] TWO_7 = 18'sd{TWO_7};")
    atan = ", ".join(f"32'd{a}" for a in ATAN)
    w(f"  localparam logic [31:0] ATAN [{CORDIC_N}] = '{{{atan}}};")
    xs = ", ".join(f"32'sd{p[0]}" for p in pos)
    ys = ", ".join(f"32'sd{p[1]}" for p in pos)
    w(f"  localparam logic signed [31:0] INIT_X [{N_BALLS}] = '{{{xs}}};")
    w(f"  localparam logic signed [31:0] INIT_Y [{N_BALLS}] = '{{{ys}}};")
    vals = ", ".join(f"4'd{v}" for v in BALL_VALUE)
    colr = ", ".join(f"3'd{v}" for v in BALL_COLOR)
    w(f"  localparam logic [3:0] BALL_VALUE [{N_BALLS}] = '{{{vals}}};")
    w(f"  localparam logic [2:0] BALL_COLOR [{N_BALLS}] = '{{{colr}}};")
    pv = ", ".join(f"32'd{PARAMS[n]}" for n in PARAM_NAMES)
    w(f"  localparam logic [31:0] PARAM_DEFAULT [{len(PARAM_NAMES)}] = '{{{pv}}};")
    w(f"  localparam logic signed [17:0] K1_LOW = 18'sd{k1_low};")
    w(f"  localparam logic signed [17:0] K1_TOP = 18'sd{k1_top};")
    w(f"  localparam logic signed [17:0] S_TOP = 18'sd{round(s_top * 16384)};")
    w(f"  localparam logic [11:0] R_TOP = 12'd{round(r_top * 16)};")
    w(f"  localparam logic [13:0] INV_TOP = 14'd{round(32.0 / r_top * 256)};")
    w(f"  localparam logic [11:0] RSV_TOP = 12'd{round(1.375 * r_top * 16) + 8};")
    cols_txt = ", ".join(f"30'h{(c[0] << 20) | (c[1] << 10) | c[2]:08x}" for c in cols)
    w(f"  localparam logic [29:0] BALL_RGB [8] = '{{{cols_txt}}};")
    for name, c in mats.items():
        w(f"  localparam logic [29:0] C_{name} = 30'h{(c[0] << 20) | (c[1] << 10) | c[2]:08x};")
    # Side walls get darker with depth, from just under the top edge down to the cloth.
    for name, c in (("SIDE", side), ("LIN", lining)):
        vals = []
        for d in range(8):
            k = 0.5 + 0.8 * (1 - (d + 1) / 8)
            r, g, b = [clamp(round(v * k), 0, 1023) for v in c]
            vals.append(f"30'h{(r << 20) | (g << 10) | b:08x}")
        w(f"  localparam logic [29:0] C_{name} [8] = '{{{', '.join(vals)}}};")
    # Pocket shape tables, whole millimetres (doc 3.3). Index 0 of T_AC and T_AM is the outer edge of the cushion.
    def table(name, bits, vals):
        txt = ", ".join(f"{bits}'d{v}" for v in vals)
        w(f"  localparam logic [{bits - 1}:0] {name} [{len(vals)}] = '{{{txt}}};")

    def jaw(along, radius):
        return [math.ceil(along - math.sqrt(radius ** 2 - (b + radius) ** 2)) for b in range(-50, 0)]

    def half(radius):
        return [math.ceil(math.sqrt(radius ** 2 - d ** 2)) for d in range(int(radius) + 1)]
    table("T_AC", 7, jaw(PARAMS["MOUTH_C"] / MM, JAW_RC / MM))
    table("T_AM", 7, jaw(PARAMS["MOUTH_M"] / MM, JAW_RM / MM))
    table("T_NC", 7, half(61))
    table("T_RC", 7, half(75))
    table("T_NM", 7, half(47.5))
    table("T_RM", 7, half(60))
    w("endpackage")
    with open(os.path.join(ROOT, "snooker_gen_pkg.sv"), "w", newline="\n") as f:
        f.write("\n".join(L) + "\n")


def main():
    os.makedirs(ROOT, exist_ok=True)
    gen_pkg()
    # Centre-of-pixel scanline used by the single-sample renderer.
    write_mem("rom_ac.mem", rom_a(0.0), 15)
    write_mem("rom_b.mem", rom_b(), 25)
    write_mem("rom_shade.mem", rom_shade(), 5)
    lx, ly = rom_light()
    write_mem("rom_lx.mem", lx, 2)
    write_mem("rom_ly.mem", ly, 2)
    write_mem("rom_noise.mem", rom_noise(), 1)
    write_mem("rom_gamma.mem", rom_gamma(), 2)
    print("generated in", os.path.normpath(ROOT))


if __name__ == "__main__":
    main()
