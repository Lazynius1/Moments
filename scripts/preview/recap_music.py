#!/usr/bin/env python3
"""Música original del resumen anual (sintetizada aquí, sin derechos de terceros).

Pop electrónico luminoso a 112 BPM en La mayor con estructura de canción para que no canse:
intro (pad + arpegio) → estrofa (batería suave, progresión A–E–F#m–D, gancho melódico) →
puente sin batería con subida → estribillo (progresión D–A–E–F#m, contramelodía, palmas y
charles a semicorcheas) → final con acorde largo. Pensada para sonar en bucle sin cortes duros.

Uso: python3 scripts/preview/recap_music.py <salida.wav>
Requiere numpy.
"""

import sys
import wave

import numpy as np

SR = 44100
BPM = 112
BEAT = 60 / BPM
BAR = 4 * BEAT
OUT = sys.argv[1]
rng = np.random.default_rng(11)

# Secciones en compases
SECTIONS = [("intro", 2), ("verse", 8), ("bridge", 2), ("chorus", 8), ("outro", 2)]
TOTAL_BARS = sum(n for _, n in SECTIONS)
N = int(TOTAL_BARS * BAR * SR) + SR
buses = {name: np.zeros(N) for name in ("pad", "pluck", "lead", "bass", "kick", "clap", "hats", "fx")}


def midi(n):
    return 440.0 * 2 ** ((n - 69) / 12)


def lowpass(x, cutoff):
    a = np.exp(-2 * np.pi * cutoff / SR)
    y = np.empty_like(x)
    acc = 0.0
    for i, v in enumerate(x):
        acc = (1 - a) * v + a * acc
        y[i] = acc
    return y


def env(n, attack, release):
    e = np.ones(n)
    a = max(1, int(attack * SR))
    r = max(1, int(release * SR))
    e[:a] = np.linspace(0, 1, a)
    e[-r:] *= np.linspace(1, 0, r)
    return e


def saw(freq, n, detune=0.0):
    t = np.arange(n) / SR
    return 2 * ((t * freq * (1 + detune)) % 1) - 1


def add(bus, start, sig):
    i = int(round(start * SR))
    if i < 0:
        sig, i = sig[-i:], 0
    sig = sig[: N - i]
    buses[bus][i: i + len(sig)] += sig


def pluck(note, length, gain=0.5, decay=8.0):
    n = int(length * SR)
    t = np.arange(n) / SR
    f = midi(note)
    tone = np.sin(2 * np.pi * f * t) + 0.35 * np.sin(4 * np.pi * f * t) + 0.12 * np.sin(6 * np.pi * f * t)
    return tone * np.exp(-t * decay) * gain


def lead(note, length, gain=0.32):
    """Voz principal: onda triangular con vibrato suave y ataque corto."""
    n = int(length * SR)
    t = np.arange(n) / SR
    f = midi(note) * (1 + 0.004 * np.sin(2 * np.pi * 5.2 * t) * np.clip(t * 3, 0, 1))
    phase = np.cumsum(f) / SR
    tri = 2 * np.abs(2 * (phase % 1) - 1) - 1
    return tri * env(n, 0.015, min(0.12, length * 0.4)) * gain


# Progresiones (raíz, tríada) — estrofa: A E F#m D · estribillo: D A E F#m
VERSE = [(45, [57, 61, 64]), (40, [56, 59, 64]), (42, [57, 61, 66]), (38, [57, 62, 66])]
CHORUS = [(38, [57, 62, 66]), (45, [57, 61, 64]), (40, [56, 59, 64]), (42, [57, 61, 66])]
# Gancho de dos compases (nota MIDI, inicio en tiempos, duración en tiempos); None = silencio
HOOK_A = [(76, 0, 1), (78, 1, .5), (76, 1.5, .5), (73, 2, 1.5), (71, 4, 1), (73, 5, .5), (76, 5.5, 1.5), (69, 7, 1)]
HOOK_B = [(76, 0, .5), (78, .5, .5), (81, 1, 1.5), (78, 2.5, .5), (76, 3, 1), (73, 4, 1), (76, 5, 1), (78, 6, 2)]
CHORUS_HOOK = [(81, 0, 1.5), (80, 1.5, .5), (78, 2, 1), (76, 3, 1), (78, 4, 1.5), (81, 5.5, .5), (83, 6, 1), (81, 7, 1)]

t = 0.0
bar_index = 0
for name, bars in SECTIONS:
    for b in range(bars):
        start = t + b * BAR
        prog = CHORUS if name == "chorus" else VERSE
        root, chord = prog[b % 4]
        n = int(BAR * SR)

        # Pad (siempre, más abierto en el estribillo)
        voices = chord + ([chord[0] + 12] if name == "chorus" else [])
        pad = sum(saw(midi(m), n, d) for m in voices for d in (-0.005, 0.005)) / (2 * len(voices))
        add("pad", start, pad * env(n, 0.3 if name != "chorus" else 0.08, 0.35) * (1.2 if name in ("bridge", "outro") else 1))

        # Arpegio: patrón distinto en estrofa y estribillo
        pattern = [0, 1, 2, 1, 0, 2, 1, 2] if name != "chorus" else [0, 2, 1, 2, 0, 3, 2, 1]
        notes = chord + [chord[0] + 12]
        if name != "outro":
            for k in range(8):
                add("pluck", start + k * BEAT / 2, pluck(notes[pattern[k]] + 12, 0.3, 0.45 if name != "bridge" else 0.3))

        # Gancho melódico
        if name in ("verse", "chorus"):
            phrase = CHORUS_HOOK if name == "chorus" else (HOOK_A if (b // 2) % 2 == 0 else HOOK_B)
            if b % 2 == 0:
                for note, beat, dur in phrase:
                    add("lead", start + beat * BEAT, lead(note - (12 if name == "verse" else 0), dur * BEAT))
            if name == "chorus" and b % 2 == 1:
                # Respuesta de contramelodía una octava abajo
                for note, beat, dur in HOOK_B[:4]:
                    add("lead", start + beat * BEAT, lead(note - 12, dur * BEAT, 0.2))

        # Bajo y batería
        if name in ("verse", "chorus"):
            for k in range(8):
                ln = int(BEAT / 2 * SR * 0.85)
                octave = 12 if (name == "chorus" and k % 2 == 1) else 0
                add("bass", start + k * BEAT / 2, saw(midi(root + octave), ln) * env(ln, 0.004, 0.04))
            for k in range(4):
                kick_on = name == "chorus" or k in (0, 2)
                if kick_on:
                    ln = int(0.32 * SR)
                    tt = np.arange(ln) / SR
                    f = 48 + 95 * np.exp(-tt * 30)
                    add("kick", start + k * BEAT, np.sin(2 * np.pi * np.cumsum(f) / SR) * np.exp(-tt * 8))
                if k in (1, 3):
                    ln2 = int(0.2 * SR)
                    noise = rng.uniform(-1, 1, ln2) * np.exp(-np.arange(ln2) / SR * 20)
                    add("clap", start + k * BEAT, noise * (1 if name == "chorus" else 0.6))
            steps = 16 if name == "chorus" else 8
            for k in range(steps):
                ln3 = int(0.04 * SR)
                hn = rng.uniform(-1, 1, ln3)
                hn = hn - lowpass(hn, 7000)
                accent = 1.0 if k % 2 == 0 else 0.55
                add("hats", start + k * BAR / steps, hn * np.exp(-np.arange(ln3) / SR * 70) * accent)
        bar_index += 1

    if name == "bridge":
        # Subida de ruido y redoble antes del estribillo
        sec_start = t
        riser_len = int(bars * BAR * SR)
        r = rng.uniform(-1, 1, riser_len) * np.linspace(0, 1, riser_len) ** 2.2
        add("fx", sec_start, (r - lowpass(r, 1800)) * 0.5)
        for k in range(16):
            ln = int(0.08 * SR)
            add("clap", sec_start + bars * BAR - BAR + k * BAR / 16, rng.uniform(-1, 1, ln) * np.exp(-np.arange(ln) / SR * 40) * (k / 16))
    t += bars * BAR

# Acorde final largo
end_start = t - 2 * BAR
n = N - int(end_start * SR)
final = sum(saw(midi(m), n, d) for m in [57, 61, 64, 69, 73] for d in (-0.004, 0.004)) / 10
add("pad", end_start, final * env(n, 0.05, 3.0) * 1.1)

pad = lowpass(buses["pad"], 2000)
bass = lowpass(buses["bass"], 520)
lead_bus = lowpass(buses["lead"], 5200)

# Bombeo del pad y el bajo con el bombo
duck = np.ones(N)
kick_env = np.abs(buses["kick"])
for i in range(0, N, 256):
    if kick_env[i: i + 256].max() > 0.6:
        ln = int(BEAT * 0.9 * SR)
        duck[i: i + ln] = np.minimum(duck[i: i + ln], 0.45 + 0.55 * np.linspace(0, 1, len(duck[i: i + ln])) ** 0.7)

mix = (0.42 * pad * duck + 0.26 * buses["pluck"] + 0.34 * lead_bus + 0.5 * bass * duck +
       0.85 * buses["kick"] + 0.22 * buses["clap"] + 0.16 * buses["hats"] + 0.5 * buses["fx"])
mix *= env(N, 0.6, 2.0)
mix /= np.max(np.abs(mix)) + 1e-9
mix *= 0.9

wide = 0.14 * (lowpass(buses["pluck"], 3500) - 0.25 * pad) + 0.06 * lead_bus
left = np.clip(mix + wide, -1, 1)
right = np.clip(mix - wide, -1, 1)
data = (np.stack([left, right], axis=1) * 32767).astype(np.int16)
with wave.open(OUT, "wb") as w:
    w.setnchannels(2)
    w.setsampwidth(2)
    w.setframerate(SR)
    w.writeframes(data.tobytes())
print(f"Música del resumen: {OUT} ({N / SR:.1f} s, {TOTAL_BARS} compases)")
