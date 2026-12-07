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
    """72-bit word: {valid[71], ty_q7[70:56] (15b vertical mm/px), t_q16[55:32] (24b), F_q16[31:0] (32b)}."""
    out = []
    for top in (0, 1):
        cam = CAM_TOP if top else CAM_LOW
        f = focal(cam["fov"])
        th = math.radians(cam["theta"])
        def big_f_at(line_v):
            v = line_v + offset - SCREEN_H / 2
            den = v * math.cos(th) + f * math.sin(th)
            if den <= 1e-3:
                return None, None
            t = cam["h"] / den
            bf = t * (f * math.cos(th) - v * math.sin(th))
            return t, bf

        for line in range(2048):
            if line >= SCREEN_H:
                out.append(0)
                continue
            t, big_f = big_f_at(line)
            valid = 0
            ty = 0.0
            if t is not None and big_f < 9000.0 and t < 200.0:
                valid = 1
                _, bf_next = big_f_at(line + 1)
                _, bf_prev = big_f_at(line - 1)
                if bf_next is not None and bf_prev is not None:
                    ty = abs(bf_prev - bf_next) * 0.5
                elif bf_next is not None:
                    ty = abs(big_f - bf_next)
                else:
                    ty = t
            ty_q7 = clamp(round(ty * 128.0) if valid else 0, 0, 32767)
            word = (
                (valid << 71)
                | (fld(ty_q7, 15) << 56)
                | (fld(round(t * 65536) if valid else 0, 24) << 32)
                | fld(round(big_f * 65536) if valid else 0, 32)
            )
            out.append(word)
    return out


def rom_b():
    """{a_s Q4[9:0], rsv Q4[11:0], vs Q4[15:0], inv Q8[13:0], r Q4[11:0], s Q14[17:0], vc Q4[15:0], valid}."""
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
        s = f / zc
        r = R * s
        vc = SCREEN_H / 2 + f * ((h - R) * ct - fwd * st) / zc
        if vc - r >= SCREEN_H + 2:   # ball top edge below the screen: completely off-screen
            out.append(0)
            continue
        vc = min(vc, 2000.0)
        inv = 32.0 / r
        vs = min(v_ground(fwd), 1800.0)
        s0 = f / (fwd * ct + h * st)
        rate = abs(v_ground(fwd + 1) - v_ground(fwd - 1)) / 2
        ratio = s0 / max(rate, 1e-3)       # horizontal over vertical scale of a ground circle
        a_s = clamp(ratio * ratio, 1.0, 63.0)
        rs = 1.375 * r
        rsv = rs / math.sqrt(a_s)
        w = 0
        pos = 0
        for val, bits in (
            (1, 1), (round(vc * 16), 16), (min(round(s * 16384), 131071), 18), (min(round(r * 16), 4095), 12),
            (min(round(inv * 256), 16383), 14), (round(vs * 16), 16), (min(round(rsv * 16) + 8, 4095), 12),
            (round(a_s * 16), 10),
        ):
            w |= fld(val, bits) << pos
            pos += bits
        out.append(w)
    return out


def rom_shade():
    """128x128 x 2 (top=0/1) = 32768 x 18-bit: {bnc[17:16] (2b), spec[15:8] (8b), diff[7:0] (8b)}.
    Clean glossy phenolic-resin billiard ball shading calibrated for 4-bit VGA:
    - Pure tight specular (ndh^140) ONLY — zero broad lobe that causes upper-middle desaturated rings.
    - Zero stepped 2-bit green bounce (bnc=0) that caused greenish equator bands on white/yellow balls."""
    out = []
    for top in (0, 1):
        el = math.radians(CAM_TOP["theta"] if top else CAM_LOW["theta"])
        view = (0.0, -math.cos(el), math.sin(el))
        up = (0.0, math.sin(el), math.cos(el))
        lamp = (0.0, 0.0, 1.0)
        half = [view[i] + lamp[i] for i in range(3)]
        hl = math.sqrt(sum(c * c for c in half))
        half = [c / hl for c in half]
        for ty in range(128):
            for tx in range(128):
                nx = (tx + 0.5 - 64.0) / 64.0
                ny = -(ty + 0.5 - 64.0) / 64.0
                rr = nx * nx + ny * ny
                if rr > 0.96:
                    inv_r = math.sqrt(0.96 / rr)
                    nx *= inv_r
                    ny *= inv_r
                    rr = 0.96
                nz = math.sqrt(1.0 - rr)
                n = [nx, ny * up[1] + nz * view[1], ny * up[2] + nz * view[2]]
                # Smooth Lambertian diffuse + strong lower-hemisphere table-contact AO
                if n[2] >= 0.0:
                    diff = 0.17 + 0.83 * (n[2] ** 0.92)
                else:
                    # Underside facing table cloth: deep contact ambient occlusion (0.17 -> 0.03 linear)
                    diff = 0.17 * ((1.0 + n[2]) ** 1.35) + 0.03 * (-n[2])
                ndh = max(0.0, sum(n[i] * half[i] for i in range(3)))
                # Tight glossy phenolic resin highlight ONLY (no broad lobe!)
                spec = 0.92 * (ndh ** 140)
                word = fld(clamp(round(spec * 255.0), 0, 255), 8) << 8
                word |= fld(clamp(round(diff * 255.0), 0, 255), 8)
                out.append(word)
    return out


BAYER4 = (
    (0, 8, 2, 10),
    (12, 4, 14, 6),
    (3, 11, 1, 9),
    (15, 7, 13, 5),
)


def dith4(c8, x, y):
    """4x4 ordered Bayer dither from 8-bit [0..255] to 4-bit [0..15]."""
    s = clamp(round(c8), 0, 255) + BAYER4[y & 3][x & 3]
    return 15 if s >= 256 else (s >> 4)


def rom_cue3d():
    """First-person 3D perspective tournament snooker cue sprite for 1920x1080: 64 x 192 x 14-bit.
    Authentic snooker cue: chalked leather tip, polished BRASS ferrule, ash wood shaft with
    chevron grain, and hand-spliced ebony butt with maple/crimson veneers. Pre-dithered 4x4 Bayer!
    Bit 13 = is_cue, Bit 12 = is_sh, Bits [11:0] = 4-bit sRGB {r4, g4, b4}."""
    W, H = 64, 192
    out = []
    for y in range(256):
        if y >= H:
            out.append(0)
            continue
        t = y / float(H - 1)
        hw = 5.4 + 17.5 * (t ** 1.15)
        cx = 32.0
        sh_cx = cx + 4.0 + 7.5 * t
        sh_hw = hw * 1.05
        for x in range(W):
            dx = x - cx
            if abs(dx) <= hw and y >= 2:
                nx = dx / hw
                nz = math.sqrt(max(0.0, 1.0 - nx * nx))
                lx, lz = -0.38, 0.925
                ndl = max(0.0, nx * lx + nz * lz)
                spec_h = max(0.0, nx * (-0.20) + nz * 0.980)
                spec = spec_h ** 28
                spec_hi = spec_h ** 80
                if y < 8:
                    # Chalked blue-grey leather tip crown
                    r0, g0, b0 = 62, 108, 178
                    spec *= 0.18
                    spec_hi = 0.0
                elif y < 13:
                    # Compressed dark brown leather tip base
                    r0, g0, b0 = 86, 54, 34
                    spec *= 0.25
                    spec_hi = 0.0
                elif y < 24:
                    # Authentic snooker polished BRASS ferrule (metallic gold!)
                    r0, g0, b0 = 214, 170, 74
                    ndl = 0.35 + 0.65 * (ndl ** 1.3)
                    spec = 0.85 * (spec_h ** 18) + 0.95 * spec_hi
                elif y < 126:
                    # Ash wood shaft with authentic chevron grain lines
                    chev = y * 0.19 + abs(nx) * 7.5
                    grain = 1.0 - 0.09 * (0.5 + 0.5 * math.sin(chev * math.pi)) ** 3
                    fine = 1.0 + 0.03 * math.sin((nx * 11.0 + t * 8.0) * math.pi)
                    r0, g0, b0 = 224 * grain * fine, 184 * grain * fine, 126 * grain * fine
                    spec *= 0.45
                else:
                    # Hand-spliced ebony butt with maple + crimson veneer chevrons
                    splice_y = 126 + 26.0 * abs(nx)
                    dy_sp = y - splice_y
                    if dy_sp < -3.0:
                        chev = y * 0.19 + abs(nx) * 7.5
                        grain = 1.0 - 0.08 * (0.5 + 0.5 * math.sin(chev * math.pi)) ** 3
                        r0, g0, b0 = 220 * grain, 180 * grain, 122 * grain
                        spec *= 0.45
                    elif dy_sp < 0.0:
                        # Bright maple veneer accent line
                        r0, g0, b0 = 232, 206, 152
                        spec *= 0.55
                    elif dy_sp < 3.2:
                        # Classic crimson-red veneer accent line
                        r0, g0, b0 = 158, 34, 30
                        spec *= 0.55
                    else:
                        # Deep polished ebony butt
                        r0, g0, b0 = 36, 28, 26
                        spec = 0.55 * spec + 0.55 * spec_hi
                lit = 0.24 + 0.76 * ndl
                r8 = r0 * lit + spec * 185
                g8 = g0 * lit + spec * 178
                b8 = b0 * lit + spec * 160
                r = dith4(r8, x, y)
                g = dith4(g8, x, y)
                b = dith4(b8, x, y)
                word = (1 << 13) | (r << 8) | (g << 4) | b
            elif abs(x - sh_cx) <= sh_hw and y >= 6:
                word = (1 << 12)
            else:
                word = 0
            out.append(word)
    return out


def rom_bgroom_v():
    """Vertical snooker-hall backdrop profile for 1080p: 2048 x 32-bit = {spot_v[7:0], r[7:0], g[7:0], b[7:0]}.
    Overhead canopy lamp hangs at the TOP (v=0), shining downward with smooth 8-bit gradients
    (fed into 4x4 Bayer dither) -> brightest at top-center, fading smoothly downward & outward!"""
    out = []
    for v in range(2048):
        if v < 228:
            # Upper snooker hall arena wall: brightest near top ceiling canopy (v=0), deepening downward
            t = v / 228.0
            base_r = 16.0 - 6.0 * (t ** 1.1)
            base_g = 20.0 - 7.0 * (t ** 1.1)
            base_b = 26.0 - 8.0 * (t ** 1.0)
            # Overhead canopy spotlight peaks at top (v=0) and smoothly attenuates downward
            sv = 0.25 + 0.75 * math.exp(-(v / 168.0) ** 2)
        else:
            # Lower billiard-room floor carpet: deep moody emerald-charcoal with soft vignette
            t = min(1.0, (v - 228.0) / 852.0)
            base_r = 11.0 - 6.0 * (t ** 0.85)
            base_g = 16.0 - 9.0 * (t ** 0.85)
            base_b = 14.0 - 8.0 * (t ** 0.85)
            # Subtle residual light spill fading quickly toward bottom corners
            sv = 0.36 * math.exp(-((v - 228.0) / 240.0) ** 2)
        word = (
            (clamp(round(sv * 255.0), 0, 255) << 24)
            | (clamp(round(base_r), 0, 255) << 16)
            | (clamp(round(base_g), 0, 255) << 8)
            | clamp(round(base_b), 0, 255)
        )
        out.append(word)
    return out


def rom_bgroom_h():
    """Horizontal overhead canopy spotlight falloff for 1920px: 512 x 8-bit indexed by |h - 480| (0..480 pairs)."""
    out = []
    for dx in range(512):
        # dx=0 is screen center (u=960), dx=480 is screen edge (u=0 or 1920)
        u = min(1.0, dx / 480.0)
        # Broad warm overhead canopy cone with smooth Gaussian edge falloff
        sh = 0.08 + 0.92 * math.exp(-(u / 0.58) ** 2)
        out.append(clamp(round(sh * 255.0), 0, 255))
    return out


def rom_wood():
    """Classic walnut-mahogany wood rail with woven grain + 16-zone 3D bevel ROM: 1024 x 24-bit (8-bit sRGB).
    Restores the rich warm walnut-mahogany tone and classic grain contrast preferred by the user."""
    bevels = [
        0.52, 0.78, 1.12, 1.18,
        1.10, 1.04, 1.00, 0.97,
        0.98, 1.02, 1.08, 1.12,
        1.02, 0.84, 0.58, 0.40,
    ]
    out = []
    for bz in range(16):
        bev = bevels[bz]
        for gidx in range(64):
            # Classic dual-harmonic wood grain (matches the rich woven pattern from v2)
            ang = gidx * 2.0 * math.pi / 32.0
            wave = 1.0 + 0.14 * math.sin(ang) + 0.07 * math.sin(3.0 * ang)
            k = bev * wave
            r = clamp(round(122 * k), 0, 255)
            g = clamp(round(64 * k), 0, 255)
            b = clamp(round(33 * k), 0, 255)
            out.append((r << 16) | (g << 8) | b)
    return out


def rom_cuetop():
    """Top-down 3D cylindrical snooker cue ROM: 32 (length) x 32 (width) x 12-bit sRGB."""
    out = []
    for vz in range(32):       # 0 = tip, 31 = butt
        for ux in range(32):   # 0..31 across width (-1..+1)
            nx = (ux + 0.5 - 16.0) / 16.0
            nz = math.sqrt(max(0.0, 1.0 - min(1.0, nx * nx)))
            ndl = max(0.0, -0.40 * nx + 0.916 * nz)
            spec = (max(0.0, -0.22 * nx + 0.975 * nz)) ** 22
            if vz == 0:
                r0, g0, b0 = 62, 108, 178     # chalked tip
            elif vz == 1:
                r0, g0, b0 = 216, 174, 78     # brass ferrule
            elif vz < 21:
                r0, g0, b0 = 222, 182, 124    # ash shaft
            else:
                r0, g0, b0 = 40, 30, 26       # ebony butt
            lit = 0.28 + 0.72 * ndl
            r = clamp(round((r0 * lit + spec * 150) / 17.0), 0, 15)
            g = clamp(round((g0 * lit + spec * 145) / 17.0), 0, 15)
            b = clamp(round((b0 * lit + spec * 130) / 17.0), 0, 15)
            out.append((r << 8) | (g << 4) | b)
    return out


def rom_light():
    """Fine 8mm overhead multi-lamp snooker canopy lighting tables (folded fx: 0..1784, fy: 0..889).
    rom_lx (256 x 8b): fx = i*8 mm from end rail (0) to table center (1784).
    rom_ly (128 x 8b): fy = i*8 mm from side rail (0) to table center (889)."""
    lx = []
    for i in range(256):
        fx = min(1784.0, i * 8.0)
        # Normalized distance from table center (0 at center, 1 at baulk/top cushion)
        d = (1784.0 - fx) / 1784.0
        # 3-lamp canopy envelope: luminous center + subtle dual-lamp warmth, deeper roll-off to ends
        canopy = 1.0 - 0.32 * (d ** 1.70) + 0.035 * math.cos(d * 3.0 * math.pi)
        lx.append(clamp(round(255.0 * canopy), 155, 255))
    ly = []
    for i in range(128):
        fy = min(889.0, i * 8.0)
        # Normalized distance from longitudinal center line (0 at center, 1 at side cushion)
        d = (889.0 - fy) / 889.0
        # Smooth overhead canopy falloff from center strip to side rails
        canopy = 1.0 - 0.28 * (d ** 1.60)
        ly.append(clamp(round(255.0 * canopy), 165, 255))
    return lx, ly


def rom_gamma():
    out = []
    for i in range(1024):
        lin = i / 1023.0
        s = 12.92 * lin if lin <= 0.0031308 else 1.055 * lin ** (1 / 2.4) - 0.055
        out.append(clamp(round(s * 255), 0, 255))
    return out


def gen_pkg():
    pos = initial_positions()
    # Aramith Tournament Champion phenolic resin ball albedos
    # Cue ball uses pure neutral (238,238,238) so R/G/B step together on 4-bit VGA (zero blue/pink bands!)
    cols = [
        color(238, 238, 238),  # cue (pure neutral white)
        color(198, 18, 22),    # red (deep crimson)
        color(242, 198, 22),   # yellow (rich tournament gold-yellow)
        color(14, 118, 52),    # green (distinct rich emerald)
        color(128, 62, 24),    # brown (warm chestnut)
        color(18, 66, 182),    # blue (royal snooker blue)
        color(242, 128, 168),  # pink (classic snooker pink)
        color(24, 24, 28),     # black (glossy obsidian)
    ]
    # Base linear albedos (modulated in renderer.sv by overhead multi-lamp canopy lighting 0.59..1.00)
    mats = dict(
        FELT=color(20, 128, 56), LINE=color(126, 184, 140), RAIL_TOP=color(22, 108, 50),
        WOOD=color(138, 56, 26), BRASS=color(210, 166, 72), FLOOR=color(144, 238, 144), WALL=color(135, 206, 235),
        AIM=color(210, 218, 192), PRED1=color(212, 220, 195), PRED2=color(115, 202, 220), STICK=color(190, 140, 80),
        TIP=color(70, 110, 220), HUD=color(240, 240, 240), MINI=color(20, 70, 44), MINIB=color(150, 150, 150),
        CAMDOT=color(250, 230, 60),
    )
    side, lining = color(30, 126, 66), color(94, 52, 28)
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
    # Curved cushion nose (bright upper lip -> deep shadowed undercut) and leather pocket lining.
    side_k = (1.16, 1.05, 0.92, 0.78, 0.64, 0.50, 0.38, 0.28)
    lin_k  = (1.05, 0.92, 0.78, 0.65, 0.52, 0.40, 0.30, 0.22)
    for name, c, ks in (("SIDE", side, side_k), ("LIN", lining, lin_k)):
        vals = []
        for d in range(8):
            k = ks[d]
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
    write_mem("rom_ac.mem", rom_a(0.0), 18)
    write_mem("rom_b.mem", rom_b(), 25)
    write_mem("rom_shade.mem", rom_shade(), 5)
    write_mem("rom_cue3d.mem", rom_cue3d(), 4)
    write_mem("rom_cuetop.mem", rom_cuetop(), 3)
    write_mem("rom_bgroom_v.mem", rom_bgroom_v(), 8)
    write_mem("rom_bgroom_h.mem", rom_bgroom_h(), 2)
    write_mem("rom_wood.mem", rom_wood(), 6)
    lx, ly = rom_light()
    write_mem("rom_lx.mem", lx, 2)
    write_mem("rom_ly.mem", ly, 2)
    write_mem("rom_gamma.mem", rom_gamma(), 2)
    print("generated in", os.path.normpath(ROOT))


if __name__ == "__main__":
    main()
