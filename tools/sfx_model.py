"""snooker_sfx golden model - bit-exact integer model of snooker_sfx.v.

Sounds (tuned against a real snooker recording, GoPro POV, 12 shots):
  ball-ball click : 1-2 ms noise burst shaped by 4 low-Q resonators (1.6/2.1/2.6/3.4 kHz),
                    ~92% of energy in 1-5 kHz, loudness and brightness follow impact speed.
  pocket          : soft 220 Hz thock (~7 ms attack, no sharp knock) + rolling rumble in the pocket (~0.4 s)
                    + a softer second thud at 0.5 s. 2026-12-25: retuned, the old sharp knock + noise burst
                    sounded like a gunshot on the board.

Every sample (48 kHz) the RTL computes all new register values from the OLD values
(pure synchronous update). This model does exactly the same, in the same integer math:
  - '>>' on Python ints == Verilog '>>>' on signed values (floor).
  - envelope decay uses floor so envelopes always reach 0 (no stuck tails).
  - resonator sums are truncated toward zero (kills limit cycles) and saturated to 24-bit.

Usage:
  python3 sfx_model.py consts   -> writes sfx_consts.vh (included by snooker_sfx.v)
  python3 sfx_model.py vectors  -> writes tb_events.txt + expected_out.txt for the testbench
  python3 sfx_model.py wav      -> writes sfx_model_demo.wav to listen to
"""
import math
import sys

FS = 48000

# ------------------------------------------------------------------ constants

def _res(f, t60):
    r = 10 ** (-3 / (t60 * FS))
    return round(2 * r * math.cos(2 * math.pi * f / FS) * 65536), round(r * r * 65536)


def _k(tau_s):  # one-pole envelope decay factor, Q0.16
    return round(math.exp(-1 / (tau_s * FS)) * 65536)


C = {}
# resonators: (A1, A2) in Q2.16 (18-bit signed), input gain G in Q2.16
C["R1_A1"], C["R1_A2"] = _res(2100, 0.0022)
C["R2_A1"], C["R2_A2"] = _res(2600, 0.0020)
C["R3_A1"], C["R3_A2"] = _res(1600, 0.0018)
C["R4_A1"], C["R4_A2"] = _res(3400, 0.0018)
C["R5_A1"], C["R5_A2"] = _res(220, 0.08)    # 2026-12-25: was 270 Hz / 0.10 s
C["R1_G"], C["R2_G"], C["R3_G"], C["R4_G"] = 65536, 58982, 22938, 16384
C["R5_G"] = 3500
# envelopes (Q0.16, floor decay)
C["K_CLICK"] = _k(0.0003)    # click burst ~1.5 ms to -20 dB
C["K_THUD"] = _k(0.010)      # pocket thud excitation; 2026-12-25: was 0.006
C["K_RA"] = _k(0.30)         # rumble slow decay; 2026-12-25: was 0.22
C["K_RB"] = _k(0.04)         # rumble attack (ra - rb); 2026-12-25: was 0.005, the fast onset added to the bang
# hit amplitude = AMP_FLOOR + vel*AMP_SLOPE/256   (vel 0..255)
C["AMP_FLOOR"] = 3277        # 0.05
C["AMP_SLOPE"] = 59000       # 0.90
C["MIN_VEL"] = 4             # ignore tiny / resting contacts
C["KNOCK1_AMP"] = 0           # jaw knock when a ball drops; 2026-12-25: was 4000 (before that 10000), still read as a gunshot
C["KNOCK2_AMP"] = 0          # click of the 2nd knock; 2026-12-25: was 2000 (before that 5000)
C["THUD2_AMP"] = 20000       # 2nd thud (ball settles in the net); 2026-12-25: was 39321
C["KNOCK_DELAY"] = 24000     # samples (0.5 s)
# output mix gains (Q2.16, 18-bit signed)
C["GC"] = 531               # click chain
C["GT"] = 65                # thud resonator; 2026-12-25: was 165 (before that 133)
C["GTL"] = 1200             # thud low-passed noise (~1 kHz); 2026-12-25: was 2800 (before that 5917)
C["GR"] = 3800               # rumble; was 3492

for k, v in C.items():
    assert -131072 <= v <= 131071, (k, v)


# ------------------------------------------------------------------ helpers

def sat(v, bits):
    hi = (1 << (bits - 1)) - 1
    return max(-hi - 1, min(hi, v))


def usat16(v):
    return max(0, min(65535, v))


def s16(u):  # 16-bit unsigned field -> signed
    return u - 65536 if u & 0x8000 else u


def hit_amp(vel):
    if vel < C["MIN_VEL"]:
        return 0, 0
    a = C["AMP_FLOOR"] + ((vel * C["AMP_SLOPE"]) >> 8)
    return a, (a * vel) >> 8


# ------------------------------------------------------------------ model

class SfxModel:
    REGS = ["lfsr", "e_click", "e_bright", "e_thud", "e_ra", "e_rb", "w", "r1", "r2", "t_r", "x_r",
            "x_c", "x_b", "x_t", "t1", "t2", "y1", "y1p", "y2", "y2p", "y3", "y3p", "y4", "y4p",
            "y5", "y5p", "l", "h", "knock_cnt", "out"]

    def __init__(self):
        self.s = {r: 0 for r in self.REGS}
        self.s["lfsr"] = 0xACE12468
        self.pend_click = self.pend_bright = 0
        self.pend_pocket = False

    # events land in 'pending' and are consumed by the next sample update
    def hit(self, vel):
        a, b = hit_amp(vel)
        self.pend_click = usat16(self.pend_click + a)
        self.pend_bright = usat16(self.pend_bright + b)

    def pocket(self):
        self.pend_pocket = True

    def step(self):
        s, n = self.s, {}
        lf = s["lfsr"]
        n1, n2 = s16(lf & 0xFFFF), s16(lf >> 16)
        for _ in range(32):                       # 32 Galois steps per sample -> fresh 32 bits
            lf = (lf >> 1) ^ (0x80200003 if lf & 1 else 0)
        n["lfsr"] = lf

        # second knock timer
        knock2 = s["knock_cnt"] == 1
        if self.pend_pocket:
            n["knock_cnt"] = C["KNOCK_DELAY"]
        elif s["knock_cnt"] != 0:
            n["knock_cnt"] = s["knock_cnt"] - 1
        else:
            n["knock_cnt"] = 0

        add_click = self.pend_click + (C["KNOCK1_AMP"] if self.pend_pocket else 0) + (C["KNOCK2_AMP"] if knock2 else 0)
        add_thud = (65535 if self.pend_pocket else 0) + (C["THUD2_AMP"] if knock2 else 0)
        add_rum = 65535 if self.pend_pocket else 0

        n["e_click"] = usat16(((s["e_click"] * C["K_CLICK"]) >> 16) + add_click)
        n["e_bright"] = usat16(((s["e_bright"] * C["K_CLICK"]) >> 16) + self.pend_bright)
        n["e_thud"] = usat16(((s["e_thud"] * C["K_THUD"]) >> 16) + add_thud)
        n["e_ra"] = usat16(((s["e_ra"] * C["K_RA"]) >> 16) + add_rum)
        n["e_rb"] = usat16(((s["e_rb"] * C["K_RB"]) >> 16) + add_rum)

        # excitations
        # (>>12: excitations keep 4 extra fraction bits -> 20-bit signed)
        n["x_c"] = (n1 * s["e_click"]) >> 12
        n["x_b"] = (n1 * s["e_bright"]) >> 12
        n["x_t"] = (n1 * s["e_thud"]) >> 12

        # rumble: 2x one-pole LP noise (~2.2 kHz, x16 scale) * envelope * slow wobble
        a = abs(n2)
        n["w"] = s["w"] + ((a - s["w"]) >> 8)
        n["r1"] = s["r1"] + (((n2 << 4) - s["r1"]) >> 2)
        n["r2"] = s["r2"] + ((s["r1"] - s["r2"]) >> 2)
        renv = max(0, s["e_ra"] - s["e_rb"])
        n["t_r"] = (s["r2"] * renv) >> 16
        n["x_r"] = (s["t_r"] * s["w"]) >> 15

        # thud low-passed noise (~1 kHz)
        n["t1"] = s["t1"] + ((s["x_t"] - s["t1"]) >> 3)
        n["t2"] = s["t2"] + ((s["t1"] - s["t2"]) >> 3)

        # resonators  y' = sat24(trunc0((A1*y - A2*yp + G*x) / 2^16))
        def res(i, x):
            y, yp = s[f"y{i}"], s[f"y{i}p"]
            v = C[f"R{i}_A1"] * y - C[f"R{i}_A2"] * yp + C[f"R{i}_G"] * x
            q = (v >> 16) if v >= 0 else -((-v) >> 16)   # truncate toward zero: no limit cycles
            n[f"y{i}"], n[f"y{i}p"] = sat(q, 24), y
        res(1, s["x_c"]); res(2, s["x_c"]); res(3, s["x_c"]); res(4, s["x_b"]); res(5, s["x_t"])

        # click post filter: LP (k=1/2) then HP (subtract LP k=1/8)
        c = s["y1"] + s["y2"] + s["y3"] + s["y4"]
        n["l"] = s["l"] + ((c - s["l"]) >> 1)
        n["h"] = s["h"] + ((s["l"] - s["h"]) >> 3)
        click = sat(s["l"] - s["h"], 24)

        # mix -> 16-bit
        m = C["GC"] * click + C["GT"] * s["y5"] + C["GTL"] * s["t2"] + C["GR"] * s["x_r"] + (1 << 15)
        n["out"] = sat(m >> 16, 16)

        self.s = n
        self.pend_click = self.pend_bright = 0
        self.pend_pocket = False
        return n["out"]


# ------------------------------------------------------------------ demo / vectors

def demo_events():
    """(sample_index, kind, vel). Event is consumed by the update at that sample index."""
    ms = lambda t: int(t * FS)
    ev = []
    t = ms(0.05)
    for v in (40, 100, 170, 255):                 # single hits, soft -> hard
        ev.append((t, "hit", v)); t += ms(0.45)
    ev.append((t, "pocket", 0)); t += ms(1.2)       # lone pocket
    # a full shot: break into a cluster, scattered hits, pot
    for dt, v in ((0, 255), (0.03, 150), (0.06, 110), (0.11, 70), (0.20, 50), (0.75, 90), (1.25, 60)):
        ev.append((t + ms(dt), "hit", v))
    ev.append((t + ms(1.75), "pocket", 0))
    ev.append((t + ms(1.75) + 3, "hit", 2))         # below MIN_VEL -> must be ignored
    return sorted(ev), t + ms(3.0)


def run(events, n_samples):
    m, out, k = SfxModel(), [], 0
    for i in range(n_samples):
        while k < len(events) and events[k][0] == i:
            _, kind, v = events[k]
            m.hit(v) if kind == "hit" else m.pocket()
            k += 1
        out.append(m.step())
    return out


UNSIGNED16 = ["K_CLICK", "K_THUD", "K_RA", "K_RB", "AMP_FLOOR", "AMP_SLOPE", "MIN_VEL",
              "KNOCK1_AMP", "KNOCK2_AMP", "THUD2_AMP", "KNOCK_DELAY"]


def write_consts(path="sfx_consts.vh"):
    with open(path, "w") as f:
        f.write("// generated by sfx_model.py consts - do not edit by hand\n")
        for k, v in C.items():
            if k in UNSIGNED16:
                assert 0 <= v <= 65535, k
                f.write(f"localparam [15:0]        {k:<11s} = 16'd{v};\n")
            else:
                f.write(f"localparam signed [17:0] {k:<11s} = {'-' if v < 0 else ''}18'sd{abs(v)};\n")


def vector_events():
    """Short test set (~1.4 s) that hits every feature: gate, overlap, saturation, pocket, 2nd knock."""
    ms = lambda t: int(t * FS)
    ev = [(5, "hit", 2),                                       # below MIN_VEL -> ignored
          (ms(0.01), "hit", 40), (ms(0.10), "hit", 255),
          (ms(0.20), "hit", 200), (ms(0.20), "hit", 200),      # two hits in the same sample
          (ms(0.30), "pocket", 0), (ms(0.30) + 7, "hit", 120),  # pot + hit together
          (ms(0.45), "pocket", 0)]                              # 2nd pot while 1st still ringing
    ev += [(ms(0.60) + 3 * i, "hit", 255) for i in range(20)]   # 20 hard hits in 1.2 ms -> saturation
    return sorted(ev), ms(1.4)


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "wav"
    if cmd == "consts":
        write_consts()
    elif cmd == "vectors":
        ev, n = vector_events()
        out = run(ev, n)
        with open("tb_events.txt", "w") as f:
            f.write(f"{n}\n")
            for i, kind, v in ev:
                f.write(f"{i} {1 if kind == 'hit' else 2} {v}\n")
        with open("expected_out.txt", "w") as f:
            f.write("\n".join(str(v) for v in out) + "\n")
        print(f"{len(ev)} events, {n} samples")
    else:
        import wave, struct
        ev, n = demo_events()
        out = run(ev, n)
        with wave.open("sfx_model_demo.wav", "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(FS)
            w.writeframes(b"".join(struct.pack("<h", v) for v in out))
        print("peak", max(abs(v) for v in out))
