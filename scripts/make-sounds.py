#!/usr/bin/env python3
"""Generate NeneOS's system sounds (small 48 kHz mono WAVs, no samples from
anywhere else): python3 scripts/make-sounds.py overlay/usr/share/nene/sounds"""
import math, struct, sys, wave, os

RATE = 48000

def tone(freq, dur, vol=0.5, attack=0.004, decay=None, harmonics=(1.0, 0.25, 0.08)):
    n = int(RATE * dur)
    out = []
    for i in range(n):
        t = i / RATE
        env = min(1.0, t / attack) * math.exp(-t / (decay or dur / 4))
        s = sum(a * math.sin(2 * math.pi * freq * (k + 1) * t) for k, a in enumerate(harmonics))
        out.append(vol * env * s / sum(harmonics))
    return out

def mix(*parts):
    """parts: (offset_seconds, samples)"""
    n = max(int(o * RATE) + len(s) for o, s in parts)
    buf = [0.0] * n
    for o, s in parts:
        start = int(o * RATE)
        for i, v in enumerate(s):
            buf[start + i] += v
    return buf

def save(path, samples):
    peak = max(1e-9, max(abs(v) for v in samples))
    k = min(1.0, 0.9 / peak)
    with wave.open(path, 'wb') as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE)
        w.writeframes(b''.join(struct.pack('<h', int(v * k * 32767)) for v in samples))

d = sys.argv[1] if len(sys.argv) > 1 else '.'
os.makedirs(d, exist_ok=True)
# volume feedback: a short soft "tick"
save(f'{d}/volume.wav', tone(1046.5, 0.07, 0.5, decay=0.018))
# notification: two-note chime (E6, A6)
save(f'{d}/notify.wav', mix((0, tone(1318.5, 0.35, 0.45, decay=0.09)), (0.09, tone(1760, 0.45, 0.45, decay=0.12))))
# sign-in: rising arpeggio (C5 E5 G5 C6)
save(f'{d}/login.wav', mix(*[(i * 0.085, tone(f, 0.6, 0.35, decay=0.16)) for i, f in enumerate((523.25, 659.25, 783.99, 1046.5))]))
# error / not allowed: low double bump
save(f'{d}/error.wav', mix((0, tone(311.1, 0.16, 0.5, decay=0.05)), (0.12, tone(261.6, 0.22, 0.5, decay=0.07))))
# device connected / disconnected
save(f'{d}/plug.wav', mix((0, tone(880, 0.18, 0.4, decay=0.05)), (0.07, tone(1318.5, 0.25, 0.4, decay=0.07))))
save(f'{d}/unplug.wav', mix((0, tone(1318.5, 0.18, 0.4, decay=0.05)), (0.07, tone(880, 0.25, 0.4, decay=0.07))))
