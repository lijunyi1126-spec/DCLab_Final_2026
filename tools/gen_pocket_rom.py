#!/usr/bin/env python3
"""Generate quadrant-packed rtl/gen/rom_pocket.mem (16384 x 2b = 1 RAMB36 per TDP pair)
and rtl/gen/rom_ring.mem (16384 x 1b = 1 RAMB18):
  2'b00: Corner Q00 (ux in 0..127,  uy in 0..127)
  2'b01: Corner Q01 (ux in 128..255, uy in 0..127)
  2'b10: Corner Q10 (ux in 0..127,  uy in 128..255)  [Corner Q11 is always S_CLOTH, 0 ROM needed!]
  2'b11: Middle pocket folded by symmetry am = |ux - 1912| in 0..127, uy in 0..127
"""
import os
import re

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PKG_PATH = os.path.join(ROOT, "rtl", "gen", "snooker_gen_pkg.sv")
OUT_PATH = os.path.join(ROOT, "rtl", "gen", "rom_pocket.mem")
RING_PATH = os.path.join(ROOT, "rtl", "gen", "rom_ring.mem")

S_NONE, S_CUSHION, S_WOOD, S_CLOTH = 0, 1, 2, 3


def parse_table(text, name):
    m = re.search(rf"{name}\s*\[\d+\]\s*=\s*'\{{\s*([^}}]+)\}}", text)
    if not m:
        raise RuntimeError(f"Could not find {name} in {PKG_PATH}")
    return [int(x.split("'d")[1]) for x in m.group(1).split(",")]


with open(PKG_PATH, "r", encoding="utf-8") as f:
    pkg_text = f.read()

T_AC = parse_table(pkg_text, "T_AC")
T_AM = parse_table(pkg_text, "T_AM")
T_NC = parse_table(pkg_text, "T_NC")
T_NM = parse_table(pkg_text, "T_NM")
T_RC = parse_table(pkg_text, "T_RC")
T_RM = parse_table(pkg_text, "T_RM")


def golden_ring(x, y):
    fx = x if x < 1784 else 3569 - x
    fy = y if y < 889 else 1778 - y
    am = abs(x - 1784)
    dcx = abs(fx + 45)
    dcy = abs(fy + 45)
    dmy = abs(fy + 50)
    if am < 300:
        return 1 if (dmy < 61 and am < T_RM[dmy]) else 0
    return 1 if (dcy < 76 and dcx < T_RC[dcy]) else 0


def golden_solid(x, y):
    fx = x if x < 1784 else 3569 - x
    fy = y if y < 889 else 1778 - y
    am = abs(x - 1784)
    mid = am < 300
    dcx = abs(fx + 45)
    dcy = abs(fy + 45)
    dmy = abs(fy + 50)
    if fx >= 0 and fy >= 0:
        return S_CLOTH
    if fx < -150 or fy < -150:
        return S_NONE
    if -50 <= fy < 0 and fx >= 0:
        if mid:
            return S_CUSHION if am >= T_AM[fy + 50] else S_NONE
        return S_CUSHION if fx >= T_AC[fy + 50] else S_NONE
    if -50 <= fx < 0 and fy >= 0:
        return S_CUSHION if fy >= T_AC[fx + 50] else S_NONE
    if fx >= -50 and fy >= -50:
        return S_NONE
    if mid:
        if dmy < 48 and am < T_NM[dmy]:
            return S_NONE
    else:
        if dcy < 62 and dcx < T_NC[dcy]:
            return S_NONE
    return S_WOOD


rom = [0] * 16384
ring_rom = [0] * 16384

# Quadrants 0, 1, 2: Corner pocket (ux[7], uy[7]) in {(0,0), (1,0), (0,1)}
for qy in range(2):
    for qx in range(2):
        if qx == 1 and qy == 1:
            continue
        q = (qy << 1) | qx
        for cy in range(64):
            fy = (qy * 128 + cy * 2) - 128
            for cx in range(64):
                fx = (qx * 128 + cx * 2) - 128
                idx = (q << 12) | (cy << 6) | cx
                rom[idx] = golden_solid(fx, fy)
                ring_rom[idx] = golden_ring(fx, fy)

# Quadrant 3: Middle pocket folded by symmetry am = |x - 1784| in 0..126, fy in -128..-2
for my in range(64):
    fy = my * 2 - 128
    for mx in range(64):
        x = 1784 + mx * 2
        idx = (3 << 12) | (my << 6) | mx
        rom[idx] = golden_solid(x, fy)
        ring_rom[idx] = golden_ring(x, fy)

with open(OUT_PATH, "w", newline="\n") as f:
    for v in rom:
        f.write(f"{v:x}\n")

with open(RING_PATH, "w", newline="\n") as f:
    for v in ring_rom:
        f.write(f"{v:x}\n")

print(f"Wrote {OUT_PATH} and {RING_PATH} ({len(rom)} entries)")
