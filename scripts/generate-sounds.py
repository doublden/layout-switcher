#!/usr/bin/env python3
"""Synthesize original, non-musical, softly damped UI cues; no samples."""
import math
import random
import struct
import wave
from pathlib import Path

RATE = 48000
OUTPUT = Path(__file__).resolve().parents[1] / "Resources" / "Sounds"
TAU = math.tau

# Independent damped resonators, rounded attacks, filtered noise and a smooth tail.
def make(name, duration, impulses, peak):
    rng = random.Random(1701)
    frames = []
    filtered = 0.0
    for i in range(round(duration * RATE)):
        t = i / RATE
        filtered = .83 * filtered + .17 * rng.uniform(-1, 1)
        value = 0.0
        for delay, attack, modes, noise_level in impulses:
            local = t - delay
            if local < 0:
                continue
            rise = .5 - .5 * math.cos(math.pi * min(1.0, local / attack))
            resonance = sum(amp * math.exp(-local / decay) * math.sin(TAU * hz * local)
                            for hz, amp, decay in modes)
            value += rise * (resonance + filtered * noise_level * math.exp(-local / .009))
        tail = .5 - .5 * math.cos(math.pi * min(1.0, max(0.0, (duration - t) / .022)))
        frames.append(value * tail)
    gain = peak / (max(abs(sample) for sample in frames) or 1.0)
    with wave.open(str(OUTPUT / (name + '.wav')), 'wb') as target:
        target.setnchannels(1)
        target.setsampwidth(2)
        target.setframerate(RATE)
        target.writeframes(b''.join(struct.pack('<h', round(sample * gain * 32767)) for sample in frames))

OUTPUT.mkdir(parents=True, exist_ok=True)
# A recessed mechanical confirmation: rounded movement followed by a tiny settling tap.
make('soft', .19, [(0, .004, [(525, .42, .028), (810, .26, .019), (1430, .09, .010)], .22),
                    (.036, .006, [(390, .16, .022), (760, .09, .013)], .09)], .15)
# A short muted touch, with fewer bright partials than the previous version.
make('tick', .115, [(0, .005, [(670, .42, .017), (1210, .16, .012), (1930, .04, .008)], .10)], .12)
# A subdued glassy resonance (single, non-melodic cue).
make('chime', .22, [(0, .009, [(720, .40, .047), (1450, .13, .034), (2240, .04, .017)], .025)], .13)
