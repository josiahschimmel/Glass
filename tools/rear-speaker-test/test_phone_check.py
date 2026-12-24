#!/usr/bin/env python3
"""phone_check.py against made-up recordings where the answer is known.
build.sh runs it, along with one recording from the full simulation in tests.cpp."""
import re

import numpy as np

from phone_check import EACH, GAPS, RATE, analyse, receiver

BEFORE, AFTER = 5.3, 5  # seconds of film around the check


def noise_film(seconds, g):
    """Noise that comes and goes and changes colour, roughly like a busy scene."""
    n = int(seconds * RATE)
    out = np.zeros(n)
    for low, high in ((200, 700), (700, 2500), (2500, 6000)):
        spectrum = np.fft.rfft(g.standard_normal(n))
        hz = np.fft.rfftfreq(n, 1 / RATE)
        spectrum[(hz < low) | (hz > high)] = 0
        points = g.uniform(0.1, 1, n // 4000 + 2)
        out += np.fft.irfft(spectrum, n) * np.interp(np.arange(n), np.arange(len(points)) * 4000, points)
    return out / out.std()


def voiced_film(seconds, g):
    """Voices and held notes: harmonics of a wandering pitch, hisses and pauses. A steady pitch
    matches itself at many gaps, which is what makes real film sound hard."""
    n = int(seconds * RATE)
    out = np.zeros(n)
    at = 0
    while at < n:
        long = int(g.uniform(0.08, 0.5) * RATE)
        end = min(n, at + long)
        t = np.arange(end - at) / RATE
        shape = np.minimum(1, np.minimum(t, t[::-1]) / 0.02)
        kind = g.random()
        if kind < 0.6:
            pitch = np.cumsum(g.uniform(90, 320) * (1 + g.uniform(-0.2, 0.2) * t / max(t[-1], 0.01))) / RATE
            sound = sum(np.sin(2 * np.pi * h * pitch + g.uniform(0, 6)) * g.uniform(0.2, 1) / h ** 0.7 for h in range(1, 24))
        elif kind < 0.8:
            sound = np.diff(g.standard_normal(end - at + 1)) * 1.5
        else:
            sound = 0.02 * g.standard_normal(end - at)
        out[at:end] += shape * sound * g.uniform(0.3, 1)
        at = end
    return out / out.std()


def heard(sound, response):
    size = 1 << int(np.ceil(np.log2(len(sound) + len(response))))
    return np.fft.irfft(np.fft.rfft(sound, size) * np.fft.rfft(response, size), size)[: len(sound)]


def room(straight, g, seconds=0.5):
    """The straight sound, a dozen clear reflections and a tail that dies away. `straight` is its
    share: a soundbar across a living room is mostly room, a laptop beside the phone is not."""
    n = int(seconds * RATE)
    tail = g.standard_normal(n) * 10 ** (-3 * np.arange(n) / n)
    tail[: int(0.004 * RATE)] = 0
    tail *= 0.7 / np.sqrt((tail ** 2).sum())
    for ms in np.sort(g.uniform(1.5, 40, 12)):
        tail[int(ms * RATE / 1000)] += g.choice([-1, 1]) * 0.25 * 10 ** (-ms / 40)
    tail *= np.sqrt((1 - straight) / (tail ** 2).sum())
    tail[0] += np.sqrt(straight)
    return tail


def recording(error, seed=1, film=noise_film, rears=0.6, straight=0.25, check=True, extra=()):
    """The Arc and the rears, `error` ms late: a number, or a function of the second (0 to 59)
    that may answer None for silence. `extra`: echoes of the Arc, (ms, level)."""
    g = np.random.default_rng(seed)
    lead = 0.3  # so the early half has sound to play
    f = film(BEFORE + 2 * EACH + AFTER + 2 * lead, g)
    n = int((BEFORE + 2 * EACH + AFTER) * RATE)
    arc = heard(f, room(straight, g))[int(lead * RATE):][:n]
    for ms, level in extra:
        d = int(ms * RATE / 1000)
        arc[d:] += level * arc[:-d]
    late = np.zeros(n)
    for s, gap in enumerate(GAPS if check else ()):
        e = error(s) if callable(error) else error
        if e is None:
            continue
        i = int((BEFORE + s) * RATE)
        j = int(lead * RATE) + i - int(round((gap + e) * RATE / 1000))
        fade = np.minimum(1, np.arange(RATE + 80) / 80)
        late[i:i + RATE + 80] += (f[j:j + RATE + 80] * fade * fade[::-1])[: n - i]
    out = arc + rears * heard(late, room(0.8, g))
    return out + 0.03 * g.standard_normal(n)


failures = 0


def check(name, sound, code, first=None, second=None, says=(), trouble=None):
    """`trouble`: (half, "silent" or "moved", from second, to second, ms) that has to be found, and nothing else."""
    global failures
    got, lines, halves = analyse(sound)
    text = "\n".join(lines)
    wrong = []
    if got != code:
        wrong.append(f"code {got}, not {code}")
    for want, half in zip((first, second), halves):
        if want is not None and abs(half.error - want) > 0.7:
            wrong.append(f"{half.name} {half.error:+.1f}, not {want:+.1f}")
    if first is not None and len(halves) < 2:
        wrong.append("halves missing")
    wrong += [f"doesn't say {s!r}" for s in says if s not in text]
    if trouble:
        n, what, since, until, ms = trouble
        found = [(i, *x) for i, half in enumerate(halves) for x in half.trouble]
        # Most of it, and hardly anything beyond it.
        if not found or any(f[:2] != (n, what) or f[2] < since - 2 or f[3] > until + 2 or abs(f[4] - ms) > 1 for f in found) or \
                found[-1][3] - found[0][2] < (until - since) / 2:
            wrong.append(f"found {found}, not {trouble}")
    if got == 1 and re.search(r"half: |\+\d", text):
        wrong.append("gives numbers with nothing behind them")
    if got == 2 and not text.startswith("NOT AN ANSWER"):
        wrong.append("numbers not marked as no answer")
    if got != 0 and "In normal listening" in text:
        wrong.append("gives an answer it shouldn't")
    print(f"  {'FAIL' if wrong else 'ok'}  {name}")
    if wrong:
        failures += 1
        print("    " + "; ".join(wrong) + "\n    " + text.replace("\n", "\n    "))


# No gap may come twice, nor any step between two of them the same distance apart in time:
# then the pattern shifted by any amount never meets itself more than once.
for half in (GAPS[:EACH], GAPS[EACH:]):
    for shift in range(1, EACH):
        steps = np.round(half[shift:] - half[:-shift], 3)
        if len(set(steps)) != len(steps):
            failures += 1
            print(f"  FAIL  the pattern meets itself {shift} s later")

for i, e in enumerate((0, 6, -11, 28, -38, 43)):
    check(f"both halves {e:+} ms, busy scene", recording(e, seed=i), 0, e, e, ["First half", "Second half", "6 of 6 pieces", "spread"])
for i, e in enumerate((0, 4, -9, 17)):
    check(f"both halves {e:+} ms, voices and notes", recording(e, seed=10 + i, film=voiced_film), 0, e, e)
check("rears faint", recording(-7, seed=20, rears=0.25), 0, -7, -7)
check("rears loud", recording(-7, seed=21, rears=1.5), 0, -7, -7)
check("a very live room", recording(3, seed=22, straight=0.12), 0, 3, 3)
# A gap that stayed the same couldn't be told from these.
check("20 ms early", recording(-20, seed=23), 0, -20, -20)
check("a strong echo at 90 ms, rears 20 ms early", recording(-20, seed=24, extra=((90, 0.5),)), 0, -20, -20)
check("an echo a little louder than the straight sound, 41 ms behind it", recording(-6, seed=64, extra=((41, 1.1),)), 0, -6, -6)
check("halves 1 ms apart", recording(lambda s: 3 if s < EACH else 4, seed=25), 0, 3, 4)
# A middle value would say "in time" for the first and the last of these.
check("halves 6 ms apart, either side of zero", recording(lambda s: -3 if s < EACH else 3, seed=26), 2, -3, 3, ["halves differ by 6"])
check("halves 3 ms apart", recording(lambda s: 8 if s < EACH else 11, seed=27), 2, 8, 11, ["halves differ by 3"])
check("halves 9 ms apart", recording(lambda s: -4.5 if s < EACH else 4.5, seed=28), 2, -4.5, 4.5, ["halves differ by 9"])
check("second half missing", recording(lambda s: 5 if s < EACH else None, seed=29), 1, says=["INCONCLUSIVE"])
check("first half missing", recording(lambda s: None if s < EACH else 5, seed=30), 1, says=["INCONCLUSIVE"])
check("rears stop 10 s into the second half", recording(lambda s: 5 if s < 40 else None, seed=31), 1, says=["INCONCLUSIVE"])
# What long overlapping windows let through: part of a half gone or elsewhere.
check("last 10 s of the second half silent", recording(lambda s: None if s >= 50 else 6, seed=32), 2, 6, 6, ["MISSING", "4 of 6 pieces"], (1, "silent", 20, 30, 0))
check("last 10 s of the first half silent", recording(lambda s: None if 20 <= s < 30 else 6, seed=33), 2, 6, 6, ["MISSING"], (0, "silent", 20, 30, 0))
check("last 10 s of the second half 28 ms late", recording(lambda s: 34 if s >= 50 else 6, seed=34), 2, 6, 6, ["28 ms later"], (1, "moved", 20, 30, 28))
check("last 10 s of the first half 28 ms early", recording(lambda s: -22 if 20 <= s < 30 else 6, seed=35), 2, 6, 6, ["28 ms earlier"], (0, "moved", 20, 30, -28))
check("5 s of the first half 28 ms late", recording(lambda s: 33 if 10 <= s < 15 else 5, seed=36), 2, 5, 5, trouble=(0, "moved", 10, 15, 28))
check("5 s of the second half silent", recording(lambda s: None if 35 <= s < 40 else -4, seed=37), 2, -4, -4, trouble=(1, "silent", 5, 10, 0))
check("10 s of the first half 6 ms early, at an odd time", recording(lambda s: -6 if 7 <= s < 17 else 0, seed=39), 2, 0, 0, trouble=(0, "moved", 7, 17, -6))
check("rears move 7 ms during the first half", recording(lambda s: 0 if s < 17 else 7 if s < 30 else 1, seed=38), 2, says=["7 ms later", "changes by 7.0 ms"])
# A voice moving from one end of the Arc to the other does as much by itself. Shown, not warned of.
check("10 s of the first half 3 ms late", recording(lambda s: 3 if 10 <= s < 20 else 0, seed=63), 0, 0, 0, ["a spread of 3.0 ms"])
for i in range(4):
    check(f"no phone check at all, busy scene {i}", recording(0, seed=40 + i, check=False), 1, says=["INCONCLUSIVE"])
    check(f"no phone check at all, voices and notes {i}", recording(0, seed=50 + i, check=False, film=voiced_film), 1, says=["INCONCLUSIVE"])
check("no check, a strong echo at 110 ms", recording(0, seed=60, check=False, extra=((110, 0.6),)), 1, says=["INCONCLUSIVE"])
check("rears too faint", recording(5, seed=61, rears=0.004), 1, says=["INCONCLUSIVE"])
# Past the edge of what it can tell, it mustn't make up a number that looks fine.
for e in (52, 70, -58):
    check(f"rears {e:+} ms off", recording(e, seed=65), 2, says=["over 45 ms off"])
check("rears 80 ms early", recording(-80, seed=66), 1, says=["INCONCLUSIVE"])
check("rears 42 ms late, then 51", recording(lambda s: 42 if s < EACH else 51, seed=67), 2, says=["over 45 ms off"])
check("too short", recording(0, seed=62)[: 40 * RATE], 1, says=["too short"])
check("silence", np.zeros(76 * RATE), 1, says=["INCONCLUSIVE"])
for name, text, want in (("finished", "ARE THE REARS IN TIME? Phone check finished: 60 seconds without a break, with the slider at 0 ms.", True),
                         ("cancelled", "Phone check STOPPED EARLY: the laptop's sound skipped.", False),
                         ("not done", "Phone check: not done.", False), ("no line", "", False)):
    ok = receiver(text)[0] == want
    failures += not ok
    print(f"  {'ok' if ok else 'FAIL'}  report says {name}")
print(f"{failures} FAILED" if failures else "all passed")
raise SystemExit(1 if failures else 0)
