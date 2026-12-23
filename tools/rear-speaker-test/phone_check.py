#!/usr/bin/env python3
"""How far off the rears were, from a phone recording. Knows nothing of the laptop
program's clocks or measurements, so it can disagree with them.

    phone_check.py RECORDING REPORT     (needs numpy, and ffmpeg for anything but .f32)

REPORT is the text file the laptop program saves. A check only passes when both agree:
the program saw 60 seconds without a break, and the recording is clear. Neither can see
everything the other can, a break of a second or two above all.

During the phone check (HOW-TO.txt) the rears play the front's sound as well, meant to
be 110 ms behind the Arc for 30 s and then 70 ms ahead of it. So the recording matches
itself at two gaps, one after the other. Off by e, they come out as 110 + e and 70 - e.
Echoes in the room are the same in both halves, so each half is judged by what the
other one doesn't have.

Each half gives its own answer. They are never averaged: two halves that disagree mean
the rears moved or one gap was misread, and a middle value would hide that.

Then each half is looked at again in six pieces of five seconds that share nothing, for
a stretch where the rears were silent or somewhere else.

Ends with 0 when the check passes, 2 when there is an answer but with a warning, and 1
when it proves nothing.
"""
import subprocess
import sys

import numpy as np

RATE = 16000
WINDOW, STEP = 10, 2   # seconds
LATE, EARLY = 110, 70  # ms, as in engine.h (kPhoneLate, kPhoneEarly)
EACH = 30              # seconds of each (kPhoneEach)
SPAN = 45              # ms of error looked for, either way
WANDER = 5             # ms either half may be from the fit that finds the check
STRONG = 3             # how far a window's match has to stand out, in its usual wobbles
CLOSE = 1.5            # ms from a half's middle value that counts as saying the same
ENOUGH = 8             # windows of the 11 in a half that must say the same
APART = 2              # ms between the halves that is worth a warning
PIECE = 5              # seconds: each half in six, on their own
SEEN = 4               # how far a piece's match has to stand out where it is expected
ELSEWHERE = 6          # and somewhere else, where no other piece has one
SAME = 6               # ms: gaps this alike could both be one echo in the room
ECHO = ("POSSIBLY A ROOM ECHO: with the rears about 20 ms early both gaps come out at about 90 ms, and an echo in the room "
        "would look the same. Move the rears 30 ms with the slider and do it again: the answer should move by 30 ms too.")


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
    total = np.concatenate([[0], np.cumsum(power)])
    at = np.arange(len(power))
    level = (total[np.minimum(at + width // 2, len(power))] - total[np.maximum(at - width // 2, 0)]) / width + 1e-20
    hz = np.fft.rfftfreq(n, 1 / RATE)
    white = np.where((hz > 200) & (hz < 6000), power / level, 0)
    analytic = np.zeros(n, complex)
    analytic[: len(white)] = white
    curve = np.abs(np.fft.ifft(analytic))[: int(0.3 * RATE)]
    return curve / (curve[0] + 1e-12)


def widest(curves, reach):
    """The highest value within `reach` samples either way."""
    padded = np.pad(curves, [(0, 0)] * (curves.ndim - 1) + [(reach, reach)], constant_values=-np.inf)
    return np.lib.stride_tricks.sliding_window_view(padded, 2 * reach + 1, axis=-1).max(axis=-1)


class Half:
    """One half of the check: what each window says the error is, + for late."""

    def __init__(self, name, curves, gap, sign, nominal, usual=0):
        per_ms = RATE / 1000
        lo = int((gap - WANDER - 1) * per_ms)
        piece = curves[:, lo:int((gap + WANDER + 1) * per_ms) + 1]
        self.heights = piece.max(axis=1)
        # A window with the check in only part of it shows a gap too, but a lower one.
        strong = self.heights > max(STRONG, 0.5 * usual)
        gaps_ms = (piece.argmax(axis=1)[strong] + lo) / per_ms
        errors = sign * (gaps_ms - nominal)
        self.name, self.windows, self.of = name, len(errors), len(curves)
        self.error = float(np.median(errors)) if len(errors) else None
        self.low, self.high = (float(errors.min()), float(errors.max())) if len(errors) else (None, None)
        self.agree = int((np.abs(errors - self.error) <= CLOSE).sum()) if len(errors) else 0
        self.gap = nominal + sign * self.error if len(errors) else None

    def text(self):
        if self.error is None:
            return f"{self.name}: the gap doesn't show in any of {self.of} windows."
        return (f"{self.name}: {say(self.error)}. {self.agree} of {self.of} windows are within {CLOSE} ms of that; "
                f"the full spread is {self.high - self.low:.1f} ms ({self.low:+.1f} to {self.high:+.1f}, + is late).")


def say(error):
    return f"{abs(error):.1f} ms {'late' if error > 0 else 'early'}"


def peak(curves, gap, reach):
    lo = int((gap - reach) * RATE / 1000)
    return curves[..., lo:lo + int(2 * reach * RATE / 1000) + 1].max(axis=-1)


def began(sound, first, second):
    """The second the check began: when one gap comes, gives way to the other and that ends."""
    window, hop = 3, 0.5
    times = np.arange(0, len(sound) / RATE - window, hop)
    curves = np.array([gaps(sound[int(t * RATE):int((t + window) * RATE)]) for t in times])
    lead = np.clip(peak(curves, first, CLOSE) - peak(curves, second, CLOSE), -0.15, 0.15)
    middle = times + window / 2
    starts = np.arange(0, len(sound) / RATE - 2 * EACH + 0.01, hop)
    fits = [lead[(middle >= t) & (middle < t + EACH)].sum() - lead[(middle >= t + EACH) & (middle < t + 2 * EACH)].sum() for t in starts]
    return float(starts[int(np.argmax(fits))])


def pieces(sound, halves):
    """Every five seconds alone. Returns lines to show and warnings."""
    per_ms = RATE / 1000
    skip = int(0.02 * RATE)
    count = EACH // PIECE
    start = began(sound, *(h.gap for h in halves))
    cuts = [int((start + i * PIECE) * RATE) for i in range(2 * count)]
    curves = np.array([gaps(sound[a:a + PIECE * RATE]) for a in cuts])
    lines, warnings = [], []
    for n, h in enumerate(halves):
        sign, nominal = (1, LATE) if n == 0 else (-1, EARLY)
        seen, errors = [], []
        for i in range(count):
            k = n * count + i
            wobble = curves[k, skip:].std() + 1e-9
            here = (peak(curves[k], h.gap, CLOSE) - np.median(curves[k, skip:])) / wobble
            # What the other pieces have too is the room, or the check in its right place.
            same = np.delete(curves[n * count:(n + 1) * count], i, axis=0).mean(axis=0)
            usual = widest(np.maximum(same, curves[(1 - n) * count:(2 - n) * count].mean(axis=0)), int(per_ms))
            rest = (curves[k] - usual) / wobble
            rest[:skip] = 0
            rest[int((h.gap - 3) * per_ms):int((h.gap + 3) * per_ms) + 1] = 0
            rest[int((h.gap + 65) * per_ms):] = 0
            away = rest.max()
            seen.append(here >= SEEN)
            lo = int((h.gap - 3) * per_ms)
            errors.append(sign * ((curves[k, lo:int((h.gap + 3) * per_ms) + 1].argmax() + lo) / per_ms - nominal))
            if away > ELSEWHERE and away > 1.5 * here:
                seen[-1] = False
                warnings.append(f"WARNING: from {i * PIECE} to {(i + 1) * PIECE} s of the {h.name.lower()} the rears were somewhere else, "
                                f"about {abs(rest.argmax() / per_ms - h.gap):.0f} ms away from the rest of it.")
        parts, middles = [], []
        third = count // 3
        for i, name in enumerate(("beginning", "middle", "end")):
            at = [errors[j] for j in range(i * third, (i + 1) * third) if seen[j]]
            if at:
                middles.append(float(np.median(at)))
                parts.append(f"{name} {middles[-1]:+.1f} ms")
            else:
                parts.append(f"{name} MISSING")
                warnings.append(f"WARNING: the {name} of the {h.name.lower()} doesn't show the check, {third * PIECE} seconds of it.")
        if sum(seen) <= count // 2:
            warnings.append(f"WARNING: only {sum(seen)} of the {count} pieces of the {h.name.lower()} show the check.")
        if middles and max(middles) - min(middles) > APART:
            warnings.append(f"WARNING: the {h.name.lower()} changes by {max(middles) - min(middles):.1f} ms along the way.")
        lines.append(f"{h.name}, along the way: {', '.join(parts)} ({sum(seen)} of {count} pieces show it).")
    return lines, warnings


def analyse(sound):
    """Returns (code, lines, halves): code 0 clear, 2 with a warning, 1 inconclusive."""
    def nothing(why, halves=()):
        # No numbers here, whatever was read off: they would be taken for an answer.
        return 1, [f"INCONCLUSIVE: {why}", "This proves nothing either way. Do the phone check again."], list(halves)

    curves = [gaps(sound[i * RATE:(i + WINDOW) * RATE]) for i in range(0, len(sound) // RATE - WINDOW + 1, STEP)]
    inside = (EACH - WINDOW) // STEP + 1  # windows wholly inside one half of the check
    second = EACH // STEP
    if len(curves) < second + inside:
        return nothing("the recording is too short. It has to hold the whole minute of the phone check.")
    curves = np.array(curves)
    per_ms = RATE / 1000
    skip = int(0.02 * RATE)

    def standing_out(mine, other):
        """What this half has and the other hasn't, in its own usual wobbles. A gap the
        other half has nearly as much of is the room's, whatever is left of it."""
        rest = mine - other.mean(axis=0)
        wobble = np.median(np.std(rest[:, skip:], axis=1))
        here = widest(mine.mean(axis=0) - np.median(mine.mean(axis=0)[skip:]), int(per_ms))
        rest[:, widest(mine.mean(axis=0) - other.mean(axis=0), int(per_ms)) < 0.5 * here] = 0
        return rest / max(wobble, 0.002)

    # Every start and every error, scored by the match at both gaps they call for.
    # Either half may be WANDER off it; what each really says is read off afterwards.
    errors = np.arange(-SPAN, SPAN + 1e-9, 1 / per_ms)
    late = np.rint((LATE + errors) * per_ms).astype(int)
    early = np.rint((EARLY - errors) * per_ms).astype(int)
    best = None
    for t in range(len(curves) - second - inside + 1):
        one, two = curves[t:t + inside], curves[t + second:t + second + inside]
        first, last = standing_out(one, two), standing_out(two, one)
        # A millisecond of give between windows, WANDER between the halves.
        match = lambda half: widest(widest(half, int(per_ms)).mean(axis=0), int(WANDER * per_ms))
        both = np.minimum(match(first)[late], match(last)[early])  # one gap alone is no evidence
        if best is None or both.max() > best[0]:
            best = (both.max(), both, first, last, one.mean(axis=0), two.mean(axis=0))
    score, both, first, last, one, two = best
    # Within the slack many errors score alike: the middle of them is the fit.
    k = int(np.median(np.flatnonzero(both >= 0.98 * score)))
    rival = both[np.abs(errors - errors[k]) > 2 * WANDER + 1].max()
    # In both halves alike at 90 ms: an echo, or the rears 20 ms early.
    shared = np.minimum(widest(one, int(per_ms)), widest(two, int(per_ms)))[int(87 * per_ms):int(93 * per_ms)].max()
    if score < 4 or score < 1.35 * rival:
        always = np.minimum(one, two)[skip:]
        if shared > np.median(always) + 4 * np.std(always) and shared > 0.6 * always.max():
            return nothing("there is one match at about 90 ms all the way through. " + ECHO)
        return nothing(f"the phone check doesn't show clearly in this recording (best fit {score:.1f}, next best {rival:.1f}).")
    looks = (("First half", first, LATE + errors[k], 1, LATE), ("Second half", last, EARLY - errors[k], -1, EARLY))
    usual = np.percentile(np.concatenate([Half(*l).heights for l in looks]), 75)
    halves = [Half(*l, usual) for l in looks]
    # An echo of the rears themselves fits too, only weaker, once the real match is taken for one.
    seen = min(widest(c, int(per_ms))[int(h.gap * per_ms)] if h.gap else 0 for c, h in zip((one, two), halves))
    if shared > seen:
        return nothing("the strongest match is at about 90 ms all the way through. " + ECHO, halves)
    for h in halves:
        if h.agree < ENOUGH:
            return nothing(f"too little of the {h.name.lower()} says the same thing: {h.agree} of {h.of} windows.", halves)
    a, b = halves
    lines, warnings = [a.text(), b.text()], []
    apart = abs(a.error - b.error)
    if apart > APART:
        warnings.append(f"WARNING: the halves differ by {apart:.1f} ms, so there is no single answer. The rears moved during the check, or one gap was misread. Do it again.")
    if abs(a.gap - b.gap) < SAME:
        warnings.append("WARNING: " + ECHO)
    more, wrong = pieces(sound, halves)
    lines += more
    warnings += wrong
    if warnings:
        lines.insert(0, "NOT AN ANSWER, see the warnings. Don't set anything by these numbers:")
    else:
        lines.append(f"In normal listening the rears are {say(a.error)} by the first half and {say(b.error)} by the second. The halves agree within {apart:.1f} ms.")
    return (2 if warnings else 0), lines + warnings, halves


def receiver(report):
    """Whether the laptop program's own report says its check ran whole, and its words."""
    found = [l for l in report.splitlines() if "Phone check" in l]
    words = found[-1][found[-1].index("Phone check"):].strip() if found else "Phone check: not in the report."
    return "Phone check finished: 60 seconds without a break" in words, words


def main(path, report=None):
    code, lines, _ = analyse(load(path))
    print("\n".join(lines))
    if report is None:
        whole, words = False, "no report given. Run this again with the report the laptop program saved."
    else:
        with open(report, encoding="utf-8", errors="replace") as f:
            whole, words = receiver(f.read())
    print(f"Recording: {('clear', 'inconclusive', 'not an answer')[code]}. Laptop program: {words}")
    if code == 0 and whole:
        print("PASSED: both the recording and the laptop program say so.")
        return 0
    print("NOT PASSED: it takes both.")
    return code or 2


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:3]))
