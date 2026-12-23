#!/usr/bin/env python3
"""How far off the rears were, from a phone recording. Knows nothing of the laptop
program's clocks or measurements, so it can disagree with them.

    phone_check.py RECORDING        (needs numpy, and ffmpeg for anything but .f32)

During the phone check (HOW-TO.txt) the rears play the front's sound as well, meant to
be 110 ms behind the Arc for 30 s and then 70 ms ahead of it. So the recording matches
itself at two gaps, one after the other. Off by e, they come out as 110 + e and 70 - e:
one number has to explain both, or the check wasn't there.
Echoes in the room don't change between the two, so they are taken out.
"""
import subprocess
import sys

import numpy as np

RATE = 16000
WINDOW, STEP = 10, 2   # seconds
LATE, EARLY = 110, 70  # ms, as in engine.h (kPhoneLate, kPhoneEarly)
EACH = 30              # seconds of each (kPhoneEach)
SPAN = 45              # ms of error looked for, either way
WANDER = 2.5           # ms the rears may move during the check


def load(path):
    if path.endswith(".f32"):
        raw = np.fromfile(path, np.float32)
        spectrum = np.fft.rfft(raw)
        return np.fft.irfft(spectrum[: len(raw) // 6 + 1], len(raw) // 3)
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-ac", "1", "-ar", str(RATE), "-f", "f32le", "-"],
                         stdout=subprocess.PIPE, check=True).stdout
    return np.frombuffer(raw, np.float32)


def gaps(sound):
    """The recording against itself, whitened: one curve of match by gap."""
    n = 1 << int(np.ceil(np.log2(2 * len(sound))))
    power = np.abs(np.fft.rfft(sound - sound.mean(), n)) ** 2
    width = int(60 * n / RATE)
    level = np.convolve(power, np.ones(width) / width, "same") + 1e-20
    hz = np.fft.rfftfreq(n, 1 / RATE)
    white = np.where((hz > 200) & (hz < 6000), power / level, 0)
    analytic = np.zeros(n, complex)
    analytic[: len(white)] = white
    return np.abs(np.fft.ifft(analytic))[: int(0.3 * RATE)]


def main(path):
    sound = load(path)
    curves = [gaps(sound[i * RATE:(i + WINDOW) * RATE]) for i in range(0, len(sound) // RATE - WINDOW + 1, STEP)]
    inside = (EACH - WINDOW) // STEP + 1  # windows wholly inside one half of the check
    second = EACH // STEP
    if len(curves) < second + inside:
        print("NOT CLEAR: the recording is too short. It has to hold the whole minute of the phone check.")
        return 1
    curves = np.array(curves)
    # The room's own echoes are there all along; a gap of the check's is not.
    curves -= np.percentile(curves, 25, axis=0)
    curves /= np.std(curves[:, int(0.02 * RATE):], axis=1, keepdims=True) + 1e-12
    # Every start and every error, scored by the match at both gaps they call for.
    # The rears may wander by a millisecond or two during the minute, so a near
    # miss counts as a hit here; where they really were is read off afterwards.
    per_ms = RATE / 1000
    slack = int(WANDER * per_ms)
    near = np.max([np.roll(curves, d, axis=1) for d in range(-slack, slack + 1)], axis=0)
    errors = np.arange(-SPAN, SPAN + 1e-9, 1 / per_ms)
    late = np.rint((LATE + errors) * per_ms).astype(int)
    early = np.rint((EARLY - errors) * per_ms).astype(int)
    halves = lambda t: (slice(t, t + inside), slice(t + second, t + second + inside))
    best = None
    for t in range(len(curves) - second - inside + 1):
        one, two = halves(t)
        both = np.minimum(near[one].mean(axis=0)[late], near[two].mean(axis=0)[early])  # one gap alone is no evidence
        k = int(both.argmax())
        if best is None or both[k] > best[0]:
            best = (both[k], t, k, both)
    score, t, k, both = best
    rival = both[np.abs(errors - errors[k]) > 2 * WANDER + 1].max()
    print(f"best fit {score:.1f}, next best {rival:.1f}")
    if score < 3.5 or score < 1.35 * rival:
        print("NOT CLEAR: the phone check doesn't show in this recording, so it proves nothing either way.")
        return 1
    found = []
    for part, gap, sign in zip(halves(t), (LATE + errors[k], EARLY - errors[k]), (1, -1)):
        lo = int((gap - 2 * WANDER) * per_ms)
        piece = curves[part][:, lo:int((gap + 2 * WANDER) * per_ms) + 1]
        rows = piece.max(axis=1) > 3
        at = (piece.argmax(axis=1)[rows] + lo) / per_ms
        if len(at) == 0:
            print("NOT CLEAR: one half of the phone check doesn't show in this recording.")
            return 1
        found.append(sign * (at - (LATE if sign > 0 else EARLY)))
    error = (np.median(found[0]) + np.median(found[1])) / 2
    print(f"In normal listening the rears are {abs(error):.1f} ms {'late' if error > 0 else 'early'} at the phone.")
    print(f"By halves of the minute: {np.median(found[0]):+.1f} and {np.median(found[1]):+.1f} ms (+ is late).")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
