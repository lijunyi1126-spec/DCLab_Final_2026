"""PC stand-in for the cue controller hardware: sends the doc's packets over the board's USB-UART.

Usage: python pc_cue.py COM5
Commands, one per line:
  m DX DY        move with the right button held (clutch on), for example: m -20 0
  repeat N DX DY the same, N times
  turn N         turn the aim by N * 0.1 degree (positive is counter-clockwise), tip back at centre;
                 needs at least 20 counts and a centred tip to start with
  click          left click: lock the aim and start measuring power
  dbl            left double click: replay request
  shot MM_S      send the measured cue speed in mm/s, for example: shot 2500
  view           toggle the camera
  param A VALUE  write physics parameter A (0-10, see README)
  gain VALUE     write the turntable AIM_GAIN (parameter 12), VALUE = round(2^32 / CPR), e.g. gain 122273
  reset [MODE]   restart the game; MODE practice or match, default keeps the mode
  wait SEC       pause, for piped command lists (allow 0.3 s after click before shot)
  q              quit
"""
import sys
import time

import serial


class Link:
    def __init__(self, port):
        self.ser = serial.Serial(port, 115200, timeout=0)
        self.seq = 0

    def send(self, kind, d):
        d = (list(d) + [0] * 5)[:5]
        body = [kind, self.seq] + d
        self.ser.write(bytes([0xA5] + body + [sum(body) & 0xFF]))
        self.seq = (self.seq + 1) & 0xFF

    def mouse(self, dx, dy, buttons):
        self.send(0, [dx & 0xFF, dy & 0xFF, buttons])


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        return 1
    link = Link(sys.argv[1])
    print("connected; type a command, or q to quit")
    while True:
        try:
            parts = input("> ").split()
        except EOFError:
            break
        if not parts:
            continue
        cmd = parts[0]
        try:
            if cmd == "q":
                break
            if cmd == "m":
                link.mouse(int(parts[1]), int(parts[2]), 0b010)
                link.mouse(0, 0, 0)
            elif cmd == "repeat":
                for _ in range(int(parts[1])):
                    link.mouse(int(parts[2]), int(parts[3]), 0b010)
                    time.sleep(0.01)
                link.mouse(0, 0, 0)
            elif cmd == "click":
                link.mouse(0, 0, 0b001)
                time.sleep(0.02)
                link.mouse(0, 0, 0)
            elif cmd == "dbl":
                for _ in range(2):
                    link.mouse(0, 0, 0b001)
                    time.sleep(0.02)
                    link.mouse(0, 0, 0)
                    time.sleep(0.02)
            elif cmd == "shot":
                v = int(parts[1])
                link.send(1, [v & 0xFF, v >> 8])
            elif cmd == "view":
                link.mouse(0, 0, 0b100)
                time.sleep(0.02)
                link.mouse(0, 0, 0)
            elif cmd == "param":
                a, v = int(parts[1]), int(parts[2], 0)
                link.send(2, [a, v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF])
            elif cmd == "gain":
                v = int(parts[1], 0)
                link.send(2, [12, v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF])
                print(f"AIM_GAIN = {v} (CPR {2**32 / v:.1f}); lost at power-off, put it in AIM_GAIN_INIT to keep it")
            elif cmd == "reset":
                link.send(3, [{"practice": 1, "match": 2}[parts[1]] if len(parts) > 1 else 0])
            elif cmd == "turn":
                # Push the tip to its limit, turn the aim against it, then bring the tip back to centre.
                n = int(parts[1])
                sign = -1 if n > 0 else 1
                left = abs(n)
                packets = [sign * 20] * 7
                while left > 0:
                    step = 20 if len(packets) == 7 else min(left, 100)
                    step = min(step, left)
                    packets.append(sign * step)
                    left -= step
                packets += [-sign * 20] * 7
                for dx in packets:
                    link.mouse(dx, 0, 0b010)
                    time.sleep(0.01)
                link.mouse(0, 0, 0)
            elif cmd == "wait":
                time.sleep(float(parts[1]))
            else:
                print(__doc__)
        except (IndexError, ValueError, KeyError):
            print("bad arguments; see the command list")
            print(__doc__)
    return 0


if __name__ == "__main__":
    sys.exit(main())
