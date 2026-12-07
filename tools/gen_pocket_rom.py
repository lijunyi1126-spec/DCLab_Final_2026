#!/usr/bin/env python3
"""Generate rtl/gen/rom_pocket.mem (32768 x 2b = 2 RAMB36, 2mm pocket solid() LUT
with power-of-2 +128 shifted addressing -> zero adders/comparators in bg_sample)."""
import os
import re

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PKG_PATH = os.path.join(ROOT, "rtl", "gen", "snooker_gen_pkg.sv")
OUT_PATH = os.path.join(ROOT, "rtl", "gen", "rom_pocket.mem")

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


# 32768 x 2b (15-bit address, ux = fx + 128, uy = fy + 128):
# - Corner pocket (addr[14] = 0): ux in [0..255] (fx in [-128..127]), uy in [0..255] (fy in [-128..127])
#   addr = {1'b0, uy[7:1], ux[7:1]}
# - Middle pocket (addr[14:13] = 2'b10): ux in [1792..2047] (fx in [1664..1919]), uy in [0..127] (fy in [-128..-1])
#   addr = {2'b10, uy[6:1], ux[7:1]}
rom = [0] * 32768
ring_rom = [0] * 32768

for cy in range(128):
    fy = cy * 2 - 128
    for cx in range(128):
        fx = cx * 2 - 128
        rom[(cy << 7) | cx] = golden_solid(fx, fy)
        ring_rom[(cy << 7) | cx] = golden_ring(fx, fy)

for my in range(64):
    fy = my * 2 - 128
    for mx in range(128):
        fx = 1792 + mx * 2 - 128  # 1664..1918
        rom[(2 << 13) | (my << 7) | mx] = golden_solid(fx, fy)
        ring_rom[(2 << 13) | (my << 7) | mx] = golden_ring(fx, fy)

with open(OUT_PATH, "w", newline="\n") as f:
    for v in rom:
        f.write(f"{v:x}\n")

RING_PATH = os.path.join(ROOT, "rtl", "gen", "rom_ring.mem")
with open(RING_PATH, "w", newline="\n") as f:
    for v in ring_rom:
        f.write(f"{v:x}\n")

print(f"Wrote {OUT_PATH} and {RING_PATH} ({len(rom)} entries)")
