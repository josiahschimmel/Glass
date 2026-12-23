#!/usr/bin/env python3
"""How far off the rears were, from a phone recording. Knows nothing of the laptop
program's clocks or measurements, so it can disagree with them.

    phone_check.py RECORDING REPORT     (needs numpy, and ffmpeg for anything but .f32)

REPORT is the text file the laptop program saves. A check only counts when both agree:
the program saw 60 seconds without a break, and the recording is clear. Neither can see
everything the other can, a break of a second or two above all. That a check counts says
nothing of the answer: the rears may well be late.

During the phone check (HOW-TO.txt) the rears play the front's sound as well, meant to
come after the Arc for 30 seconds and ahead of it for 30. By how much changes every
second, by the table in `phoneGap` (engine.h). So each second of the recording matches
itself at a gap of its own. Off by e, every gap in the first half is e longer and every
one in the second half e shorter. Lined up by the table, the sixty seconds agree on one e.

Why the gap keeps changing: a room is full of echoes, and a gap that stayed the same would
be one more among them. Real film sound in an ordinary room hid it five times out of six.
Nothing in a room or a film follows the table, so what does is the rears.

The Arc reaches the phone several times, straight and off the walls, and each shows as a
match of its own. The rears are timed against the first, the straight one.

Each half gives its own answer. They are never averaged: two halves that disagree mean the
rears moved, and a middle value would hide that. Then each half is looked at again five
seconds at a time, for a stretch where the rears were silent or somewhere else.

Ends with 0 when the check counts, 2 when there is an answer but with a warning, and 1
when it proves nothing.
"""
import subprocess
import sys

import numpy as np

RATE = 16000
PER_MS = RATE // 1000
EACH = 30                 # seconds each way, one gap a second (kPhoneEach)
GAP, STEP = 110, 1.7      # ms, as in engine.h (kPhoneGap, kPhoneStep)
SPAN = 60                 # ms of error looked for, either way
FARTHEST = 45             # and believed: nearer the edge part of the room's pattern is cut off
PIECE = 5                 # seconds
LOUDEST = 5               # the most one second counts for: a held chord matches itself anywhere, and hard
CLEAR = 6.5               # how far each half's match has to stand out by itself
JOINT = (9, 4)            # or how far both together, and then each at that same place
SEEN = 2.6                # how far a piece's match has to stand out where it is expected
GONE = 1.6                # below this there is nothing there
NEARBY = (15, 4, 1.3)     # a better one up to so many ms away: how far it stands out, and by how much more
ELSEWHERE = 4.5           # or farther off, with nothing where it is expected
SAME = 0.75               # a match in the second half this good where the first's was: it hasn't moved
ENOUGH = 4                # of a half's six pieces side by side that must show the check
APART = 2                 # ms between the halves that is worth a warning
WITHIN = 5                # and between a piece and the rest: a voice moving along the Arc makes 3 or 4
TARGET = 10               # ms from the Arc that the test is after


def gap_table():
    """`phoneGap` in engine.h: ms after the Arc, second by second; minus is ahead of it."""
    late = [GAP + (pow(3, k, 31) - 15.5) * STEP for k in range(EACH)]
    early = [GAP + (pow(11, k, 31) - 15.5) * STEP for k in range(EACH)]
    return np.array(late + [-g for g in early])


GAPS = gap_table()
ERRORS = np.arange(-SPAN * PER_MS, SPAN * PER_MS + 1)  # in samples, + is late
# Where in a second's curve of match by gap each error would show.
PLACES = np.rint(np.abs(GAPS) * PER_MS).astype(int)[:, None] + np.sign(GAPS).astype(int)[:, None] * ERRORS[None, :]


def load(path):
    if path.endswith(".f32"):
        raw = np.fromfile(path, np.float32)
        spectrum = np.fft.rfft(raw)
        return np.fft.irfft(spectrum[: len(raw) // 6 + 1], len(raw) // 3)
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-ac", "1", "-ar", str(RATE), "-f", "f32le", "-"],
                         stdout=subprocess.PIPE, check=True).stdout
    return np.frombuffer(raw, np.float32).astype(float)


def curves(sound, starts):
    """One second from each start against itself: how well it matches at each gap, in its
    own usual wobbles. An echo makes a ripple across the whole spectrum. Taking the
    logarithm first lets every part of the spectrum speak alike, a loud note no more
    than a quiet one."""
    size = RATE * 5 // 4  # room for the gaps looked at, so the end doesn't meet the beginning
    hz = np.fft.rfftfreq(size, 1 / RATE)
    heard = (hz > 250) & (hz < 6500)
    at = np.arange(len(hz))
    width = int(60 * size / RATE)
    lo, hi = np.maximum(at - width // 2, 0), np.minimum(at + width // 2, len(hz))
    window = np.hanning(RATE)
    skip = 20 * PER_MS
    out = np.zeros((len(starts), 200 * PER_MS))
    for row, start in zip(out, starts):
        second = sound[start:start + RATE]
        power = np.abs(np.fft.rfft((second - second.mean()) * window, size)) ** 2
        level = np.log(power + 1e-9 * power.max() + 1e-20)
        total = np.concatenate([[0], np.cumsum(level)])
        ripple = np.zeros(size, complex)
        ripple[: len(hz)] = np.where(heard, level - (total[hi] - total[lo]) / (hi - lo), 0)
        curve = np.abs(np.fft.ifft(ripple))[: len(row)]
        row[:] = (curve - np.median(curve[skip:])) / (curve[skip:].std() + 1e-12)
    return out


def lined_up(rows):
    """Sixty curves, one a second, each moved so that the same error is in the same place.
    What all of them have in common first goes: that is the room."""
    return np.minimum(np.take_along_axis(rows - rows.mean(axis=0), PLACES, axis=1), LOUDEST)


def find(sound):
    """The start and the sixty lined-up curves that agree best."""
    seconds = RATE * np.arange(2 * EACH)
    quarter = RATE // 4
    starts = np.arange(0, len(sound) - RATE + 1, quarter)
    every = curves(sound, starts)
    fits = [(lined_up(every[t + 4 * np.arange(2 * EACH)]).mean(axis=0).max(), starts[t]) for t in range(len(every) - 4 * (2 * EACH - 1))]
    about = max(fits)[1]
    best = None
    for start in range(about - quarter // 2, about + quarter // 2 + 1, RATE // 16):
        if start < 0 or start + seconds[-1] + RATE > len(sound):
            continue
        lines = lined_up(curves(sound, start + seconds))
        top = lines.mean(axis=0).max()
        if best is None or top > best[0]:
            best = (top, start, lines)
    return best[1] / RATE, best[2]


def stands_out(profile):
    """How many usual wobbles the best match is above the rest, and where it is."""
    k = int(profile.argmax())
    rest = profile[np.abs(np.arange(len(profile)) - k) > 20 * PER_MS]
    return (profile[k] - np.median(rest)) / (rest.std() + 1e-12), k


def pattern(profile):
    """The room's pattern of arrivals around the best match, and where it starts."""
    _, k = stands_out(profile)
    rest = profile[np.abs(np.arange(len(profile)) - k) > 20 * PER_MS]
    lo, hi = max(0, k - 16 * PER_MS), min(len(profile), k + 16 * PER_MS)
    return np.clip(profile[lo:hi] - np.median(rest) - 3 * rest.std(), 0, None), lo


class Half:
    """One half of the check. `error` is how late the rears were, in ms."""

    def __init__(self, name, error):
        self.name, self.error = name, error
        self.pieces = []   # the errors of the six side by side, those that show the check
        self.trouble = []  # (what, from second, to second, ms): what is "silent" or "moved"

    def look(self, lines, shape, expected):
        """Five seconds from every second on against the room's pattern, where it should be."""
        for start in range(0, EACH - PIECE + 1):
            fit = np.correlate(lines[start:start + PIECE].mean(axis=0), shape, "valid")
            away = (np.arange(len(fit)) - expected) / PER_MS
            rest = fit[np.abs(away) > 20]
            fit = (fit - np.median(rest)) / (rest.std() + 1e-12)
            best = lambda where: max(((fit[j], away[j]) for j in np.flatnonzero(where)), default=(0, 0))
            here, at = best(np.abs(away) <= 1.5)
            reach, floor, times = NEARBY
            near = best(np.abs(away) <= reach)
            far = best(np.abs(away) > reach)
            if near[0] >= floor and near[0] > times * here:
                here, at = near
            if here < SEEN and far[0] > ELSEWHERE:
                here, at = far
            if here < GONE:
                self.note("silent", start, 0)
            elif abs(at) > WITHIN:
                self.note("moved", start, at)
            if start % PIECE == 0 and here >= SEEN:
                self.pieces.append(self.error + at)

    def note(self, what, start, ms):
        """Joined to the last one when it is the same thing going on."""
        if self.trouble:
            kind, since, until, by = self.trouble[-1]
            if kind == what and start <= until and abs(by - ms) < 2:
                self.trouble[-1] = (kind, since, start + PIECE, by)
                return
        self.trouble.append((what, start, start + PIECE, ms))

    def text(self):
        spread = (f"Its {PIECE}-second pieces run from {min(self.pieces):+.1f} to {max(self.pieces):+.1f} ms (+ is late), a spread of "
                  f"{max(self.pieces) - min(self.pieces):.1f} ms, and ") if self.pieces else ""
        return f"{self.name}: {say(self.error)}. {spread}{len(self.pieces)} of {EACH // PIECE} pieces show it."

    def warnings(self):
        for what, since, until, ms in self.trouble:
            when = f"from about {since} to {until} s of the {self.name.lower()}"
            if what == "silent":
                yield f"WARNING: MISSING {when}: the rears don't show there."
            else:
                yield f"WARNING: {when} the rears were {abs(ms):.0f} ms {'later' if ms > 0 else 'earlier'} than in the rest of it."


def say(error):
    return f"{abs(error):.1f} ms {'late' if error > 0 else 'early'}"


def analyse(sound):
    """Returns (code, lines, halves): code 0 clear, 2 with a warning, 1 inconclusive."""
    def nothing(why, halves=()):
        # No numbers here, whatever was read off: they would be taken for an answer.
        return 1, [f"INCONCLUSIVE: {why}", "This proves nothing either way. Do the phone check again, with a louder and busier scene."], list(halves)

    if len(sound) < (2 * EACH + 1) * RATE:
        return nothing("the recording is too short. It has to hold the whole minute of the phone check.")
    _, lines = find(np.asarray(sound, float))
    whole = lines.mean(axis=0)
    first, second = lines[:EACH].mean(axis=0), lines[EACH:].mean(axis=0)
    heights = [stands_out(first)[0], stands_out(second)[0]]
    joint, k = stands_out(whole)
    if min(heights) < CLEAR:
        # One half alone is no evidence, but both may be weak and still point at one place.
        near = slice(max(0, k - PER_MS), k + PER_MS + 1)
        there = [(p[near].max() - np.median(p)) / (p.std() + 1e-12) for p in (first, second)]
        if joint < JOINT[0] or min(there) < JOINT[1]:
            return nothing(f"the phone check doesn't show clearly in this recording (its halves stand out by {heights[0]:.1f} and {heights[1]:.1f}, where {CLEAR} is needed).")

    # The room's arrivals make the same pattern in both halves. Slid along the second one,
    # the first half's own pattern says how far the rears moved between them.
    shape, lo = pattern(first)
    fit = np.correlate(second, shape, "valid")
    fit -= np.median(fit)
    moved = int(fit.argmax()) - lo
    # Luck can put a slightly better match somewhere else. Moving can't leave as good a one behind.
    still = slice(max(0, lo - PER_MS // 2), lo + PER_MS // 2 + 1)
    if fit[still].max() >= SAME * fit.max():
        moved = int(fit[still].argmax()) + still.start - lo
    both = first + np.roll(second, -moved)
    shape, lo = pattern(both)
    # The straight sound comes first, and the rears are latest against it.
    _, k = stands_out(both)
    rest = both[np.abs(np.arange(len(both)) - k) > 20 * PER_MS]
    base, wobble = np.median(rest), rest.std()
    enough = max(0.5 * (both[k] - base), 4 * wobble)
    straight = max([k] + [i for i in range(k + 1, len(both) - 1)
                          if both[i] >= both[i - 1] and both[i] >= both[i + 1] and both[i] - base >= enough])
    halves = [Half("First half", ERRORS[straight] / PER_MS), Half("Second half", (ERRORS[straight] + moved) / PER_MS)]
    halves[0].look(lines[:EACH], shape, lo)
    halves[1].look(lines[EACH:], shape, lo + moved)
    warnings = [w for half in halves for w in half.warnings()]
    for half in halves:
        if len(half.pieces) < ENOUGH:
            return nothing(f"only {len(half.pieces)} of the {EACH // PIECE} pieces of the {half.name.lower()} show the check.", halves)
        if max(half.pieces) - min(half.pieces) > WITHIN:
            warnings.append(f"WARNING: the {half.name.lower()} changes by {max(half.pieces) - min(half.pieces):.1f} ms along the way, so the rears weren't holding still.")
    a, b = halves
    # Told two ways, by the halves as a whole and by the middle one of their pieces.
    apart = max(abs(a.error - b.error), abs(np.median(a.pieces) - np.median(b.pieces)))
    if apart > APART:
        warnings.append(f"WARNING: the halves differ by {apart:.1f} ms, so there is no single answer. The rears moved during the check. Do it again.")
    if max(abs(a.error), abs(b.error)) > FARTHEST:
        warnings.append(f"WARNING: the rears look over {FARTHEST} ms off. That is too far for this check to say by how much.")
    lines = [a.text(), b.text()]
    if warnings:
        return 2, ["NOT AN ANSWER, see the warnings. Don't set anything by these numbers:"] + lines + warnings, halves
    lines.append(f"In normal listening the rears are {say(a.error)} by the first half and {say(b.error)} by the second. The halves agree within {apart:.1f} ms.")
    return 0, lines, halves


def receiver(report):
    """Whether the laptop program's own report says its check ran whole, and its words."""
    found = [line for line in report.splitlines() if "Phone check" in line]
    words = found[-1][found[-1].index("Phone check"):].strip() if found else "Phone check: not in the report."
    return "Phone check finished: 60 seconds without a break" in words, words


def main(path, report=None):
    code, lines, halves = analyse(load(path))
    print("\n".join(lines))
    if report is None:
        whole, words = False, "no report given. Run this again with the report the laptop program saved."
    else:
        with open(report, encoding="utf-8", errors="replace") as f:
            whole, words = receiver(f.read())
    print(f"Recording: {('clear', 'inconclusive', 'not an answer')[code]}. Laptop program: {words}")
    if code == 0 and whole:
        near = max(abs(half.error) for half in halves) <= TARGET
        print("THE CHECK COUNTS: the recording is clear and the laptop program saw no break.")
        print(f"The rears were {'within' if near else 'NOT within'} {TARGET} ms of the Arc.")
        return 0
    print("THE CHECK DOESN'T COUNT: it takes both.")
    return code or 2


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:3]))
