"""Compare rtl_out.txt (from tb_snooker_sfx.v) with expected_out.txt (from sfx_model.py vectors).
Also writes rtl_out.wav so the RTL output can be listened to."""
import struct
import sys
import wave

exp = [int(v) for v in open("expected_out.txt").read().split()]
rtl = [int(v) for v in open("rtl_out.txt").read().split()]
print(f"expected {len(exp)} samples, rtl {len(rtl)} samples")

bad = [i for i in range(min(len(exp), len(rtl))) if exp[i] != rtl[i]]
if len(exp) == len(rtl) and not bad:
    print("PASS: RTL matches the golden model bit-exactly")
    ok = True
else:
    ok = False
    print(f"FAIL: {len(bad)} mismatches" + (f", first at sample {bad[0]}" if bad else ""))
    for i in bad[:10]:
        print(f"  sample {i}: expected {exp[i]}  rtl {rtl[i]}")
    for off in range(-3, 4):  # hint if it is only an alignment problem
        if off and all(exp[i] == rtl[i + off] for i in range(10, min(len(exp), len(rtl)) - 10)):
            print(f"  hint: RTL equals model shifted by {off} samples (event/sample alignment issue)")

with wave.open("rtl_out.wav", "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000)
    w.writeframes(b"".join(struct.pack("<h", v) for v in rtl))
print("wrote rtl_out.wav")
sys.exit(0 if ok else 1)
