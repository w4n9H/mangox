#!/usr/bin/env python3
# 机械键盘音 v4 —— v3 的拖音（红轴 2.1ms）不动，只把脆度再推一档。
#
# 提脆的三条路，只用前两条：① 高通上限提高（burst/edge 到 12~14kHz）
#                          ② 新增 sparkle 层（8~14kHz，1.5ms）—— 空气感，不刺耳
# 刻意**不**拉中高频（700~2500）：那会把声音推成"鼠标点击"，而且听久了耳朵累。
import math, random, struct, wave, os

SR = 48000
OUT = "/tmp/sfx5"
os.makedirs(OUT, exist_ok=True)

def n_of(s): return int(SR * s)
def sine(f, n, ph=0.0):
    w = 2 * math.pi * f / SR
    return [math.sin(w * i + ph) for i in range(n)]
def noise(n): return [random.uniform(-1, 1) for _ in range(n)]
def lowpass(x, a):
    y, out = 0.0, []
    for v in x:
        y = a * y + (1 - a) * v
        out.append(y)
    return out
def lp_at(x, fc): return lowpass(x, math.exp(-2 * math.pi * fc / SR))
def bandpass(x, f_lo, f_hi):
    hi, lo = lp_at(x, f_hi), lp_at(x, f_lo)
    return [hi[i] - lo[i] for i in range(len(x))]
def hf_shelf(x, amt, fc=1600):
    l = lp_at(x, fc)
    return [x[i] + amt * (x[i] - l[i]) for i in range(len(x))]
def exp_env(n, tau, attack=0.0002):
    na = max(1, n_of(attack))
    return [min(1.0, i / na) * math.exp(-i / (SR * tau)) for i in range(n)]
def scaled(x, e): return [x[i] * e[i] for i in range(min(len(x), len(e)))]
def mix_into(dst, src, at, g=1.0):
    off = n_of(at)
    for i, v in enumerate(src):
        j = off + i
        if 0 <= j < len(dst):
            dst[j] += v * g
def normalize(x, peak):
    m = max(1e-9, max(abs(v) for v in x))
    return [v / m * peak for v in x]
def fade_out(x, ms=4):
    k = n_of(ms / 1000)
    for i in range(min(k, len(x))):
        x[len(x) - 1 - i] *= i / k
    return x
def save(name, buf, peak):
    buf = normalize(fade_out(list(buf)), peak)
    pcm = b"".join(struct.pack("<h", int(max(-1, min(1, v)) * 32767)) for v in buf)
    with wave.open(os.path.join(OUT, name), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
        w.writeframes(pcm)
    print(f"{name:28s} {len(buf)/SR:5.2f}s", flush=True)

AXES = {
    "red": dict(burst=(2.2, 1.00), edge=(1.8, 0.0018, 1.05), snap=(0.85, 0.70),
                sparkle=0.35, shell=(7.0, 0.0032, 0.24), thock=(205, 0.008, 0.18),
                click=0.0, bump=0.0, shelf=0.68, up=0.46),
    "brown": dict(burst=(2.0, 0.95), edge=(1.8, 0.0018, 0.80), snap=(0.70, 0.55),
                  sparkle=0.30, shell=(7.0, 0.0032, 0.24), thock=(200, 0.008, 0.18),
                  click=0.0, bump=0.55, shelf=0.62, up=0.48),
    "blue": dict(burst=(1.8, 0.90), edge=(1.6, 0.0016, 0.65), snap=(0.70, 0.55),
                 sparkle=0.40, shell=(6.0, 0.0030, 0.18), thock=(225, 0.007, 0.14),
                 click=1.10, bump=0.10, shelf=0.72, up=0.60),
    "silent": dict(burst=(2.2, 0.72), edge=(1.8, 0.0024, 0.42), snap=(0.35, 0.30),
                   sparkle=0.15, shell=(9.0, 0.0045, 0.24), thock=(150, 0.014, 0.30),
                   click=0.0, bump=0.0, shelf=0.34, up=0.28),
}

def key_down(p, pitch=1.0, bright=1.0):
    n = n_of(0.09)
    out = [0.0] * n
    bms, bg = p["burst"]
    mix_into(out, bandpass(noise(n_of(bms / 1000)), 900, 14000), 0.0, bg * bright)
    ems, etau, eg = p["edge"]
    m = n_of(ems / 1000)
    mix_into(out, scaled(bandpass(noise(m), 2000, 12000), exp_env(m, etau)), 0.0, eg * bright * pitch)
    sg, sgm = p["snap"]
    for delay, g in ((0.0, 1.0), (0.0015, sgm)):
        ms = n_of(0.0026)
        spike = scaled(bandpass(noise(ms), 4000, 14000), exp_env(ms, 0.0009))
        mix_into(out, spike, delay, sg * g * bright)
    if p["sparkle"] > 0:                       # 8~14kHz：脆而不刺的那点"空气"
        ms = n_of(0.0018)
        air = scaled(bandpass(noise(ms), 8000, 15000), exp_env(ms, 0.0012))
        mix_into(out, air, 0.0, p["sparkle"] * bright)
    sms, stau, shg = p["shell"]
    mix_into(out, scaled(bandpass(noise(n_of(sms / 1000)), 700, 2600), exp_env(n_of(sms / 1000), stau)), 0.0, shg)
    f, tau, tg = p["thock"]
    mix_into(out, scaled(sine(f * pitch, n), exp_env(n, tau)), 0.0, tg)
    if p["click"] > 0:
        m2 = n_of(0.020)
        mix_into(out, scaled(bandpass(noise(m2), 2400, 10000), exp_env(m2, 0.0045)), 0.0, p["click"] * bright)
    if p["bump"] > 0:
        m3 = n_of(0.020)
        mix_into(out, scaled(bandpass(noise(m3), 900, 3200), exp_env(m3, 0.005)), 0.0, p["bump"])
    return hf_shelf(out, p["shelf"])

def key_up(p, pitch=1.0):
    n = n_of(0.045)
    out = [0.0] * n
    m = n_of(0.0016)
    mix_into(out, bandpass(noise(m), 3000, 14000), 0.0, p["up"] * pitch)
    if p["click"] > 0:
        m2 = n_of(0.012)
        mix_into(out, scaled(bandpass(noise(m2), 2400, 10000), exp_env(m2, 0.0025)), 0.0, p["click"] * 0.5)
    return hf_shelf(out, p["shelf"] * 0.6)

def run(axis, count=14, seed=9, p=None):
    p = p or AXES[axis]
    random.seed(seed)
    out = [0.0] * n_of(0.05 + count * 0.19)
    t = 0.02
    for _ in range(count):
        pitch = 1 + random.uniform(-0.05, 0.05)
        bright = 1 + random.uniform(-0.12, 0.12)
        mix_into(out, key_down(p, pitch, bright), t, 0.88 + random.uniform(-0.08, 0.08))
        hold = random.uniform(0.050, 0.090)
        mix_into(out, key_up(p, pitch), t + hold, 0.9)
        t += hold + random.uniform(0.040, 0.090)
    return out

for a in AXES:
    save(f"axis-{a}-run.wav", run(a), 0.62)
    save(f"axis-{a}.wav", key_down(AXES[a]), 0.45)

def compare():
    seg = [run(a, count=8, seed=51 + i) for i, a in enumerate(["red", "brown", "blue", "silent"])]
    out = [0.0] * (sum(len(s) for s in seg) + n_of(0.45 * len(seg)))
    t = 0.0
    for s in seg:
        mix_into(out, s, t)
        t += len(s) / SR + 0.45
    return out
save("compare-red-brown-blue-silent.wav", compare(), 0.62)

# ── 再上一档的备选（v4+）：要是 v4 还想再脆，听这个 ─────────────────
plus = dict(AXES["red"])
plus.update(edge=(1.6, 0.0016, 1.20), snap=(1.00, 0.85), sparkle=0.60,
            shelf=0.85, thock=(210, 0.007, 0.14), shell=(6.5, 0.0030, 0.20))
save("red-v4-plus-run.wav", run("red", count=8, seed=61, p=plus), 0.62)

def ab():
    out = [0.0] * n_of(0.05 + 0.35 + 8 * 0.19 * 2 + 0.3)
    a = run("red", count=8, seed=71)
    b = run("red", count=8, seed=71, p=plus)
    mix_into(out, a, 0.02)
    mix_into(out, b, 0.02 + len(a) / SR + 0.35)
    return out
save("red-v4-vs-v4plus.wav", ab(), 0.62)
print("done", flush=True)
