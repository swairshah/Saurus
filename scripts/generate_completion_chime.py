"""Render Saurus's short C-G-E completion chord using only the standard library."""

import math
from pathlib import Path
import struct
import wave

RATE = 48_000
DURATION = 0.60
# Each channel has a slightly different tuning and decay. Times are in ms.
# onset, attack, Hz, amplitude, decay rate, phase, second partial ratio, extra decay
LEFT = (
    (0.48, 3.6, 261.30, .151, 9.5, .85, 1.996, 8.5),
    (18.09, 3.9, 391.62, .125, 12.6, .34, 2.008, 8),
    (36.25, 3.2, 660.66, .085, 10.9, 1.19, 1.997, 11),
)
RIGHT = (
    (0.45, 3.7, 261.35, .151, 10, .80, 1.998, 16.7),
    (18.12, 3.9, 391.97, .123, 14.4, .38, 2.007, 7.5),
    (36.33, 3.1, 660.86, .090, 12.1, 1.55, 1.996, 11.5),
)


def note(t, onset, attack, hz, amplitude, decay, phase, ratio, damping):
    t -= onset / 1000
    if t <= 0:
        return 0
    envelope = min(1000 * t / attack, 1) * math.exp(-decay * t)
    angle = math.tau * hz * t
    fundamental = math.sin(angle + phase)
    second = .23 * math.sin(angle * ratio + 2 * phase) * math.exp(-damping * t)
    third = .038 * math.sin(3 * (angle + phase)) * math.exp(-30 * t)
    return amplitude * envelope * (fundamental + second + third)


def render(path):
    with wave.open(str(path), "wb") as output:
        output.setparams((2, 2, RATE, 0, "NONE", "NONE"))
        frames = bytearray()
        for i in range(round(RATE * DURATION)):
            t = i / RATE
            # Match the reference level at the default 50% volume.
            gain = 2 * min(1, (DURATION - t) / .06)
            for channel in (LEFT, RIGHT):
                sample = gain * sum(note(t, *voice) for voice in channel)
                frames.extend(struct.pack("<h", round(32767 * sample)))
        output.writeframes(frames)


if __name__ == "__main__":
    render(Path(__file__).resolve().parents[1] / "Sources/Saurus/Success.wav")
