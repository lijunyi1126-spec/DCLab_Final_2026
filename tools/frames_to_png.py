"""Convert sim/out/<name>.txt captures (one 12-bit hex pixel per line) into PNG files."""
import glob
import os
import sys
import numpy as np
from PIL import Image
from constants import SCREEN_H, SCREEN_W

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "sim", "out")


def main():
    for path in sorted(glob.glob(os.path.join(ROOT, "f*.txt"))):
        vals = open(path).read().split()
        if len(vals) != SCREEN_W * SCREEN_H:
            print("skip", path, len(vals))
            continue
        arr = np.array([int(v.replace("x", "0"), 16) for v in vals], dtype=np.uint16).reshape(SCREEN_H, SCREEN_W)
        rgb = np.stack([(arr >> 8) & 15, (arr >> 4) & 15, arr & 15], axis=2) * 17
        out = path[:-4] + ".png"
        Image.fromarray(rgb.astype(np.uint8)).save(out)
        print("wrote", os.path.basename(out))


if __name__ == "__main__":
    sys.exit(main())
