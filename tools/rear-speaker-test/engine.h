// The test itself: plays the rears in time, listens for the Arc, keeps the
// table. No sockets, no sound card and no clock of its own, so tests.cpp can run
// it through hours of simulated trouble in seconds. Every time is passed in.
#pragma once
#include <atomic>
#include <functional>
#include <mutex>
#include <string>

#include "measure.h"
#include "timing.h"
#include "wire.h"

enum class Mode { Idle, Calibrating, Measuring, Listening };

struct Row {
    double at;           // seconds since the test began
    std::string event;   // "start", "pause", "skip", "new film", "check", ...
    bool ok;             // false: tried and failed, there is no delay
    double delayMs;      // sound at the mic behind the player's clock
    int confidence;
    double changeMs;     // from the last one that counts
    bool hasChange;
    double axisMs;       // the engine's own clock correction then
    double clockMs;      // half the fastest ping round trip then: an estimate
    uint32_t item;       // which film since Glass started, a bare count
    std::string note;
    bool rejected = false;  // heard, but not valid: it never set the rears and doesn't count
    int path = 0;        // goes up when the chirps put a moved path right
};

struct Verdict {
    std::string word;    // steady, events, drifts, unsteady, waiting
    std::string text;
};

// The phone check: the rears play the front's sound too, after the Arc for thirty
// seconds and then ahead of it. By how much changes every second, in a pattern
// phone_check.py knows. A gap that stayed the same would sit among the room's own
// echoes; nothing in a room or a film follows this one.
constexpr int kPhoneEach = 30;                         // seconds, and gaps, each way
constexpr double kPhoneGap = 0.110, kPhoneStep = 0.0017;

// How long after the Arc in that second. The powers of 3 and of 11 leave every
// remainder of 31 once, in an order that never lines up with itself shifted.
inline double phoneGap(int second) {
    bool early = second >= kPhoneEach;
    int left = 1;
    for (int i = 0; i < second % kPhoneEach; i++) left = left * (early ? 11 : 3) % 31;
    double gap = kPhoneGap + (left - 15.5) * kPhoneStep;
    return early ? -gap : gap;
}

// Steady means lowest to highest within this.
constexpr double kSteadyMs = 10;
// The laptop's own path moving more than this since the chirps spoils the match.
constexpr double kPathLimitMs = 5;

inline double medianOf(std::vector<double> v) {
    if (v.empty()) return 0;
    std::sort(v.begin(), v.end());
    size_t n = v.size();
    return n % 2 ? v[n / 2] : (v[n / 2 - 1] + v[n / 2]) / 2;
}

inline std::string ms(double v) {
    char b[32];
    snprintf(b, sizeof b, "%.0f", std::fabs(v) < 0.5 ? 0.0 : v);
    return b;
}

// What the table adds up to. It is about the delay holding still, nothing else:
// a delay can be steady and the rears still be out of time with the Arc.
struct Spread {
    std::vector<const Row*> good;
    int failed = 0, rejected = 0, older = 0;  // rows that don't count, and why
    double lo = 0, hi = 0, mid = 0;
    double range() const { return hi - lo; }
    double furthest() const { return std::max(hi - mid, mid - lo); }
    std::string leftOut() const {
        std::string s;
        auto add = [&](int n, const char* why) { if (n) s += (s.empty() ? "" : ", ") + std::to_string(n) + " " + why; };
        add(failed, "failed");
        add(rejected, "not valid, because the laptop's own sound delay wasn't known then");
        add(older, "from before the chirps found the laptop's own sound delay had changed");
        return s.empty() ? s : "Not counted: " + s + ".";
    }
};

inline bool counts(const Row& r, const std::vector<Row>& rows) { return r.ok && !r.rejected && r.path == rows.back().path; }

inline Spread spreadOf(const std::vector<Row>& rows) {
    Spread s;
    std::vector<double> all;
    for (auto& r : rows) {
        if (!r.ok) s.failed++;
        else if (r.rejected) s.rejected++;
        else if (r.path != rows.back().path) s.older++;
        else { s.good.push_back(&r); all.push_back(r.delayMs); }
    }
    if (all.empty()) return s;
    s.lo = *std::min_element(all.begin(), all.end());
    s.hi = *std::max_element(all.begin(), all.end());
    s.mid = medianOf(all);
    return s;
}

inline Verdict judge(const std::vector<Row>& rows) {
    Spread s = spreadOf(rows);
    auto& good = s.good;
    std::string out = s.leftOut();
    if (!out.empty()) out = " " + out;
    if (good.size() < 3) return {"waiting", "Not enough measurements yet." + out};

    bool pause = false, skip = false, film = false;
    // How the delay moved with nothing happening: from an event to the checks after it.
    double worstQuiet = 0, low = good[0]->delayMs, high = low, before = low;
    std::vector<std::string> kinds;
    int jumps = 0, events = 0;
    std::string unheard;  // an event whose own measurement doesn't count
    for (auto& r : rows) {
        if (!counts(r, rows)) { if (r.event != "check") unheard = r.event; continue; }
        std::string event = r.event == "check" && !unheard.empty() ? unheard : r.event;
        unheard.clear();
        pause |= event == "pause";
        skip |= event == "skip";
        film |= event == "new film";
        if (&r == good[0]) continue;
        if (event == "check") {
            low = std::min(low, r.delayMs);
            high = std::max(high, r.delayMs);
            worstQuiet = std::max(worstQuiet, high - low);
        } else {
            events++;
            if (std::fabs(r.delayMs - before) > kSteadyMs) {
                jumps++;
                if (std::find(kinds.begin(), kinds.end(), event) == kinds.end()) kinds.push_back(event);
            }
            low = high = r.delayMs;
        }
        before = r.delayMs;
    }
    std::string missing;
    auto need = [&](bool have, const char* what) { if (!have) missing += (missing.empty() ? "" : ", ") + std::string(what); };
    need(pause, "a pause");
    need(skip, "a skip");
    need(film, "a new film");
    std::string more = " Lowest " + ms(s.lo) + ", highest " + ms(s.hi) + ", so a range of " + ms(s.range()) + " ms over " + std::to_string(good.size()) +
                       " measurements. The furthest is " + ms(s.furthest()) + " ms from the middle one (" + ms(s.mid) + ")." + out +
                       (missing.empty() ? "" : " Still to try: " + missing + ".");
    // The whole range has to fit, not just each one's distance from the middle.
    if (s.range() <= kSteadyMs) return {"steady", "The delay is steady so far." + more};
    if (worstQuiet > kSteadyMs) return {"drifts", "The delay moves by itself: up to " + ms(worstQuiet) + " ms with nothing happening." + more};
    if (jumps > 0) {
        std::string list;
        for (auto& k : kinds) list += (list.empty() ? "" : ", ") + k;
        return {"events", "The delay changes only on some events (" + list + "): " + std::to_string(jumps) + " of " + std::to_string(events) +
                              ". Between them it holds still." + more};
    }
    return {"unsteady", "The delay isn't steady: small changes add up to more than " + ms(kSteadyMs) + " ms." + more};
}

class Engine {
public:
    static constexpr double kWindow = 7.0;     // seconds of film per measurement
    static constexpr double kMaxLag = 1.0;     // longest delay looked for
    static constexpr double kMinLag = -0.05;
    static constexpr double kSettle = 0.6;     // after an event, on top of kMaxLag
    static constexpr double kCheckEvery = 45;  // measurements with nothing happening
    static constexpr double kRetry = 1.5;      // between tries
    static constexpr double kMicGap = 0.3;     // longest the mic may go without a word
    static constexpr double kSlip = 0.008;     // callbacks this late, all of them, are a skip
    static constexpr double kStrong = 14;      // peak over the noise around it, for a measurement
    static constexpr double kGiveUp = 40;      // tries at one event before a "too quiet" row

    // ---- From the network -------------------------------------------------

    // Every connection has its own number, and what an old one still delivers
    // is dropped: late replies of a lost one would set the clock of the next.
    uint32_t onConnected(double now) {
        std::lock_guard<std::mutex> l(mu_);
        if (connected_) lose(now);
        connected_ = true;
        return ++link_;
    }

    // From whichever end notices first; the second time does nothing.
    void onDisconnected(uint32_t link, double now) {
        std::lock_guard<std::mutex> l(mu_);
        if (ours(link)) lose(now);
    }

    void onPong(uint32_t link, const wire::PongBody& p, double now) {
        std::lock_guard<std::mutex> l(mu_);
        if (!ours(link)) return;
        pongs_++;
        int before = sync_.resets;
        sync_.add(double(p.client) * 1e-9, double(p.received) * 1e-9, double(p.sent) * 1e-9, now);
        if (sync_.resets != before) {
            // Glass's clock is another one now: old readings and the delay
            // measured by them mean nothing.
            forget();
            note(ClockReset, now);
        }
    }

    void onAudio(uint32_t link, const wire::AudioBody& a, double now) {
        std::lock_guard<std::mutex> l(mu_);
        if (!ours(link)) return;
        if (!current(a.item, now) || stopped_ || !eligible_) return;
        if (a.discontinuity) {
            if (voice_.pos >= a.source * kRate - 480) {
                cancelPhone("some of the film's sound was missing");
                cut();
            }
            film_.breakAt(a.source);
        }
        film_.add(a.item, a.source, a.samples.data(), int64_t(a.samples.size() / 3));
        lastAudio_ = now;
    }

    void onTimeline(uint32_t link, const wire::TimelineBody& t, double now) {
        std::lock_guard<std::mutex> l(mu_);
        if (!ours(link)) return;
        if (!current(t.item, now) || stopped_) return;
        if (!timeline_.empty()) {
            auto& p = timeline_.last();
            bool wasPlaying = PlayerTimeline::normal(p.rate), playing = PlayerTimeline::normal(t.rate);
            if (p.item == t.item && wasPlaying && playing) {
                double jump = (t.source - p.source) - (t.host - p.host);
                if (std::fabs(jump) > PlayerTimeline::kStep) lineJumps_++;
                else lineWobble_ = std::max(lineWobble_, std::fabs(jump));
                if (std::fabs(jump) > 0.25) note(Skip, now);
                else if (std::fabs(jump) > PlayerTimeline::kStep) {
                    // The engine re-measured where AVPlayer put a segment. Not the Arc.
                    if (std::fabs(t.axis - p.axis) > 0.001) note(Correction, now);
                    else note(Stall, now);
                }
            } else if (p.item == t.item && wasPlaying != playing) note(Stall, now);  // a pause also says so itself
        }
        timeline_.add({t.item, t.host, t.source, t.rate, t.axis});
        lines_++;
        if (!PlayerTimeline::normal(t.rate) || disturbed_ > now) disturbed_ = now;
        lastTimeline_ = now;
    }

    void onEvent(uint32_t link, const wire::EventBody& e, double now) {
        std::lock_guard<std::mutex> l(mu_);
        if (!ours(link)) return;
        if (e.kind == wire::AudioDropped) { drops_ += long(e.value); return; }
        if (!current(e.item, now)) return;
        switch (e.kind) {
        case wire::FilmOpened: note(NewFilm, now); break;
        case wire::Played:
        case wire::Paused: note(Pause, now); break;
        case wire::SeekStarted:
        case wire::SeekLanded: note(Skip, now); break;
        case wire::RateChanged: note(Speed, now); break;
        case wire::Stopped:
            cancelPhone("the film was stopped");
            forget();
            stopped_ = true;
            disturbed_ = now;
            break;
        case wire::AudioStatus:
            atmos_ = e.value;
            atmosSince_ = now;
            // Whatever comes back after the rears went away may be timed otherwise.
            if (eligible_ && e.value == 0) note(Track, now, "the film isn't playing TrueHD Atmos any more");
            eligible_ = e.value != 0 && !stopped_;
            if (!eligible_) {
                cut();
                film_.clear();
            }
            break;
        case wire::BufferingStarted:
        case wire::BufferingEnded: note(Stall, now); break;
        case wire::AudioUntimed: untimed_ += long(e.value); break;
        case wire::AudioUnlabelled: unlabelled_ = true; break;
        }
    }

    // ---- From the sound card ---------------------------------------------

    // Fills `frames` stereo frames; `now` is when the card asked.
    void render(float* out, int frames, double now, Stamp stamp = {}) {
        std::lock_guard<std::mutex> l(mu_);
        if (outHeard_ > 0 && now - outHeard_ > 0.15) cancelPhone("the laptop's sound stopped for a moment");
        outHeard_ = now;
        if (outClock_.ready()) outLate_.add(now, now - outClock_.timeOf(double(outFrame_)));
        outSlack_.add(now, now - double(outFrame_) / kRate);
        outClock_.add(double(outFrame_), now);
        outWitness_.add(stamp, outClock_, now);
        watchPath(now);
        // Time has to go by as fast as frames do. Sooner than the clock can tell.
        if (phoneFrom_ >= 0 && (outLate_.low() > kSlip || std::fabs(outSlack_.low() - phoneSlack_) > 0.020)) cancelPhone("the laptop's sound skipped");
        for (int done = 0; done < frames;) {
            int n = std::min(frames - done, 240);
            renderBlock(out + done * 2, n);
            done += n;
        }
    }

    void capture(const float* in, int frames, double now, Stamp stamp = {}) {
        std::lock_guard<std::mutex> l(mu_);
        // A mic that stopped for a while: what it brings now doesn't follow on.
        if (micHeard_ > 0 && now - micHeard_ > kMicGap) micBroke();
        micHeard_ = now;
        double level = 0;
        for (int i = 0; i < frames; i++) {
            mic_[size_t((micFrame_ + i) & (kMicSize - 1))] = in[i];
            level = std::max(level, std::fabs(double(in[i])));
        }
        micFrame_ += frames;
        micLevel_ = std::max(level, micLevel_ * 0.97);
        if (level > 0) lastSound_ = now;
        int skips = micClock_.skips;
        micClock_.add(double(micFrame_), now);
        if (micClock_.skips != skips) micBroke();
        micWitness_.add(stamp, micClock_, now);
        watchPath(now);
    }

    void outputRestarted() {
        std::lock_guard<std::mutex> l(mu_);
        outClock_.clear();
        outWitness_.clear();
        outLate_.clear();
        outSlack_.clear();
        outHeard_ = 0;
        outFrame_ = 0;
        cancelPhone("the laptop's speakers changed or restarted");
        voice_ = Voice();
        speakersChanged();
    }

    void micRestarted() {
        std::lock_guard<std::mutex> l(mu_);
        micClock_.clear();
        micWitness_.clear();
        micFrame_ = micFreshFrom_ = 0;
        micTried_ = -1;
        micHeard_ = 0;
        cancelPhone("the laptop's mic changed or restarted");
        speakersChanged();
        haveDelay_ = false;  // the old mic's own delay is in it
        room_ = measure::Fingerprint();
    }

    // When each side last called, 0 for not since it was opened.
    double outHeard() { std::lock_guard<std::mutex> l(mu_); return outHeard_; }
    double micHeard() { std::lock_guard<std::mutex> l(mu_); return micHeard_; }

    // ---- From the page ----------------------------------------------------

    void calibrate(double now) {
        std::lock_guard<std::mutex> l(mu_);
        if (!outClock_.ready() || !micClock_.ready()) { say("The laptop's sound is still starting. Try again in a few seconds."); return; }
        cancelPhone("the test chirps were played");
        back_ = mode_ == Mode::Calibrating ? back_ : mode_;
        mode_ = Mode::Calibrating;
        calibration_++;
        work_++;
        chirpTries_ = 0;
        chirps(now);
    }

private:
    int chirpTries_ = 0;

    void chirps(double now) {
        chirpTries_++;
        int64_t first = outFrame_ + int64_t(0.4 * kRate);
        const double gaps[kChirps] = {0, 0.8, 1.55, 2.45};
        for (int i = 0; i < kChirps; i++) chirpAt_[i] = first + int64_t(gaps[i] * kRate);
        chirpDone_ = now + 0.4 + 2.45 + 0.25 + 0.9;
        chirpOutGen_ = outClock_.generation;
        chirpMicGen_ = micClock_.generation;
        chirpMicFrom_ = micFrame_;
        say("Playing four short chirps. Keep the room quiet for a moment.");
    }

public:

    void startMeasuring(double now) { begin(Mode::Measuring, now); }
    void startListening(double now) { begin(Mode::Listening, now); }

    void stop() {
        std::lock_guard<std::mutex> l(mu_);
        cancelPhone("Stop was pressed");
        calibration_++;
        work_++;
        mode_ = Mode::Idle;
        say("Stopped.");
    }

    void startPhoneCheck() {
        std::lock_guard<std::mutex> l(mu_);
        if (!rearsAudible() || !voice_.on || voice_.gain < 1 || volume_ <= 0) {
            say(mode_ != Mode::Listening ? "Turn the rears on and wait until they play, then start the phone check."
                : muted_ || volume_ <= 0 ? "The rears are muted. Turn them up, then start the phone check."
                                         : "The rears aren't playing right now. Wait until they are, then start the phone check.");
            return;
        }
        cut();
        phoneFrom_ = outFrame_;
        phoneGood_ = 0;
        phoneSkips_ = outClock_.skips;
        phoneSlack_ = outSlack_.low();
        phone_ = Phone::Running;
        phoneWhy_.clear();
        say("Phone check: record until this page says it's done, just over a minute. Don't touch the film or the volume.");
    }

    void setTrim(double msValue) {
        std::lock_guard<std::mutex> l(mu_);
        double t = std::clamp(msValue, -1000.0, 1000.0) / 1000;
        if (t != trim_) cancelPhone("the rears were moved with the slider");
        trim_ = t;
    }
    void setMuted(bool m) { std::lock_guard<std::mutex> l(mu_); muted_ = m; }
    void setVolume(double v) { std::lock_guard<std::mutex> l(mu_); volume_ = std::clamp(v, 0.0, 2.0); }
    // Off holds the rears where they are; on again takes the latest measurement.
    void setFollow(bool f) {
        std::lock_guard<std::mutex> l(mu_);
        if (f && !follow_ && haveDelay_ && playedDelay_ != delay_) {
            cancelPhone("the rears moved to the latest measurement");
            playedDelay_ = delay_;
        }
        follow_ = f;
    }

    // ---- Ten times a second -----------------------------------------------

    void tick(double now) {
        std::unique_lock<std::mutex> l(mu_);
        if (mode_ == Mode::Calibrating) {
            if (now >= chirpDone_) finishCalibration(l, now);
            return;
        }
        watchPath(now);
        if (phoneFrom_ >= 0 && now - outHeard_ > 0.5) cancelPhone("the laptop's sound stopped");
        if (phoneFrom_ >= 0 && outClock_.skips != phoneSkips_) cancelPhone("the laptop's sound skipped");
        if (phoneFrom_ >= 0 && phoneGood_ >= phoneFrames() + settleFrames()) {
            cut();
            phoneFrom_ = -1;
            phone_ = Phone::Done;
            phoneTrim_ = trim_;
            say("Phone check done. Let the recording run five more seconds, then stop it and send it with the report.");
        }
        if (mode_ == Mode::Idle) return;
        if (stopped_ || timeline_.empty() || !sync_.ready()) return;
        if (pending_ == None) {
            if (haveDelay_ && (mode_ != Mode::Measuring || now - lastRow_ < kCheckEvery)) return;
            ask(Check, now);
        }
        if (now < nextTry_) return;
        double from = now - kWindow - 0.1;
        if (from < disturbed_ + kMaxLag + kSettle || from < mutedSince_ + kSettle) return;
        nextTry_ = now + kRetry;
        measureArc(l, now);
    }

    // ---- For the page and the report --------------------------------------

    struct State {
        Mode mode;
        bool pathKnown, pathBroken, skippedSinceCheck, unlabelled, phoneCheck, waiting, failing, synced, haveTrip, haveDelay, playing, muted, follow, atmosKnown, needsAtmos, micSilent, recheckSpeakers, measuringNow, stalled;
        double pathMs, tripMs, delayMs, rearMs, trimMs, volume, clockMs, clockPpm, micLevel, aheadSeconds, atmos;
        int confidence;
        long drops, untimed;
        int hiccups;
        double playedMs;        // the delay the rears are lined up with; not the latest when following is off
        bool pathSuspect, chirpsFailed;
        std::string message, phoneNote, pathWhy;
        bool chirpNews;         // the message says how the chirps went: not to be hidden by a holdup
        std::string holdup;     // what a measurement is waiting for, if it is waiting
        std::vector<std::string> details;  // for whoever has to work out what went wrong
        bool phoneFailed;
        std::vector<Row> rows;
        Verdict verdict;
    };

    State state(double now) {
        std::lock_guard<std::mutex> l(mu_);
        State s{};
        s.mode = mode_;
        s.synced = sync_.ready();
        s.pathKnown = pathNow(now, s.pathMs) != Path::Unknown;
        s.pathSuspect = pathSuspect_;
        s.pathWhy = pathWhy_;
        s.playedMs = playedDelay_ * 1000;
        s.chirpsFailed = chirpsFailed_;
        s.holdup = holdup(now);
        s.details = details(now);
        s.skippedSinceCheck = haveTrip_ && outClock_.skips + micClock_.skips != skipsAtCheck_;
        s.haveTrip = haveTrip_;
        s.haveDelay = haveDelay_;
        s.muted = muted_;
        s.follow = follow_;
        s.tripMs = trip_ * 1000;
        s.delayMs = delay_ * 1000;
        s.rearMs = (rearDelay() + trim_) * 1000;
        s.trimMs = trim_ * 1000;
        s.volume = volume_;
        s.clockMs = sync_.tripError() * 1000;  // an estimate, see there
        s.clockPpm = sync_.ppm();
        s.micLevel = micLevel_;
        s.drops = drops_;
        s.untimed = untimed_;
        s.unlabelled = unlabelled_;
        s.phoneCheck = phoneFrom_ >= 0;
        s.phoneFailed = phone_ == Phone::Cancelled;
        s.phoneNote = phoneNote();
        s.pathBroken = pathBroken_;
        s.waiting = pending_ != None || !haveDelay_;
        s.failing = pending_ != None && (gaveUp_ || rejected_);
        s.hiccups = outClock_.skips + micClock_.skips;
        s.message = message_;
        s.chirpNews = chirpNews_;
        s.rows = rows_;
        s.verdict = judge(rows_);
        s.atmos = atmos_;
        s.atmosKnown = atmos_ != 0;
        s.needsAtmos = !stopped_ && atmos_ == 0 && atmosSince_ > 0 && now - atmosSince_ > 12;
        s.recheckSpeakers = recheckSpeakers_;
        s.micSilent = micFrame_ > int64_t(3 * kRate) && now - lastSound_ > 2;
        s.measuringNow = (mode_ == Mode::Measuring || mode_ == Mode::Listening) && pending_ != None;
        s.stalled = lastTimeline_ > 0 && now - lastTimeline_ > 3;
        if (s.synced && !timeline_.empty()) {
            auto w = timeline_.at(sync_.toServer(now));
            s.playing = w.moving && !s.stalled;
            s.aheadSeconds = film_.item == w.item ? film_.ahead(w.source) : 0;
        }
        return s;
    }

    // For tests: which source second the next output frame plays, or NaN.
    double playingSource() {
        std::lock_guard<std::mutex> l(mu_);
        return voice_.on && voice_.gain > 0.5 ? voice_.pos / kRate : NAN;
    }
    // For tests: runs while a measurement or the chirps are being worked out with
    // the lock down, which is when another thread can change things.
    std::function<void()> meanwhile;
    bool synced() { std::lock_guard<std::mutex> l(mu_); return sync_.ready(); }
    long jumps() { std::lock_guard<std::mutex> l(mu_); return jumps_; }

private:
    enum What { None, Check, Chirps, Stall, Correction, Speed, Pause, Skip, ClockReset, Lost, Track, NewFilm, Start };
    enum class Phone { Never, Running, Done, Cancelled };
    static constexpr int kChirps = 4;
    static constexpr int64_t kMicSize = 1 << 20;  // 21 s

    struct Voice { bool on = false; double pos = 0, gain = 0; };

    std::mutex mu_;
    ClockSync sync_;
    PlayerTimeline timeline_;
    FilmAudio film_;
    DeviceClock outClock_, micClock_;
    Witness outWitness_, micWitness_;
    Recent outLate_, outSlack_;   // callbacks against the clock's line, and against plain counting
    double outHeard_ = 0, micHeard_ = 0;  // when each was last heard from, silent or not
    int64_t micFreshFrom_ = 0;    // first mic frame after the last break in the recording
    int64_t micTried_ = -1;       // last mic frame of the last try
    int micBreaks_ = 0, micBreaksAtCheck_ = 0;
    double pathAtCheck_ = 0;
    bool havePath_ = false;       // the chirps were made with both sides stamped
    int skipsAtCheck_ = 0, skipsAtRow_ = 0;
    double pathBadSince_ = 1e18, pathLastBad_ = -1e9;
    bool pathSuspect_ = false;    // moved just now: silent until it is back or known to be for good
    bool pathBroken_ = false;     // not what the chirps measured; only new chirps put it right
    std::string pathWhy_;
    int pathNumber_ = 0;
    // Go up with anything that makes an answer still being worked out worthless.
    uint64_t work_ = 0, calibration_ = 0;
    int64_t outFrame_ = 0, micFrame_ = 0;
    std::vector<float> mic_ = std::vector<float>(size_t(kMicSize), 0.f);
    double micLevel_ = 0, lastSound_ = 0;

    Mode mode_ = Mode::Idle, back_ = Mode::Idle;
    std::string message_;
    bool chirpNews_ = false;  // it says how the chirps went
    double began_ = -1, lastRow_ = 0, nextTry_ = 0, pendingSince_ = 0, disturbed_ = -1e9, mutedSince_ = 1e18;
    // Why the delay has to be measured again. Until that has worked, delay_ is a
    // number from before and the rears are silent, whatever is pressed meanwhile.
    What pending_ = None;
    What label_ = None;      // the biggest thing that happened since the last measurement in the table
    bool gaveUp_ = false;    // said so in the table; still trying
    bool rejected_ = false;  // heard for this, but it didn't count
    // How every try at measuring ended, and the last one that came to nothing.
    enum Ended { Good, Rejected, Weak, Split, TwoAnswers, NoSound, NoClock, NoMic, Overtaken, kEndings };
    long tries_[kEndings] = {};
    double weakLag_ = 0, weakStrength_ = 0, weakMargin_ = 0;
    long lines_ = 0, lineJumps_ = 0, pongs_ = 0;
    double lineWobble_ = 0;
    double chirpStrength_ = 0, chirpMargin_ = 0, chirpSpread_ = 0;
    bool chirpsFailed_ = false, chirpsHeard_ = false;
    std::vector<Row> rows_;

    double atmos_ = 0, atmosSince_ = 0, lastAudio_ = 0, lastTimeline_ = 0;
    bool stopped_ = false;
    long drops_ = 0, untimed_ = 0;

    // Glass numbers every film and every audio track it plays, always upwards.
    // Sound, readings and events from an older one are thrown away, and a new one
    // is silent until Glass says it is TrueHD Atmos.
    uint32_t generation_ = 0, lastGeneration_ = 0;
    uint32_t link_ = 0;  // which connection
    bool connected_ = false;
    bool eligible_ = false, unlabelled_ = false;
    int64_t phoneFrom_ = -1;   // output frame the phone check began at
    int64_t phoneGood_ = 0;    // frames of it that really played
    int phoneSkips_ = 0;
    double phoneSlack_ = 0, phoneTrim_ = 0, lastOffset_ = 0;
    Phone phone_ = Phone::Never;
    std::string phoneWhy_;
    std::vector<float> tail_;  // the last 5 ms of sound that was cut off
    size_t tailAt_ = 0;

    // trip_: speaker plus microphone, by chirp. delay_: the Arc's sound at the
    // mic behind the player's clock, mic included. The rears must be handed to
    // the speaker delay_ - trip_ after the player's clock; the mic's own part is
    // in both and cancels.
    bool haveTrip_ = false, haveDelay_ = false, follow_ = true, muted_ = false, recheckSpeakers_ = false;
    double trip_ = 0, delay_ = 0, playedDelay_ = 0, trim_ = 0, volume_ = 1;
    measure::Fingerprint room_;
    int repeats_ = 0;
    double lastLag_ = 0;

    int64_t chirpAt_[kChirps] = {};
    double chirpDone_ = 0;
    int chirpOutGen_ = 0, chirpMicGen_ = 0;
    int64_t chirpMicFrom_ = 0;

    Voice voice_, old_;
    long jumps_ = 0;

    // The laptop's speaker-plus-mic delay by its stamps, against the call times.
    bool path(double now, double& p) const {
        if (!outWitness_.fresh(now) || !micWitness_.fresh(now)) return false;
        p = outWitness_.gap() - micWitness_.gap();
        return true;
    }

    // Not knowing is an answer of its own, not "it hasn't moved".
    enum class Path { Same, Moved, Unknown };
    Path pathNow(double now, double& movedMs) const {
        double p;
        movedMs = 0;
        if (!havePath_ || !path(now, p)) return Path::Unknown;
        movedMs = (p - pathAtCheck_) * 1000;
        return std::fabs(movedMs) > kPathLimitMs ? Path::Moved : Path::Same;
    }

    // Silent at once when the laptop's own delay moves, new chirps if it stays.
    void watchPath(double now) {
        bool slipped = outLate_.fresh(now) && outLate_.low() > kSlip;
        pathSuspect_ = slipped;
        if (!haveTrip_ || pathBroken_) return;
        double moved;
        Path p = pathNow(now, moved);
        pathSuspect_ |= p == Path::Moved;
        bool broke = micBreaks_ != micBreaksAtCheck_;
        // Without stamps since the chirps there is nothing to go by but the skips.
        if (p == Path::Same || (p == Path::Unknown && !havePath_ && !broke)) {
            pathBadSince_ = 1e18;
            return;
        }
        if (pathBadSince_ > now) { pathBadSince_ = now; work_++; }
        pathLastBad_ = now;
        if (p == Path::Moved) cancelPhone("the laptop's own sound delay moved");
        if (!havePath_) breakPath("the laptop's recording skipped since the chirps, and Windows doesn't say if its delay changed");
        else if (now - pathBadSince_ > 3)
            breakPath(p == Path::Moved ? "the laptop's own sound delay moved " + ms(moved) + " ms since the chirps"
                                       : "Windows stopped saying when the laptop's sound is played and recorded, so its delay can't be checked");
    }

    void breakPath(const std::string& why) {
        pathBroken_ = true;
        pathWhy_ = why;
        work_++;
    }

    void micBroke() {
        micBreaks_++;
        micFreshFrom_ = micFrame_;
        work_++;
    }

    // The one decision on whether a measurement may be believed, for the rears and
    // the table alike. Empty when it may.
    std::string invalid() const {
        if (pathBroken_) return pathWhy_;
        if (!haveTrip_) return "the test chirps haven't worked";
        if (pathBadSince_ < 1e17) return "the laptop's own sound delay is being checked";
        return "";
    }

    // Why there is no new measurement yet, so that nobody waits for one that can't come.
    std::string holdup(double now) const {
        if ((mode_ != Mode::Measuring && mode_ != Mode::Listening) || pending_ == None) return "";
        if (!connected_) return "";
        if (!sync_.ready()) return "Matching clocks with the Apple TV.";
        if (stopped_ || timeline_.empty()) return "Waiting for a film: Glass hasn't said where one is yet.";
        if (!PlayerTimeline::normal(timeline_.last().rate)) return "Paused. Press play on the Apple TV.";
        if (!eligible_) return "Waiting for the film's TrueHD Atmos sound.";
        double left = std::max(disturbed_ + kMaxLag, mutedSince_) + kSettle + kWindow + 0.1 - now;
        if (left > 0) return "It needs " + std::to_string(int(std::ceil(left))) + " more seconds of film without a pause or a skip.";
        return "";
    }

    std::vector<std::string> details(double now) const {
        auto n = [](double v, int places) { char b[40]; snprintf(b, sizeof b, "%.*f", places, v); return std::string(b); };
        std::vector<std::string> d;
        d.push_back("Player clock from Glass: " + std::to_string(lines_) + " readings, largest wobble " + n(lineWobble_ * 1000, 2) + " ms, " + std::to_string(lineJumps_) + " jumps over 2 ms");
        d.push_back("Pings answered: " + std::to_string(pongs_) + ", fastest round trip " + n(sync_.tripError() * 2000, 2) + " ms");
        auto w = timeline_.empty() ? PlayerTimeline::Where() : timeline_.at(sync_.toServer(now));
        d.push_back("Film sound held ahead right now: " + n(film_.item == w.item ? film_.ahead(w.source) : 0, 1) + " s");
        static const char* const ended[kEndings] = {"good", "heard but not valid", "too weak", "its halves disagreed", "two answers", "film sound missing", "player clock not steady", "no mic sound", "overtaken by something"};
        std::string all;
        for (int i = 0; i < kEndings; i++) if (tries_[i]) all += (all.empty() ? "" : ", ") + std::string(ended[i]) + " " + std::to_string(tries_[i]);
        d.push_back("Tries at measuring: " + (all.empty() ? "none" : all));
        if (weakStrength_ > 0)
            d.push_back("Last try not clear enough: best guess " + n(weakLag_ * 1000, 1) + " ms, strength " + n(weakStrength_, 1) + " (" + n(kStrong, 0) + " needed), margin " + n(weakMargin_, 2) + " (1.3 is plain)");
        if (chirpsHeard_)
            d.push_back("Test chirps: strength " + n(chirpStrength_, 1) + " (10 needed), margin " + n(chirpMargin_, 2) + " (1.5 needed), the four within " + n(chirpSpread_ * 1000, 2) + " ms (2.5 allowed)");
        return d;
    }

    double rearDelay() const { return playedDelay_ - trip_; }
    void say(const std::string& m) { message_ = m; chirpNews_ = false; }

    static const char* name(What w) {
        switch (w) {
        case Check: return "check";
        case Stall: return "buffering";
        case Correction: return "clock fix";
        case ClockReset: return "clock reset";
        case Chirps: return "new chirps";
        case Lost: return "reconnect";
        case Speed: return "speed";
        case Pause: return "pause";
        case Skip: return "skip";
        case Track: return "audio track";
        case NewFilm: return "new film";
        case Start: return "start";
        default: return "";
        }
    }

    static const char* because(What w) {
        switch (w) {
        case Pause: return "the film was paused or started again";
        case Skip: return "the film was skipped";
        case Speed: return "the film's speed changed";
        case Stall: return "playback stopped for a moment";
        case Correction: return "Glass corrected its own clock";
        case ClockReset: return "the match with the Apple TV's clock was lost";
        case Lost: return "the connection to the Apple TV was lost";
        case Track:
        case NewFilm: return "the film or its audio track changed";
        default: return "the delay had to be measured again";
        }
    }

    // How long after the last second the clock may take to notice a skip in it.
    static int64_t settleFrames() { return int64_t(3 * kRate); }
    static int64_t phoneFrames() { return int64_t(2 * kPhoneEach * kRate); }

    // Anything short of a whole minute is no check, and has to look like it.
    void cancelPhone(const std::string& why) {
        if (phoneFrom_ < 0) return;
        cut();
        phoneFrom_ = -1;
        phone_ = Phone::Cancelled;
        phoneWhy_ = why;
        say(phoneNote());
    }

    std::string phoneNote() const {
        switch (phone_) {
        case Phone::Running: {
            int64_t whole = phoneFrames() / int64_t(kRate), so = std::min(phoneGood_ / int64_t(kRate), whole);
            return "Phone check running: " + std::to_string(so) + " of " + std::to_string(whole) + " seconds." +
                   (so == whole ? " Keep recording: the last seconds are being checked." : "");
        }
        case Phone::Done: return "Phone check finished: 60 seconds without a break, with the slider at " + ms(phoneTrim_ * 1000) + " ms.";
        case Phone::Cancelled: return "Phone check STOPPED EARLY: " + phoneWhy_ + ". That recording can't be used. Start a new recording and the check again.";
        default: return "";
        }
    }

    void speakersChanged() {
        if (haveTrip_) {
            recheckSpeakers_ = true;
            breakPath("the speakers or mic changed since the chirps");
        }
        haveTrip_ = false;
        work_++;
    }

    // Wants a measurement. What is asked for stays asked for until one works.
    void ask(What w, double now) {
        work_++;
        pending_ = std::max(pending_, w);
        label_ = std::max(label_, w);
        gaveUp_ = rejected_ = false;
        pendingSince_ = now;
        nextTry_ = 0;
        if (mutedSince_ > now) mutedSince_ = now;
    }

    bool ours(uint32_t link) const { return connected_ && link == link_; }

    void lose(double now) {
        connected_ = false;
        note(Lost, now);
        forget();
        sync_.clear();
        // Glass may be on another film by the time it is back, or counting from one again.
        generation_ = 0;
        stopped_ = eligible_ = false;
        disturbed_ = 1e18;
    }

    bool current(uint32_t item, double now) {
        if (item < generation_) return false;
        if (item == generation_) return true;
        // On from another one, or back after a lost connection to find it changed.
        bool changed = lastGeneration_ != 0 && item != lastGeneration_;
        bool lost = generation_ == 0;
        cancelPhone(because(Track));
        forget();
        generation_ = lastGeneration_ = item;
        stopped_ = eligible_ = unlabelled_ = false;
        atmos_ = 0;
        atmosSince_ = now;
        if (changed) note(lost ? NewFilm : Track, now);
        return true;
    }

    // Nothing that was going to play may play now.
    void forget() {
        work_++;
        cut();
        timeline_.clear();
        film_.clear();
    }

    // Ends the rears over 5 ms instead of with a click, from sound already here.
    void cut() {
        std::vector<float> t(480, 0.f);
        play(voice_, t.data(), 240, 1, false);
        play(old_, t.data(), 240, 1, false);
        voice_ = old_ = Voice();
        if (tailAt_ >= tail_.size()) {
            tail_ = t;
            tailAt_ = 0;
        }
    }

    // Something happened that can move the delay, whatever mode this is in.
    void note(What w, double now, const char* why = nullptr) {
        cancelPhone(why ? why : because(w));
        disturbed_ = now;
        repeats_ = 0;
        // Another clock, or no telling what went on: the number itself is void.
        if (w == ClockReset || w == Lost) haveDelay_ = false;
        ask(w, now);
    }

    void begin(Mode m, double now) {
        std::lock_guard<std::mutex> l(mu_);
        if (mode_ == Mode::Calibrating) { say("Wait for the chirps to finish, then press that again."); return; }
        // Chirps that can't be heard mustn't cost the whole evening: how late the Arc
        // is can still be written down, marked for what it is.
        if (!haveTrip_ && (m == Mode::Listening || !chirpsFailed_)) { say("Play the test chirps first (step 2). Nothing counts until they have worked."); return; }
        if (began_ < 0) began_ = now;
        cancelPhone("another button was pressed");
        mode_ = m;
        work_++;
        // Going on to listening with a measurement that still holds: play at once.
        if (m == Mode::Listening && haveDelay_ && pending_ == None) {
            mutedSince_ = 1e18;
            say("Rears on.");
            return;
        }
        mutedSince_ = now;
        ask(rows_.empty() ? Start : Check, now);
        say(m == Mode::Listening ? "Listening to the Arc first. The rears come on once it has been measured."
                                 : "Listening to the Arc. This takes about ten seconds of steady sound.");
    }

    bool rearsAudible() const {
        return eligible_ && !stopped_ && mode_ == Mode::Listening && haveTrip_ && !pathBroken_ && !pathSuspect_ && haveDelay_ && pending_ == None && !muted_;
    }

    // ---- Playing the rears -------------------------------------------------

    // Windowed sinc between film samples, 16 points.
    static float sample(const FilmAudio& f, int channel, double pos) {
        static const std::vector<float> table = [] {
            std::vector<float> t(size_t(kPhases + 1) * 16);
            for (int p = 0; p <= kPhases; p++)
                for (int i = 0; i < 16; i++) {
                    double x = (i - 7) - double(p) / kPhases, pix = measure::kPi * x;
                    double s = std::fabs(x) < 1e-9 ? 1 : std::sin(pix) / pix;
                    double w = std::fabs(x) >= 8 ? 0 : 0.42 + 0.5 * std::cos(pix / 8) + 0.08 * std::cos(pix / 4);
                    t[size_t(p * 16 + i)] = float(s * w);
                }
            return t;
        }();
        double base = std::floor(pos);
        const float* h = &table[size_t(std::lround((pos - base) * kPhases)) * 16];
        int64_t n = int64_t(base) - 7;
        float acc = 0;
        for (int i = 0; i < 16; i++) acc += h[i] * f.get(channel, n + i);
        return acc;
    }
    static constexpr int kPhases = 512;

    double phoneOffset(int64_t frame) const {
        if (phoneFrom_ < 0) return 0;
        return phoneGap(int(std::clamp<int64_t>((frame - phoneFrom_) / int64_t(kRate), 0, 2 * kPhoneEach - 1)));
    }

    // Film sample position for output frame `frame`; false when silent.
    bool target(int64_t frame, double& pos) {
        double host = sync_.toServer(outClock_.timeOf(double(frame))) - rearDelay() - trim_ - phoneOffset(frame);
        auto w = timeline_.at(host);
        pos = w.source * kRate;
        return w.moving && w.item == film_.item;
    }

    // Whether there was film sound for all of it.
    bool play(Voice& v, float* out, int n, double step, bool wanted) {
        if (!v.on) return false;
        bool have = film_.has(int64_t(v.pos) - 8, int64_t(v.pos + n * step) + 9);
        double fade = 1.0 / 240;
        // The front reference is a third of three channels: bring it back up.
        bool phone = phoneFrom_ >= 0;
        float vol = float(volume_) * (phone ? 2 : 1);
        int left = phone ? 2 : 0, right = phone ? 2 : 1;
        for (int i = 0; i < n; i++) {
            v.gain = std::clamp(v.gain + (wanted && have ? fade : -fade), 0.0, 1.0);
            if (have && v.gain > 0) {
                float g = float(v.gain) * vol;
                out[i * 2] += g * sample(film_, left, v.pos);
                out[i * 2 + 1] += g * sample(film_, right, v.pos);
            }
            v.pos += step;
        }
        if (v.gain <= 0 && !wanted) v.on = false;
        return have;
    }

    void renderBlock(float* out, int n) {
        std::fill(out, out + n * 2, 0.f);
        double p0, p1;
        bool moving = sync_.ready() && outClock_.ready() && target(outFrame_, p0) && target(outFrame_ + n, p1);
        bool audible = rearsAudible(), whole = false, jumped = false;
        // The phone check's next gap: a jump that belongs there, however small.
        double offset = phoneOffset(outFrame_);
        bool turn = offset != lastOffset_;
        lastOffset_ = offset;
        if (moving) {
            // How fast the film moves per output frame: 1, give or take the clocks.
            double slope = std::clamp((p1 - p0) / n, 0.999, 1.001);
            double error = p0 - voice_.pos;
            if (!voice_.on || voice_.gain <= 0) {
                voice_.on = true;
                voice_.pos = p0;
                voice_.gain = 0;
                error = 0;
            } else if (turn || std::fabs(error) > 0.030 * kRate) {
                // Too far to glide: fade one out while the other fades in.
                old_ = voice_;
                voice_.pos = p0;
                voice_.gain = 0;
                error = 0;
                jumps_ += !turn;
                jumped = !turn;
            }
            // Glide the rest, at most 1 ms per second: too slow to hear.
            double step = slope + std::clamp(error / (1.5 * kRate), -0.001, 0.001);
            whole = play(voice_, out, n, step, audible);
            if (!voice_.on) { voice_.on = true; voice_.gain = 0; }  // keep following while muted
        } else {
            play(voice_, out, n, 1, false);
        }
        play(old_, out, n, 1, false);
        if (phoneFrom_ >= 0) {
            if (muted_ || volume_ <= 0) cancelPhone("the rears were muted");
            else if (pathBroken_ || pathSuspect_) cancelPhone("the laptop's own sound delay moved");
            else if (!audible) cancelPhone("the rears went off");
            else if (!moving) cancelPhone("the film stopped or its clock readings stopped coming");
            else if (!whole) cancelPhone("some of the film's sound was missing");
            else if (jumped) cancelPhone("the rears had to jump to stay in time");
            else phoneGood_ += n;
        }
        for (int i = 0; i < n * 2 && tailAt_ < tail_.size(); i++) out[i] += tail_[tailAt_++];
        if (mode_ == Mode::Calibrating) {
            auto& c = measure::chirp();
            for (int64_t at : chirpAt_)
                for (int i = 0; i < n; i++) {
                    int64_t k = outFrame_ + i - at;
                    if (k >= 0 && k < int64_t(c.size())) { out[i * 2] += c[size_t(k)]; out[i * 2 + 1] += c[size_t(k)]; }
                }
        }
        for (int i = 0; i < n * 2; i++) out[i] = std::clamp(out[i], -1.f, 1.f);
        outFrame_ += n;
    }

    // ---- Listening ----------------------------------------------------------

    std::vector<float> micCopy(int64_t from, int64_t frames) const {
        std::vector<float> v(size_t(frames), 0.f);
        for (int64_t i = 0; i < frames; i++) {
            int64_t k = from + i;
            if (k >= 0 && k < micFrame_ && k >= micFrame_ - kMicSize) v[size_t(i)] = mic_[size_t(k & (kMicSize - 1))];
        }
        return v;
    }

    void finishCalibration(std::unique_lock<std::mutex>& l, double now) {
        if (chirpsSpoiled(now)) return;
        struct Take { std::vector<float> mic; double offset; };
        std::vector<Take> takes;
        const double pre = 0.1, len = 0.25 + 0.5;
        for (int64_t at : chirpAt_) {
            double due = outClock_.timeOf(double(at));
            // Mic frame recorded at that moment, then its exact time.
            int64_t m = micFrameAt(due - pre);
            takes.push_back({micCopy(m, int64_t((pre + len) * kRate)), micClock_.timeOf(double(m)) - due});
        }
        const uint64_t mine = calibration_;
        l.unlock();
        if (meanwhile) meanwhile();
        std::vector<double> trips;
        double strength = 1e9, margin = 1e9;  // the weakest of the four
        for (auto& t : takes) {
            // The chirp sits at the start of a reference as long as the recording and its lags.
            std::vector<float> mic = measure::decimate(t.mic);
            std::vector<float> ref(mic.size() * 2, 0.f);
            std::vector<float> c = measure::chirp();
            c.resize(c.size() + 300, 0.f);
            auto small = measure::decimate(c);
            long lead = long(mic.size());
            std::copy(small.begin(), small.end(), ref.begin() + lead);
            auto r = measure::correlate(ref, mic, lead, 600, 6500);
            strength = std::min(strength, r.strength);
            margin = std::min(margin, r.margin);
            trips.push_back(r.lag + t.offset);
        }
        double mid = medianOf(trips), spread = 0;
        for (double t : trips) spread = std::max(spread, std::fabs(t - mid));
        l.lock();
        // Stopped or begun again meanwhile: this answer is to another question.
        if (mine != calibration_ || mode_ != Mode::Calibrating) return;
        now = std::max(now, std::max(outHeard_, micHeard_));
        if (chirpsSpoiled(now)) return;
        chirpsHeard_ = true;
        chirpStrength_ = strength;
        chirpMargin_ = margin;
        chirpSpread_ = spread;
        bool clear = strength >= 10 && margin >= 1.5, steady = spread <= 0.0025 && mid >= 0 && mid <= 0.5;
        // Heard, but not all four after the same delay: a sound card that has only just started, say.
        if (clear && !steady && chirpTries_ < 3) return chirps(now);
        mode_ = back_;
        if (pending_ != None) mutedSince_ = now;  // keep the chirps out of the next measurement
        if (!clear) return chirpsFailed("The mic couldn't hear the chirps clearly. Turn the laptop's volume up, pause the film and try again.");
        if (!steady) return chirpsFailed("The laptop's sound wasn't steady during the chirps. Close other programs and try again.");
        chirpsFailed_ = false;
        // Rows from before can be set beside new ones only if the laptop is as it was.
        double moved;
        if (!rows_.empty() && (pathBroken_ || pathNow(now, moved) == Path::Moved || std::fabs(mid - trip_) * 1000 > kPathLimitMs)) pathNumber_++;
        trip_ = mid;
        haveTrip_ = true;
        pathBroken_ = false;
        pathWhy_.clear();
        pathBadSince_ = 1e18;
        pathLastBad_ = now;
        micBreaksAtCheck_ = micBreaks_;
        havePath_ = path(now, pathAtCheck_);
        skipsAtCheck_ = outClock_.skips + micClock_.skips;
        // The mic's own delay is in the trip and in the Arc's delay, and has to be
        // the same one in both. So new chirps always want a new measurement.
        haveDelay_ = false;
        if (began_ >= 0) ask(Chirps, now);
        recheckSpeakers_ = false;
        say("Speaker check done: the laptop's own sound takes " + ms(trip_ * 1000) + " ms from speaker to mic.");
        chirpNews_ = true;
    }

    // The sound broke off during the chirps: again, a few times.
    bool chirpsSpoiled(double now) {
        if (chirpOutGen_ == outClock_.generation && chirpMicGen_ == micClock_.generation && micFreshFrom_ <= chirpMicFrom_ && now - micHeard_ < kMicGap) return false;
        if (chirpTries_ < 3) { chirps(now); return true; }
        mode_ = back_;
        if (pending_ != None) mutedSince_ = now;
        chirpsFailed("The laptop's sound kept breaking off during the chirps. Close other programs and try again.");
        return true;
    }

    void chirpsFailed(const std::string& what) {
        chirpsFailed_ = true;
        say(what + (haveTrip_ && !pathBroken_ ? " Until then the chirps from before still stand."
                                              : " If they never work, press Start measuring anyway: the lines won't count and the rears can't be lined up, "
                                                "but the report is still worth sending."));
        chirpNews_ = true;
    }

    int64_t micFrameAt(double when) const {
        double n = when * kRate;
        for (int i = 0; i < 4; i++) n += (when - micClock_.timeOf(n)) * kRate;
        return std::llround(n);
    }

    // One try came to nothing. A quiet scene isn't an answer: keep trying, say so
    // once and why, and go on trying.
    void fail(double now, Ended how) {
        tries_[how]++;
        if (gaveUp_ || now - std::max(pendingSince_, disturbed_) < kGiveUp) return;
        gaveUp_ = true;
        std::string why, advice;
        switch (how) {
        case NoMic:
            why = "the laptop's mic stopped sending sound";
            advice = "Press Find new devices.";
            break;
        case NoClock:
            why = "the player's clock from Glass wasn't steady";
            advice = "Leave the film playing.";
            break;
        case NoSound:
            why = "the film's sound from Glass hadn't all arrived";
            advice = "The Wi-Fi may be too slow: move the laptop or the router closer.";
            break;
        default:
            why = "couldn't hear the Arc clearly, too quiet or too noisy";
            advice = "Turn the film up, or pick a louder scene.";
        }
        addRow(now, false, 0, 0, why);
        say("No measurement yet: " + why + ". " + advice + (mode_ == Mode::Listening ? " The rears stay off until there is one." : "") + " Still trying.");
    }

    // Something came out of the comparison, but not clearly enough to be believed.
    void unclear(double now, Ended how, double lag, const measure::Result& r) {
        weakLag_ = lag;
        weakStrength_ = r.strength;
        weakMargin_ = r.margin;
        fail(now, how);
    }

    // `why`: what is wrong with it. A delay with something wrong was heard but rejected.
    void addRow(double now, bool ok, double lag, int conf, const std::string& why) {
        Row r{};
        r.at = now - began_;
        r.event = name(std::max(label_, Check));
        if (ok) label_ = None;  // a failed try still owes the table an answer to it
        r.ok = ok;
        r.delayMs = lag * 1000;
        r.confidence = conf;
        r.note = why;
        r.axisMs = timeline_.empty() ? 0 : timeline_.last().axis * 1000;
        r.clockMs = sync_.tripError() * 1000;
        r.path = pathNumber_;
        r.rejected = ok && !why.empty();
        if (micClock_.skips != skipsAtRow_ && r.note.empty()) r.note = "the laptop's recording skipped before this";
        skipsAtRow_ = micClock_.skips;
        r.item = timeline_.empty() ? 0 : timeline_.last().item;
        if (ok && !r.rejected)
            for (size_t i = rows_.size(); i-- > 0;)
                if (rows_[i].ok && !rows_[i].rejected && rows_[i].path == r.path) {
                    r.changeMs = r.delayMs - rows_[i].delayMs;
                    r.hasChange = true;
                    double axis = r.axisMs - rows_[i].axisMs;
                    if (rows_[i].item == r.item && std::fabs(axis) > 3 && std::fabs(r.changeMs - axis) < 4)
                        r.note = "matches a correction in Glass's own clock, so not the Arc";
                    break;
                }
        rows_.push_back(r);
    }

    void measureArc(std::unique_lock<std::mutex>& l, double now) {
        // No new sound since the last try, or none at all lately: the ring holds old
        // sound that still matches the film as it was then.
        if (now - micHeard_ > kMicGap || micFrame_ <= micTried_) return fail(now, NoMic);
        micTried_ = micFrame_;
        const int64_t frames = int64_t(kWindow * kRate);
        int64_t from = micFrameAt(now - 0.05) - frames;
        from = std::min(from, micFrame_ - frames);
        double start = micClock_.timeOf(double(from));
        // All of it from after the last thing that happened, and up to now.
        if (from < micFreshFrom_ || now - (start + kWindow) > kMicGap) return;
        if (start < std::max(std::max(disturbed_ + kMaxLag, mutedSince_) + kSettle, pathLastBad_)) return;
        double hostFrom = sync_.toServer(start) - kMaxLag, hostTo = sync_.toServer(start + kWindow) - kMinLag;
        if (from < 0 || !timeline_.steady(hostFrom, hostTo)) return fail(now, NoClock);
        // What the front would play at each mic frame if the Arc had no delay,
        // from kMaxLag before the recording to -kMinLag after it.
        int64_t before = int64_t(kMaxLag * kRate), after = int64_t(-kMinLag * kRate), total = before + frames + after;
        std::vector<float> ref(size_t(total), 0.f);
        const int64_t step = 480;
        for (int64_t i = 0; i < total; i += step) {
            auto a = timeline_.at(sync_.toServer(micClock_.timeOf(double(from - before + i))));
            auto b = timeline_.at(sync_.toServer(micClock_.timeOf(double(from - before + i + step))));
            if (!a.moving || !b.moving) return fail(now, NoClock);
            int64_t first = std::llround(a.source * kRate);
            if (a.item != film_.item || !film_.has(first - 9, std::llround(b.source * kRate) + 9)) return fail(now, NoSound);
            for (int64_t k = 0; k < step && i + k < total; k++) {
                double pos = (a.source + (b.source - a.source) * double(k) / double(step)) * kRate;
                int64_t n = int64_t(std::floor(pos));
                float f = float(pos - double(n));
                ref[size_t(i + k)] = film_.get(2, n) * (1 - f) + film_.get(2, n + 1) * f;
            }
        }
        std::vector<float> mic = micCopy(from, frames);
        int gen = micClock_.generation;
        const uint64_t mine = work_;
        measure::Fingerprint room = room_;
        l.unlock();
        if (meanwhile) meanwhile();

        auto ref16 = measure::decimate(ref), mic16 = measure::decimate(mic);
        long lead = long(before / measure::kDecimate);
        auto r = measure::correlate(ref16, mic16, lead, 200, 6000);
        int conf = measure::confidence(r);
        double lag = r.lag, likeness = 0;
        if (room.set) {
            double byPattern = room.match(r, likeness);
            if (likeness >= 0.55) lag = byPattern;
        }
        if (likeness < 0.55) {
            lag = measure::firstArrival(r);
            room.learn(r, lag);
        }
        // Each half on its own has to agree, unless the whole is beyond doubt.
        bool agree = true;
        if (r.strength < 30) {
            size_t h = mic16.size() / 2;
            for (size_t part = 0; part < 2; part++) {
                std::vector<float> m(mic16.begin() + long(part * h), mic16.begin() + long((part + 1) * h));
                std::vector<float> f(ref16.begin() + long(part * h), ref16.begin() + long(part * h + h) + long(ref16.size() - mic16.size()));
                auto p = measure::correlate(f, m, lead, 200, 6000);
                if (std::fabs(p.lag - r.lag) > 0.012) agree = false;
            }
        }
        l.lock();
        if (mine != work_ || gen != micClock_.generation || (mode_ != Mode::Measuring && mode_ != Mode::Listening)) {
            tries_[Overtaken]++;
            return;
        }
        if (r.strength < kStrong) return unclear(now, Weak, lag, r);
        if (!agree) return unclear(now, Split, lag, r);
        bool known = likeness >= 0.75;  // this room's own echo pattern
        if (r.margin < 1.3 && !(known && r.margin >= 1.02)) {
            // Two times fit about as well. A bare room does that (the rival is
            // an echo, so later), a repeating beat can too. Believe it only when
            // different stretches of film keep giving the same answer.
            repeats_ = std::fabs(lag - lastLag_) < 0.002 ? repeats_ + 1 : 1;
            lastLag_ = lag;
            if (repeats_ < 6 || r.rival < r.lag) return unclear(now, TwoAnswers, lag, r);
            conf = std::min(conf, 40);
        }
        repeats_ = 0;
        std::string wrong = invalid();
        if (!wrong.empty()) {
            // Written down now and then, and that is all: what was asked for is still owed.
            tries_[Rejected]++;
            if (pathBadSince_ < 1e17 && !pathBroken_) return;
            if (rejected_ && now - lastRow_ < kCheckEvery) return;
            addRow(now, true, lag, conf, wrong);
            rejected_ = true;
            lastRow_ = now;
            say("Heard the Arc at " + ms(lag * 1000) + " ms, but it doesn't count: " + wrong + ". Pause the film and play the test chirps again.");
            return;
        }
        room_ = room;
        tries_[Good]++;
        addRow(now, true, lag, conf, "");
        pending_ = None;
        lastRow_ = now;
        delay_ = lag;
        if (!haveDelay_ || follow_) playedDelay_ = lag;
        haveDelay_ = true;
        if (mode_ == Mode::Listening) mutedSince_ = 1e18;
        say("Measured: " + ms(lag * 1000) + " ms.");
    }
};
