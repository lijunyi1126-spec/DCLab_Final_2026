"""Shared constants for the FPGA snooker test version (formats follow the design doc section 1.1)."""
import math

N_BALLS = 22
Q_POS = 16        # position: mm * 2^16
Q_VEL = 20        # velocity, w, S: (mm/substep) * 2^20
Q_U = 16          # unit vectors and ratio coefficients

MM = 1 << Q_POS
TABLE_W = 3569 * MM
TABLE_H = 1778 * MM
RADIUS = int(26.25 * MM)
DIAM = 2 * RADIUS
DIAM2_Q20 = (DIAM >> 6) ** 2   # squared diameter of the bisection test, Q10 * Q10

SUBSTEPS = 8
G_DT2 = 9810.0 / (480.0 ** 2) * (1 << Q_VEL)   # g * dt^2 in velocity units

CORDIC_N = 18
CORDIC_G = 6
CORDIC_W = 40
_k = 1.0
for _i in range(CORDIC_N):
    _k *= math.sqrt(1.0 + 4.0 ** (-_i))
CORDIC_K = _k
CORDIC_INV_INT = round((1 << (Q_U + CORDIC_G)) / CORDIC_K)
INV_K = round((1 << Q_U) / CORDIC_K)
ONE_7 = round((1 << Q_U) / 7.0)
TWO_7 = round((2 << Q_U) / 7.0)
ATAN = [round(math.atan(2.0 ** -i) / (2 * math.pi) * (1 << 32)) for i in range(CORDIC_N)]


def bam(deg):
    return round(deg / 360.0 * (1 << 32)) & 0xFFFFFFFF


# Table in doc section 1.10; EB_HALF stores (1+e_b)/2 and EC1 stores 1+e_c.
PARAMS = dict(
    KS=round(0.18 * G_DT2),   # 2026-12-29: 0.17 still slippery after a collision; 0.20 braked draw shots too hard
    KR=round(0.008 * G_DT2),   # 2026-12-29: at 0.0058 balls rolled far too long after a collision
    KZ=round(0.03 * G_DT2),
    EB_HALF=round((1 + 0.94) / 2 * 65536),
    MU_B=round(0.03 * 65536),
    EC1=round((1 + 0.75) * 65536),
    MU_C=round(0.20 * 65536),
    KW=round(0.20 * 65536),
    KSQ=0,                     # squirt: the cue ball leaves along the aim line; bam(3.0) is the realistic value
    MOUTH_C=102 * MM,          # straight cushion ends this far from the corner (doc 3.3)
    MOUTH_M=round(108.5 * MM), # and this far from the middle pocket centre
    SPIN_THROW=0,              # 1: side spin also throws the object ball off the line of centres
)
PARAM_NAMES = list(PARAMS)

# Ball ids: 0 cue, 1-15 red, 16-21 yellow green brown blue pink black.
BALL_VALUE = [0] + [1] * 15 + [2, 3, 4, 5, 6, 7]
BALL_COLOR = [0] + [1] * 15 + [2, 3, 4, 5, 6, 7]
BAULK_X = 737.0
D_RADIUS = 292.0
CUE_START = (600.0, 989.0)


def initial_positions():
    cx, cy = 1784.5, 889.0
    pink_x = (cx + 3569.0) / 2
    gap = 53.0
    row = gap * math.sqrt(3) / 2
    apex = pink_x + gap
    pos = [CUE_START]
    for r in range(5):
        for k in range(r + 1):
            pos.append((apex + r * row, cy + (k - r / 2) * gap))
    pos += [
        (BAULK_X, cy - D_RADIUS),   # yellow: right of the D, seen from the baulk end
        (BAULK_X, cy + D_RADIUS),   # green: left
        (BAULK_X, cy),              # brown
        (cx, cy),                   # blue
        (pink_x, cy),               # pink
        (3569.0 - 324.0, cy),       # black
    ]
    return [(round(x * MM), round(y * MM)) for x, y in pos]


# Camera settings (doc section 2.1).
CAM_LOW = dict(h=330.0, theta=17.0, fov=62.0, back=560.0)
CAM_TOP = dict(h=3420.0, theta=90.0, fov=60.0)
# Rounded jaws (doc 3.3): the cushion nose bends into the pocket along these arcs.
JAW_RC = 100 * MM
JAW_RM = round(63.5 * MM)
CUSHION_H = 37.0
NEAR_CLIP = 120.0
ROMB_STEP_MM = 2
ROMB_DEPTH = 2304     # fwd range 0 .. 4606 mm


SCREEN_W = 1920
SCREEN_H = 1080


def focal(fov):
    return (SCREEN_W / 2) / math.tan(math.radians(fov) / 2)
