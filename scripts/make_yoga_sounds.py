#!/usr/bin/env python3
"""Generates the yoga cue sounds (ADDENDUM P) into app/assets/sounds/:

  yoga_drum.wav  a single soft, low drum beat (end of a hold)
  yoga_bell.wav  a long, soft, warm bell (end of a set)

Pure Python (wave + math), deterministic: running it twice gives identical
files. Design rules (comfortable on earphones, no clicks):
  * soft attack (raised cosine, drum 12 ms, bell 30 ms), starts and ends at 0
  * low partials only (nothing above ~2.6 kHz), no noise, no hard edges
  * drum peak -15 dBFS, bell peak -17 dBFS

Usage:  python scripts/make_yoga_sounds.py [output_dir]
"""
import math
import os
import struct
import sys
import wave

RATE = 44100


def db_to_lin(db):
    return 10 ** (db / 20.0)


def raised_cos(t, length):
    """0 -> 1 over [0, length] (smooth, zero slope at both ends)."""
    if t >= length:
        return 1.0
    return 0.5 - 0.5 * math.cos(math.pi * t / length)


def normalise(samples, peak_db):
    peak = max(abs(s) for s in samples) or 1.0
    k = db_to_lin(peak_db) / peak
    return [s * k for s in samples]


def drum():
    """Soft low drum: a pitch-dropping sine (~118 -> 62 Hz) plus a quiet
    second partial, quick natural decay."""
    dur = 0.9
    n = int(RATE * dur)
    attack = 0.012
    out = []
    phase = 0.0
    for i in range(n):
        t = i / RATE
        f = 62.0 + 56.0 * math.exp(-t / 0.045)  # pitch settles downward
        phase += 2 * math.pi * f / RATE
        body = math.sin(phase) + 0.25 * math.sin(2.02 * phase) * math.exp(-t / 0.05)
        env = raised_cos(t, attack) * math.exp(-t / 0.16)
        # Last 40 ms fade guarantees an exact-zero tail.
        tail = min(1.0, (dur - t) / 0.04)
        out.append(body * env * tail)
    return normalise(out, -15.0)


# Inharmonic bell partials: (ratio to the strike note, amplitude, decay seconds)
BELL_PARTIALS = [
    (0.50, 0.60, 3.2),   # hum
    (1.00, 1.00, 2.8),   # prime / strike
    (1.19, 0.55, 2.2),   # minor-third tierce
    (1.50, 0.30, 1.8),
    (2.00, 0.45, 1.6),
    (2.51, 0.18, 1.1),
    (2.66, 0.15, 1.0),
    (3.01, 0.10, 0.8),
    (4.17, 0.05, 0.5),
]


def bell():
    """~5 s warm bell around 261.6 Hz (C4): slow decay, soft attack, fade-out."""
    dur = 5.0
    n = int(RATE * dur)
    base = 261.63
    attack = 0.030
    fade = 0.8  # final fade-out to silence
    out = []
    for i in range(n):
        t = i / RATE
        v = 0.0
        for ratio, amp, tau in BELL_PARTIALS:
            f = base * ratio
            if f > 2600:
                continue
            v += amp * math.exp(-t / tau) * math.sin(2 * math.pi * f * t)
        env = raised_cos(t, attack)
        if t > dur - fade:
            env *= 0.5 + 0.5 * math.cos(math.pi * (t - (dur - fade)) / fade)
        out.append(v * env)
    return normalise(out, -17.0)


def write_wav(path, samples):
    with wave.open(path, 'wb') as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(b''.join(struct.pack('<h', int(round(max(-1.0, min(1.0, s)) * 32767))) for s in samples))


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(here, '..', 'app', 'assets', 'sounds')
    os.makedirs(out, exist_ok=True)
    write_wav(os.path.join(out, 'yoga_drum.wav'), drum())
    write_wav(os.path.join(out, 'yoga_bell.wav'), bell())
    print('wrote', os.path.normpath(out))


if __name__ == '__main__':
    main()
