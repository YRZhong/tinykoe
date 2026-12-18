"""Synthesizes the promo's 30 s soundtrack (soft pads, a plucked arpeggio,
and UI clicks synced to the demo) so the video carries no licensed audio.
    python3 music.py music.wav
"""
import sys
import wave
import numpy as np

SR = 44100
DUR = 30.0
n = int(SR * DUR)
t = np.arange(n) / SR
out = np.zeros((n, 2))

def midi(m):
    return 440.0 * 2 ** ((m - 69) / 12)

def env(length, attack, release):
    e = np.ones(length)
    a, r = int(attack * SR), int(release * SR)
    e[:a] = np.linspace(0, 1, a) ** 2
    e[-r:] *= np.linspace(1, 0, r) ** 2
    return e

def add(signal, start, pan=0.0, gain=1.0):
    i = int(start * SR)
    j = min(n, i + len(signal))
    if j <= i:
        return
    l, r = np.cos((pan + 1) * np.pi / 4), np.sin((pan + 1) * np.pi / 4)
    out[i:j, 0] += signal[: j - i] * gain * l
    out[i:j, 1] += signal[: j - i] * gain * r

# Fmaj9 - Am7 - Dm9 - Bbmaj7(#11) ... ~ 3.75 s per chord, 8 chords
chords = [
    [41, 53, 57, 60, 64, 67],
    [45, 52, 55, 60, 64, 67],
    [38, 53, 57, 60, 62, 64],
    [46, 50, 53, 57, 60, 64],
]
bar = 3.75
for k in range(8):
    notes = chords[k % 4]
    start = k * bar
    length = int((bar + 1.2) * SR)
    tt = np.arange(length) / SR
    e = env(length, 0.9, 1.4)
    # pad: two slightly detuned sines + a soft octave, per chord tone
    for idx, m in enumerate(notes[1:]):
        f = midi(m)
        v = (np.sin(2 * np.pi * f * tt) + 0.6 * np.sin(2 * np.pi * f * 1.003 * tt + 1.0)
             + 0.15 * np.sin(2 * np.pi * 2 * f * tt))
        add(v * e, start, pan=-0.5 + idx * 0.25, gain=0.028)
    # bass
    fb = midi(notes[0])
    add((np.sin(2 * np.pi * fb * tt) + 0.2 * np.sin(4 * np.pi * fb * tt)) * env(length, 0.05, 1.0), start, gain=0.07)
    # plucked arpeggio, eighth notes at 128 bpm, from 3.6 s until the end card
    step = 60 / 128 / 2
    arp = [notes[2] + 12, notes[3] + 12, notes[4] + 12, notes[5] + 12, notes[4] + 12, notes[3] + 12]
    i = 0
    while i * step < bar:
        at = start + i * step
        if 3.6 <= at < 27.6:
            f = midi(arp[i % len(arp)])
            L = int(0.9 * SR)
            pt = np.arange(L) / SR
            pluck = (np.sin(2 * np.pi * f * pt) + 0.3 * np.sin(4 * np.pi * f * pt)) * np.exp(-pt * 6.5)
            pluck[:80] *= np.linspace(0, 1, 80)
            add(pluck, at, pan=0.35 if i % 2 else -0.35, gain=0.05)
        i += 1

# final chime on the end card
for m, d in [(72, 0.0), (76, 0.08), (79, 0.16), (84, 0.24)]:
    L = int(2.5 * SR)
    pt = np.arange(L) / SR
    f = midi(m)
    add((np.sin(2 * np.pi * f * pt) + 0.25 * np.sin(2 * np.pi * 3 * f * pt)) * np.exp(-pt * 2.2), 27.4 + d, gain=0.05)

def click(at, freq, gain):
    L = int(0.06 * SR)
    pt = np.arange(L) / SR
    add(np.sin(2 * np.pi * freq * pt) * np.exp(-pt * 90), at, gain=gain)

# demo sync: key down, key up, "done"
click(5.0, 1900, 0.16)
click(11.0, 1500, 0.14)
for m, d in [(84, 0.0), (91, 0.07)]:
    L = int(0.8 * SR)
    pt = np.arange(L) / SR
    add(np.sin(2 * np.pi * midi(m) * pt) * np.exp(-pt * 7), 11.5 + d, gain=0.06)

# a cheap room: a few feedback-free taps
wet = np.zeros_like(out)
for delay, g in [(0.083, 0.35), (0.149, 0.25), (0.231, 0.18), (0.337, 0.12)]:
    d = int(delay * SR)
    wet[d:, 0] += out[:-d, 1] * g
    wet[d:, 1] += out[:-d, 0] * g
out += wet

# fades and normalize
fi, fo = int(0.8 * SR), int(1.6 * SR)
out[:fi] *= np.linspace(0, 1, fi)[:, None]
out[-fo:] *= np.linspace(1, 0, fo)[:, None]
out *= 0.7 / np.max(np.abs(out))

with wave.open(sys.argv[1] if len(sys.argv) > 1 else "music.wav", "wb") as w:
    w.setnchannels(2)
    w.setsampwidth(2)
    w.setframerate(SR)
    w.writeframes((out * 32767).astype("<i2").tobytes())
