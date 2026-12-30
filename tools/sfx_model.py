"""snooker_sfx golden model - bit-exact integer model of rtl/snooker_sfx.v (2026-12-29 rewrite).

Fitted to a real recording of a hard long pot (ball-ball at 4.475 s, pocket at 4.618 s of the reference clip):
  ball-ball : 2.0-3.6 kHz click, two quick taps and two faint echoes, soft room tail.
  pocket    : hollow 620-870 Hz knock, three bounces about 9 / 13 / 20 ms later, 0.3 s rattle and tail.
Both follow the speed. A slow pot is one soft, dull knock; the bounces and the tail grow with speed squared.

Each voice: struck pulses + enveloped noise -> second-order resonators ("modes").
Every new value is computed from the OLD values of the previous sample, like the RTL.
  python3 sfx_model.py consts | vectors | wav
"""
import math
import sys

FS = 48000
MASTER = 0.35
# (freq Hz, t60 s, pulse gain, noise gain, uses the "hard" exciter)
HIT = dict(tau=0.00002, tt=0.1599, ta=0.0158, taps=[(141, 0.6124), (453, 0.1822), (1130, 0.2521)], modes=[
    (1095.6, .0876, .0493, .0020, 0), (2014.7, .0149, .6803, .1241, 0), (2647.5, .0033, .0054, .6829, 0),
    (2927.4, .0240, 1.0424, .0566, 0), (3500.1, .0036, .0187, .0067, 1), (3627.0, .0158, 1.0671, .1913, 1)])
POT = dict(tau=0.0002, tt=0.1595, ta=0.0040, taps=[(434 + 64, 0.8919), (607 + 64, 0.5497), (940 + 64, 0.1021)], modes=[
    (619.9, .0890, .458, .0006, 0), (737.6, .0051, 1.2099, 1.2882, 0), (869.4, .0056, 7.9755, .0006, 1),
    (1029.4, .0025, .009, .008, 1), (1716.0, .0020, .0053, .5387, 1)])
AMP_FLOOR, AMP_SLOPE, MIN_VEL, POT_MIN = 3277, 59000, 4, 32
NH, NM = len(HIT["modes"]), len(HIT["modes"]) + len(POT["modes"])


def _k(tau):
    return round(math.exp(-1 / (tau * FS)) * 65536)


COEF, HARD = [], []
for _v in (HIT, POT):
    for _f, _t, _g, _h, _hard in _v["modes"]:
        _r = 10 ** (-3 / (_t * FS)); _w = 2 * math.pi * _f / FS
        COEF += [round(2 * _r * math.cos(_w) * 65536), round(_r * _r * 65536),
                 round(4 * _g * math.sin(_w) * (1 - math.exp(-1 / (_v["tau"] * FS))) * 65536),
                 round(4 * _h * math.sin(_w) / math.sqrt(_t * FS) * 65536)]
        HARD.append(_hard)
assert all(-131072 <= c <= 131071 for c in COEF), COEF
C = dict(K_HP=_k(HIT["tau"]), K_PP=_k(POT["tau"]), K_HT=_k(HIT["tt"]), K_HA=_k(HIT["ta"]), K_PT=_k(POT["tt"]), K_PA=_k(POT["ta"]),
         G_MIX=round(MASTER * 2048), AMP_FLOOR=AMP_FLOOR, AMP_SLOPE=AMP_SLOPE, MIN_VEL=MIN_VEL, POT_MIN=POT_MIN)
for _n, _v in (("H", HIT), ("P", POT)):
    for _i, (_a, _b) in enumerate(_v["taps"], 1):
        C[f"T{_n}{_i}"], C[f"C{_n}{_i}"] = _a, round(_b * 65536)
assert all(0 <= v <= 65535 for v in C.values()), C


def sat(v, bits):
    hi = (1 << (bits - 1)) - 1
    return max(-hi - 1, min(hi, v))


def us(v):
    return min(65535, v)


def levels(vel):
    a = AMP_FLOOR + ((vel * AMP_SLOPE) >> 8)
    b = (a * vel) >> 8
    # b: speed squared (bounces, tail). Struck level: s = a/4 + 3b/4 for the soft modes, h = a/16 + 15b/16 for the hard ones
    return a, b, (a >> 2) + b - (b >> 2), (a >> 4) + b - (b >> 4)


class SfxModel:
    def __init__(self):
        self.lfsr = 0xACE12468
        self.y, self.yp = [0] * NM, [0] * NM
        self.e = [0] * 4                             # pulses: hit soft, hit hard, pot soft, pot hard
        self.ra, self.rb, self.xn = [0, 0], [0, 0], [0, 0]
        self.cnt = [0, 0]
        self.pk = [0, 0, 0]                          # hit soft, hit hard, pot squared
        self.add = [0] * 4; self.tail = [0, 0]; self.trig = [False, False]

    def hit(self, vel):
        if vel < MIN_VEL:
            return
        a, b, s, h = levels(vel)
        self.add[0] = us(self.add[0] + s); self.add[1] = us(self.add[1] + h); self.tail[0] = us(self.tail[0] + s)
        self.pk[0], self.pk[1] = s, h; self.trig[0] = True

    def pocket(self, vel):
        a, b, s, h = levels(max(vel, POT_MIN))
        self.add[2] = us(self.add[2] + s); self.add[3] = us(self.add[3] + h); self.tail[1] = us(self.tail[1] + h)
        self.pk[2] = b; self.trig[1] = True

    def step(self):
        lf = self.lfsr
        n1 = (lf & 0xFFFF) - ((lf & 0x8000) << 1)
        sums = [sat(sum(self.y[:NH]), 21), sat(sum(self.y[NH:]), 21)]   # the recording clips at this level too
        x = [v << 2 for v in self.e]
        ny = []
        for i in range(NM):
            v = 0 if i < NH else 1
            c = COEF[4 * i:4 * i + 4]
            s = c[0] * self.y[i] - c[1] * self.yp[i] + c[2] * x[2 * v + HARD[i]] + c[3] * self.xn[v]
            ny.append(sat((s >> 16) if s >= 0 else -((-s) >> 16), 24))
        self.yp, self.y = self.y, ny
        nxn = [(n1 * max(0, self.ra[v] - self.rb[v])) >> 13 for v in (0, 1)]
        tap = []
        for v, n in ((0, "H"), (1, "P")):
            t = 0
            for i in (1, 2, 3):
                if self.cnt[v] == C[f"T{n}{i}"]:
                    t = C[f"C{n}{i}"]
            tap.append(t)
        t0, t1, t2 = (self.pk[0] * tap[0]) >> 16, (self.pk[1] * tap[0]) >> 16, (self.pk[2] * tap[1]) >> 16
        ks = (C["K_HP"], C["K_HP"], C["K_PP"], C["K_PP"])
        self.e = [us(((self.e[i] * ks[i]) >> 16) + (t0, t1, t2, t2)[i] + self.add[i]) for i in range(4)]
        for v, (kt, ka) in enumerate((("K_HT", "K_HA"), ("K_PT", "K_PA"))):
            self.ra[v] = us(((self.ra[v] * C[kt]) >> 16) + self.tail[v])
            self.rb[v] = us(((self.rb[v] * C[ka]) >> 16) + self.tail[v])
        self.xn = nxn
        # tap counters: restart on an event (the pot starts at a random point, so no two pots are the same)
        for v in (0, 1):
            if self.trig[v]:
                self.cnt[v] = 1 if v == 0 else 1 + ((lf >> 16) & 127)
            elif self.cnt[v] != 0:
                self.cnt[v] = (self.cnt[v] + 1) & 2047
        out = sat((C["G_MIX"] * (sums[0] + sums[1]) + 32768) >> 16, 16)
        for _ in range(32):
            lf = (lf >> 1) ^ (0x80200003 if lf & 1 else 0)
        self.lfsr = lf
        self.add = [0] * 4; self.tail = [0, 0]; self.trig = [False, False]
        return out


def run(events, n):
    m, out, k = SfxModel(), [], 0
    for i in range(n):
        while k < len(events) and events[k][0] == i:
            _, kind, v = events[k]
            m.hit(v) if kind == "hit" else m.pocket(v)
            k += 1
        out.append(m.step())
    return out


ms = lambda t: int(t * FS)


def vector_events():
    ev = [(5, "hit", 2), (ms(.01), "hit", 40), (ms(.10), "hit", 255), (ms(.20), "hit", 200), (ms(.20), "hit", 200),
          (ms(.30), "pocket", 60), (ms(.30) + 7, "hit", 120), (ms(.45), "pocket", 230), (ms(.46), "pocket", 255), (ms(.8), "pocket", 3)]
    ev += [(ms(.60) + 3 * i, "hit", 255) for i in range(20)]
    return sorted(ev), ms(1.4)


def write_consts(path="sfx_consts.vh"):
    with open(path, "w", newline="\n") as f:
        f.write("// generated by sfx_model.py consts - do not edit by hand\n")
        f.write(f"localparam integer NH = {NH};\nlocalparam integer NM = {NM};\n")
        f.write(f"localparam [{NM - 1}:0] HARD = {NM}'b{''.join(str(h) for h in reversed(HARD))};\n")
        for k, v in C.items():
            f.write(f"localparam [15:0] {k:<9s} = 16'd{v};\n")
        f.write("// {mode, 0 A1 | 1 A2 | 2 pulse gain | 3 noise gain}, Q2.16\n")
        f.write("function signed [17:0] coef;\n    input [5:0] a;\n    case (a)\n")
        for i, c in enumerate(COEF):
            f.write(f"        6'd{i}: coef = {'-' if c < 0 else ''}18'sd{abs(c)};\n")
        f.write("        default: coef = 18'sd0;\n    endcase\nendfunction\n")


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "wav"
    if cmd == "consts":
        write_consts()
    elif cmd == "vectors":
        ev, n = vector_events(); out = run(ev, n)
        with open("tb_events.txt", "w") as f:
            f.write(f"{n}\n" + "".join(f"{i} {1 if k == 'hit' else 2} {v}\n" for i, k, v in ev))
        with open("expected_out.txt", "w") as f:
            f.write("\n".join(map(str, out)) + "\n")
        print(f"{len(ev)} events, {n} samples")
    else:
        import wave, struct
        ev = [(ms(.1 + 1.0 * i), "pocket", v) for i, v in enumerate((20, 70, 130, 190, 255))]
        with wave.open("sfx_model_demo.wav", "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(FS)
            w.writeframes(b"".join(struct.pack("<h", v) for v in run(ev, ms(5.2))))
