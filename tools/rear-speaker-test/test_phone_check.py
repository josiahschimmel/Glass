#!/usr/bin/env python3
"""phone_check.py against made-up recordings where the answer is known.
build.sh runs it, along with one recording from the full simulation in tests.cpp."""
import re

import numpy as np

from phone_check import EACH, RATE, analyse, receiver

BEFORE, AFTER = 8, 8  # seconds of film around the check


def film(seconds, seed):
    """Noise that comes and goes and changes colour, roughly like a busy scene."""
    g = np.random.default_rng(seed)
    n = int(seconds * RATE)
    out = np.zeros(n)
    for low, high in ((200, 700), (700, 2500), (2500, 6000)):
        spectrum = np.fft.rfft(g.standard_normal(n))
        hz = np.fft.rfftfreq(n, 1 / RATE)
        spectrum[(hz < low) | (hz > high)] = 0
        points = g.uniform(0.1, 1, n // 4000 + 2)
        out += np.fft.irfft(spectrum, n) * np.interp(np.arange(n), np.arange(len(points)) * 4000, points)
    return out / out.std()


def later(x, ms):
    n = int(round(ms * RATE / 1000))
    return np.concatenate([np.zeros(n), x[:-n]]) if n > 0 else np.concatenate([x[-n:], np.zeros(-n)]) if n < 0 else x


def room(first, second, seed=1, rears=0.5, echoes=((23, 0.3), (61, -0.25)), check=True):
    """The Arc, its echoes and the rears, off by `first` ms and then by `second`.
    Either may be a function of the second within the half; None is silence."""
    f = film(BEFORE + 2 * EACH + AFTER, seed)
    t = np.arange(len(f)) / RATE - BEFORE
    out = f + sum(a * later(f, ms) for ms, a in echoes)
    for error, start, nominal in ((first, 0, 110), (second, EACH, -70)):
        if not check or error is None:
            continue
        for s in range(EACH):  # a second at a time, so it can move
            e = error(s) if callable(error) else error
            if e is not None:
                out = out + rears * later(f, nominal + e) * ((t >= start + s) & (t < start + s + 1))
    return out + 0.05 * np.random.default_rng(seed + 100).standard_normal(len(f))


failures = 0


def check(name, sound, code, first=None, second=None, says=()):
    global failures
    got, lines, halves = analyse(sound)
    text = "\n".join(lines)
    wrong = []
    if got != code and not (isinstance(code, tuple) and got in code):
        wrong.append(f"code {got}, not {code}")
    for want, half in zip((first, second), halves):
        if want is not None and abs(half.error - want) > 0.5:
            wrong.append(f"{half.name} {half.error:+.1f}, not {want:+.1f}")
    if first is not None and len(halves) < 2:
        wrong.append("halves missing")
    wrong += [f"doesn't say {s!r}" for s in says if s not in text]
    if got == 1 and re.search(r"half: |\+\d|43", text):
        wrong.append("gives numbers with nothing behind them")
    if got == 2 and not text.startswith("NOT AN ANSWER"):
        wrong.append("numbers not marked as no answer")
    if got != 0 and "In normal listening" in text:
        wrong.append("gives an answer it shouldn't")
    print(f"  {'FAIL' if wrong else 'ok'}  {name}")
    if wrong:
        failures += 1
        print("    " + "; ".join(wrong) + "\n    " + text.replace("\n", "\n    "))


for i, e in enumerate((0, 6, -11, 28, -38)):
    check(f"both halves {e:+} ms", room(e, e, seed=i), 0, e, e, ["First half", "Second half", "windows", "full spread"])
check("halves 1 ms apart", room(3, 4), 0, 3, 4)
for i in range(3):
    check(f"faint rears, film {i}", room(-7, -7, seed=40 + i, rears=0.1), 0, -7, -7)
# A middle value would say "in time" for the first and the last of these.
check("halves 6 ms apart, either side of zero", room(-3, 3), 2, -3, 3, ["halves differ by 6"])
check("halves 3 ms apart", room(8, 11), 2, 8, 11, ["halves differ by 3"])
check("halves 9 ms apart", room(-4.5, 4.5), 2, -4.5, 4.5, ["halves differ by 9"])
# At 20 both gaps are the same one, so there is nothing to tell it from an echo by.
check("20 ms early", room(-20, -20), 1, says=["INCONCLUSIVE", "POSSIBLY A ROOM ECHO"])
check("18 ms early", room(-18, -18), 2, -18, -18, ["POSSIBLY A ROOM ECHO"])
check("second half missing", room(5, None), 1, says=["INCONCLUSIVE"])
check("first half missing", room(None, 5), 1, says=["INCONCLUSIVE"])
check("rears stop 10 s into the second half", room(5, lambda s: 5 if s < 10 else None), 1, says=["INCONCLUSIVE"])
# What long overlapping windows let through: ten seconds of thirty gone or elsewhere.
gone = lambda e: lambda s: e if s < 20 else None
moved = lambda e: lambda s: e if s < 20 else e + 28
check("last 10 s of the second half silent", room(6, gone(6)), 2, 6, 6, ["end of the second half doesn't show", "end MISSING"])
check("last 10 s of the first half silent", room(gone(6), 6), 2, 6, 6, ["end of the first half doesn't show"])
check("last 10 s of the second half 28 ms off", room(6, moved(6)), 2, 6, 6, ["somewhere else, about 28 ms"])
check("last 10 s of the first half 28 ms off", room(moved(6), 6), 2, 6, 6, ["somewhere else, about 28 ms"])
check("middle 10 s of the second half silent", room(-4, lambda s: None if 10 <= s < 20 else -4), (1, 2), says=[])
check("5 s of the first half 28 ms off", room(lambda s: 33 if 10 <= s < 15 else 5, 5), 2, 5, 5, ["from 10 to 15 s of the first half"])
check("rears wander 12 ms in the first half", room(lambda s: -6 + 0.4 * s, 0), 1, says=["INCONCLUSIVE"])
check("rears too faint", room(5, 5, rears=0.004), 1, says=["INCONCLUSIVE"])
for i in range(6):
    check(f"no phone check at all, film {i}", room(0, 0, seed=20 + i, check=False), 1, says=["INCONCLUSIVE"])
check("no check, a strong echo at 90 ms", room(0, 0, check=False, echoes=((90, 0.6),)), 1, says=["INCONCLUSIVE", "POSSIBLY A ROOM ECHO"])
check("too short", room(0, 0)[: 40 * RATE], 1, says=["too short"])
check("silence", np.zeros(76 * RATE), 1, says=["INCONCLUSIVE"])
for name, text, want in (("finished", "ARE THE REARS IN TIME? Phone check finished: 60 seconds without a break, with the slider at 0 ms.", True),
                         ("cancelled", "Phone check STOPPED EARLY: the laptop's sound skipped.", False),
                         ("not done", "Phone check: not done.", False), ("no line", "", False)):
    ok = receiver(text)[0] == want
    failures += not ok
    print(f"  {'ok' if ok else 'FAIL'}  report says {name}")
print(f"{failures} FAILED" if failures else "all passed")
raise SystemExit(1 if failures else 0)
