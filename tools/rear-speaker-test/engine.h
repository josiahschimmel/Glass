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
    bool ok;
    double delayMs;      // sound at the mic behind the player's clock
    int confidence;
    double changeMs;     // from the last good one
    bool hasChange;
    double axisMs;       // the engine's own clock correction then
    double clockMs;      // half the fastest ping round trip then
    uint32_t item;       // which film since Glass started, a bare count
    std::string note;
};

struct Verdict {
    std::string word;    // steady, events, drifts, unsteady, waiting
    std::string text;
};

// The phone check: the rears play the front's sound too, off by a known amount one
// way and then the other, so a recording of the room holds it twice. phone_check.py
// reads the two gaps back and needs nothing else from here.
constexpr double kPhoneLate = 0.110, kPhoneEarly = -0.070, kPhoneEach = 30;

// Within this much of each other counts as the same delay.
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

inline Verdict judge(const std::vector<Row>& rows) {
    std::vector<const Row*> good;
    for (auto& r : rows) if (r.ok) good.push_back(&r);
    if (good.size() < 3) return {"waiting", "Not enough measurements yet."};
    std::vector<double> all;
    double lo = 1e9, hi = -1e9;
    for (auto* r : good) { all.push_back(r->delayMs); lo = std::min(lo, r->delayMs); hi = std::max(hi, r->delayMs); }
    double mid = medianOf(all);
    bool pause = false, skip = false, film = false;
    for (auto* r : good) { pause |= r->event == "pause"; skip |= r->event == "skip"; film |= r->event == "new film"; }
    std::string missing;
    auto need = [&](bool have, const char* what) { if (!have) missing += (missing.empty() ? "" : ", ") + std::string(what); };
    need(pause, "a pause");
    need(skip, "a skip");
    need(film, "a new film");
    std::string more = missing.empty() ? "" : " Still to try: " + missing + ".";
    double spread = std::max(hi - mid, mid - lo);
    if (spread <= kSteadyMs)
        return {"steady", "Steady so far: every measurement is within " + ms(std::max(1.0, spread)) + " ms of " + ms(mid) + " ms." + more};

    // How the delay moved with nothing happening: from an event to the checks after it.
    double worstQuiet = 0;
    std::vector<std::string> kinds;
    int jumps = 0, events = 0;
    double low = good[0]->delayMs, high = low;
    for (size_t i = 1; i < good.size(); i++) {
        const Row& r = *good[i];
        if (r.event == "check") {
            low = std::min(low, r.delayMs);
            high = std::max(high, r.delayMs);
            worstQuiet = std::max(worstQuiet, high - low);
            continue;
        }
        events++;
        if (std::fabs(r.delayMs - good[i - 1]->delayMs) > kSteadyMs) {
            jumps++;
            if (std::find(kinds.begin(), kinds.end(), r.event) == kinds.end()) kinds.push_back(r.event);
        }
        low = high = r.delayMs;
    }
    std::string range = "from " + ms(lo) + " to " + ms(hi) + " ms";
    if (worstQuiet > kSteadyMs)
        return {"drifts", "It moves by itself: up to " + ms(worstQuiet) + " ms with nothing happening (" + range + ")." + more};
    if (jumps > 0) {
        std::string list;
        for (auto& k : kinds) list += (list.empty() ? "" : ", ") + k;
        return {"events", "It changes only on some events (" + list + "): " + std::to_string(jumps) + " of " + std::to_string(events) +
                              " events, " + range + ". Between them it holds still." + more};
    }
    return {"unsteady", "Small changes that add up to more than 10 ms (" + range + ")." + more};
}

class Engine {
public:
    static constexpr double kWindow = 7.0;     // seconds of film per measurement
    static constexpr double kMaxLag = 1.0;     // longest delay looked for
    static constexpr double kMinLag = -0.05;
    static constexpr double kSettle = 0.6;     // after an event, on top of kMaxLag
    static constexpr double kCheckEvery = 45;  // measurements with nothing happening
    static constexpr double kGiveUp = 40;      // tries at one event before a "too quiet" row

    // ---- From the network -------------------------------------------------

    void onPong(const wire::PongBody& p, double now) {
        std::lock_guard<std::mutex> l(mu_);
        int before = sync_.resets;
        sync_.add(double(p.client) * 1e-9, double(p.received) * 1e-9, double(p.sent) * 1e-9, now);
        if (sync_.resets != before) {
            // Glass's clock is another one now: old readings mean nothing, and
            // the rears wait for the sync and a new measurement.
            timeline_.clear();
            note(ClockReset, now);
        }
    }

    void onAudio(const wire::AudioBody& a, double now) {
        std::lock_guard<std::mutex> l(mu_);
        if (!current(a.item, now) || stopped_ || !eligible_) return;
        if (a.discontinuity) {
            if (voice_.pos >= a.source * kRate - 480) cut();
            film_.breakAt(a.source);
        }
        film_.add(a.item, a.source, a.samples.data(), int64_t(a.samples.size() / 3));
        lastAudio_ = now;
    }

    void onTimeline(const wire::TimelineBody& t, double now) {
        std::lock_guard<std::mutex> l(mu_);
        if (!current(t.item, now) || stopped_) return;
        if (!timeline_.empty()) {
            auto& p = timeline_.last();
            bool wasPlaying = PlayerTimeline::normal(p.rate), playing = PlayerTimeline::normal(t.rate);
            if (p.item == t.item && wasPlaying && playing) {
                double jump = (t.source - p.source) - (t.host - p.host);
                if (std::fabs(jump) > 0.25) note(Skip, now);
                else if (std::fabs(jump) > 0.002) {
                    // The engine re-measured where AVPlayer put a segment. Not the Arc.
                    if (std::fabs(t.axis - p.axis) > 0.001) note(Correction, now);
                    else note(Stall, now);
                }
            } else if (p.item == t.item && wasPlaying != playing) note(Stall, now);  // a pause also says so itself
        }
        timeline_.add({t.item, t.host, t.source, t.rate, t.axis});
        if (!PlayerTimeline::normal(t.rate) || disturbed_ > now) disturbed_ = now;
        lastTimeline_ = now;
    }

    void onEvent(const wire::EventBody& e, double now) {
        std::lock_guard<std::mutex> l(mu_);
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
            forget();
            stopped_ = true;
            disturbed_ = now;
            break;
        case wire::AudioStatus:
            atmos_ = e.value;
            atmosSince_ = now;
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

    void onDisconnected() {
        std::lock_guard<std::mutex> l(mu_);
        forget();
        sync_.clear();
        // Glass may be on another film by the time it is back, or counting from one again.
        generation_ = 0;
        stopped_ = eligible_ = false;
        disturbed_ = 1e18;
    }

    // ---- From the sound card ---------------------------------------------

    // Fills `frames` stereo frames; `now` is when the card asked.
    void render(float* out, int frames, double now, Stamp stamp = {}) {
        std::lock_guard<std::mutex> l(mu_);
        outClock_.add(double(outFrame_), now);
        outWitness_.add(stamp, now);
        for (int done = 0; done < frames;) {
            int n = std::min(frames - done, 240);
            renderBlock(out + done * 2, n);
            done += n;
        }
    }

    void capture(const float* in, int frames, double now, Stamp stamp = {}) {
        std::lock_guard<std::mutex> l(mu_);
        double level = 0;
        for (int i = 0; i < frames; i++) {
            mic_[size_t((micFrame_ + i) & (kMicSize - 1))] = in[i];
            level = std::max(level, std::fabs(double(in[i])));
        }
        micFrame_ += frames;
        micLevel_ = std::max(level, micLevel_ * 0.97);
        if (level > 0) lastSound_ = now;
        micClock_.add(double(micFrame_), now);
        micWitness_.add(stamp, now);
    }

    void outputRestarted() {
        std::lock_guard<std::mutex> l(mu_);
        outClock_.clear();
        outWitness_.clear();
        outFrame_ = 0;
        voice_ = Voice();
        if (haveTrip_) recheckSpeakers_ = true;
        haveTrip_ = false;
    }

    void micRestarted() {
        std::lock_guard<std::mutex> l(mu_);
        micClock_.clear();
        micWitness_.clear();
        micFrame_ = 0;
        if (haveTrip_) recheckSpeakers_ = true;
        haveTrip_ = false;
        room_ = measure::Fingerprint();
    }

    // ---- From the page ----------------------------------------------------

    void calibrate(double now) {
        std::lock_guard<std::mutex> l(mu_);
        if (!outClock_.ready() || !micClock_.ready()) { say("The laptop's sound is still starting. Try again in a few seconds."); return; }
        back_ = mode_ == Mode::Calibrating ? back_ : mode_;
        mode_ = Mode::Calibrating;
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
        say("Playing four short chirps. Keep the room quiet for a moment.");
    }

public:

    void startMeasuring(double now) { begin(Mode::Measuring, now); }
    void startListening(double now) { begin(Mode::Listening, now); }

    void stop() {
        std::lock_guard<std::mutex> l(mu_);
        mode_ = Mode::Idle;
        phoneFrom_ = -1;
        say("Stopped.");
    }

    void startPhoneCheck() {
        std::lock_guard<std::mutex> l(mu_);
        if (!rearsAudible()) { say("Turn the rears on and wait until they play, then start the phone check."); return; }
        cut();
        phoneFrom_ = outFrame_;
        say("Phone check: record for the next minute. Don't touch the film or the volume.");
    }

    void setTrim(double msValue) { std::lock_guard<std::mutex> l(mu_); trim_ = std::clamp(msValue, -1000.0, 1000.0) / 1000; }
    void setMuted(bool m) { std::lock_guard<std::mutex> l(mu_); muted_ = m; }
    void setVolume(double v) { std::lock_guard<std::mutex> l(mu_); volume_ = std::clamp(v, 0.0, 2.0); }
    void setFollow(bool f) { std::lock_guard<std::mutex> l(mu_); follow_ = f; }

    // ---- Ten times a second -----------------------------------------------

    void tick(double now) {
        std::unique_lock<std::mutex> l(mu_);
        if (mode_ == Mode::Calibrating) {
            if (now >= chirpDone_) finishCalibration(l, now);
            return;
        }
        if (phoneFrom_ >= 0 && outFrame_ >= phoneFrom_ + int64_t(2 * kPhoneEach * kRate)) {
            cut();
            phoneFrom_ = -1;
            say("Phone check done. Stop the recording and send it with the report.");
        }
        if (mode_ == Mode::Idle) return;
        if (stopped_ || timeline_.empty() || !sync_.ready()) return;
        if (pending_ == None) {
            // An event nobody could hear past is still the reason for what comes next.
            if (mode_ != Mode::Measuring || now - lastRow_ < (owed_ == None ? kCheckEvery : 10)) return;
            pending_ = owed_ == None ? Check : owed_;
            pendingSince_ = now;
        }
        if (now < nextTry_) return;
        double from = now - kWindow - 0.1;
        if (from < disturbed_ + kMaxLag + kSettle || from < mutedSince_ + kSettle) return;
        nextTry_ = now + 1.5;
        measureArc(l, now);
    }

    // ---- For the page and the report --------------------------------------

    struct State {
        Mode mode;
        bool pathKnown, skippedSinceCheck, unlabelled, phoneCheck, synced, haveTrip, haveDelay, playing, muted, follow, atmosKnown, needsAtmos, micSilent, recheckSpeakers, measuringNow, stalled;
        double pathMs, tripMs, delayMs, rearMs, trimMs, volume, clockMs, clockPpm, micLevel, aheadSeconds, atmos;
        int confidence;
        long drops, untimed;
        int hiccups;
        std::string message;
        std::vector<Row> rows;
        Verdict verdict;
    };

    State state(double now) {
        std::lock_guard<std::mutex> l(mu_);
        State s{};
        s.mode = mode_;
        s.synced = sync_.ready();
        s.pathKnown = havePath_;
        s.pathMs = pathMoved();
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
        s.clockMs = sync_.tripError() * 1000;
        s.clockPpm = sync_.ppm();
        s.micLevel = micLevel_;
        s.drops = drops_;
        s.untimed = untimed_;
        s.unlabelled = unlabelled_;
        s.phoneCheck = phoneFrom_ >= 0;
        s.hiccups = outClock_.skips + micClock_.skips;
        s.message = message_;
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
    bool synced() { std::lock_guard<std::mutex> l(mu_); return sync_.ready(); }
    long jumps() { std::lock_guard<std::mutex> l(mu_); return jumps_; }

private:
    enum What { None, Check, Stall, Correction, Speed, Pause, Skip, ClockReset, Track, NewFilm, Start };
    static constexpr int kChirps = 4;
    static constexpr int64_t kMicSize = 1 << 20;  // 21 s

    struct Voice { bool on = false; double pos = 0, gain = 0; };

    std::mutex mu_;
    ClockSync sync_;
    PlayerTimeline timeline_;
    FilmAudio film_;
    DeviceClock outClock_, micClock_;
    Witness outWitness_, micWitness_;
    double pathAtCheck_ = 0;
    bool havePath_ = false;
    int skipsAtCheck_ = 0, skipsAtRow_ = 0;
    int64_t outFrame_ = 0, micFrame_ = 0;
    std::vector<float> mic_ = std::vector<float>(size_t(kMicSize), 0.f);
    double micLevel_ = 0, lastSound_ = 0;

    Mode mode_ = Mode::Idle, back_ = Mode::Idle;
    std::string message_;
    double began_ = -1, lastRow_ = 0, nextTry_ = 0, pendingSince_ = 0, disturbed_ = -1e9, mutedSince_ = 1e18;
    What pending_ = None, owed_ = None;
    std::vector<Row> rows_;

    double atmos_ = 0, atmosSince_ = 0, lastAudio_ = 0, lastTimeline_ = 0;
    bool stopped_ = false;
    long drops_ = 0, untimed_ = 0;

    // Glass numbers every film and every audio track it plays, always upwards.
    // Sound, readings and events from an older one are thrown away, and a new one
    // is silent until Glass says it is TrueHD Atmos.
    uint32_t generation_ = 0, lastGeneration_ = 0;
    bool eligible_ = false, unlabelled_ = false;
    int64_t phoneFrom_ = -1;   // output frame the phone check began at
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

    Voice voice_, old_;
    long jumps_ = 0;

    // The laptop's speaker-plus-mic delay by its stamps, against the call times.
    bool path(double& p) const {
        if (!outWitness_.ready() || !micWitness_.ready()) return false;
        p = outWitness_.against(outClock_, double(outFrame_)) - micWitness_.against(micClock_, double(micFrame_));
        return true;
    }
    // How far it has moved since the chirps, in ms; 0 when there is no telling.
    double pathMoved() const {
        double p;
        return havePath_ && path(p) ? (p - pathAtCheck_) * 1000 : 0;
    }

    double rearDelay() const { return playedDelay_ - trip_; }
    void say(const std::string& m) { message_ = m; }

    static const char* name(What w) {
        switch (w) {
        case Check: return "check";
        case Stall: return "buffering";
        case Correction: return "clock fix";
        case ClockReset: return "clock reset";
        case Speed: return "speed";
        case Pause: return "pause";
        case Skip: return "skip";
        case Track: return "audio track";
        case NewFilm: return "new film";
        case Start: return "start";
        default: return "";
        }
    }

    bool current(uint32_t item, double now) {
        if (item < generation_) return false;
        if (item == generation_) return true;
        // On from another one, or back after a lost connection to find it changed.
        bool changed = lastGeneration_ != 0 && item != lastGeneration_;
        bool lost = generation_ == 0;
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

    void note(What w, double now) {
        disturbed_ = now;
        repeats_ = 0;
        if (phoneFrom_ >= 0) {
            phoneFrom_ = -1;
            say("The film changed, so the phone check stopped. Start it and the recording again.");
        }
        if (mode_ != Mode::Measuring && mode_ != Mode::Listening) return;
        if (w > pending_) pending_ = w;
        pendingSince_ = now;
        nextTry_ = 0;
        if (mode_ == Mode::Listening && mutedSince_ > now) mutedSince_ = now;
    }

    void begin(Mode m, double now) {
        std::lock_guard<std::mutex> l(mu_);
        if (mode_ == Mode::Calibrating) { say("Wait for the chirps to finish, then press that again."); return; }
        if (m == Mode::Listening && !haveTrip_) { say("Do the speaker check first, so the rears can be lined up."); return; }
        if (began_ < 0) began_ = now;
        bool fresh = rows_.empty();
        mode_ = m;
        // Going on to listening with a measurement in hand: play at once.
        if (m == Mode::Listening && haveDelay_) {
            pending_ = None;
            mutedSince_ = 1e18;
            say("Rears on.");
            return;
        }
        pending_ = fresh ? Start : Check;
        pendingSince_ = now;
        nextTry_ = 0;
        mutedSince_ = now;
        say("Listening to the Arc. This takes about ten seconds of steady sound.");
    }

    bool rearsAudible() const {
        return eligible_ && !stopped_ && mode_ == Mode::Listening && haveTrip_ && haveDelay_ && pending_ == None && !muted_;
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
        return frame < phoneFrom_ + int64_t(kPhoneEach * kRate) ? kPhoneLate : kPhoneEarly;
    }

    // Film sample position for output frame `frame`; false when silent.
    bool target(int64_t frame, double& pos) {
        double host = sync_.toServer(outClock_.timeOf(double(frame))) - rearDelay() - trim_ - phoneOffset(frame);
        auto w = timeline_.at(host);
        pos = w.source * kRate;
        return w.moving && w.item == film_.item;
    }

    void play(Voice& v, float* out, int n, double step, bool wanted) {
        if (!v.on) return;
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
    }

    void renderBlock(float* out, int n) {
        std::fill(out, out + n * 2, 0.f);
        double p0, p1;
        bool moving = sync_.ready() && outClock_.ready() && target(outFrame_, p0) && target(outFrame_ + n, p1);
        bool audible = rearsAudible();
        if (moving) {
            // How fast the film moves per output frame: 1, give or take the clocks.
            double slope = std::clamp((p1 - p0) / n, 0.999, 1.001);
            double error = p0 - voice_.pos;
            if (!voice_.on || voice_.gain <= 0) {
                voice_.on = true;
                voice_.pos = p0;
                voice_.gain = 0;
                error = 0;
            } else if (std::fabs(error) > 0.030 * kRate) {
                // Too far to glide: fade one out while the other fades in.
                old_ = voice_;
                voice_.pos = p0;
                voice_.gain = 0;
                error = 0;
                jumps_++;
            }
            // Glide the rest, at most 1 ms per second: too slow to hear.
            double step = slope + std::clamp(error / (1.5 * kRate), -0.001, 0.001);
            play(voice_, out, n, step, audible);
            if (!voice_.on) { voice_.on = true; voice_.gain = 0; }  // keep following while muted
        } else {
            play(voice_, out, n, 1, false);
        }
        play(old_, out, n, 1, false);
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
        if (chirpOutGen_ != outClock_.generation || chirpMicGen_ != micClock_.generation) {
            if (chirpTries_ < 3) return chirps(now);
            mode_ = back_;
            say("The laptop's sound skipped during the check. Try it again.");
            return;
        }
        mode_ = back_;
        struct Take { std::vector<float> mic; double offset; };
        std::vector<Take> takes;
        const double pre = 0.1, len = 0.25 + 0.5;
        for (int64_t at : chirpAt_) {
            double due = outClock_.timeOf(double(at));
            // Mic frame recorded at that moment, then its exact time.
            int64_t m = micFrameAt(due - pre);
            takes.push_back({micCopy(m, int64_t((pre + len) * kRate)), micClock_.timeOf(double(m)) - due});
        }
        l.unlock();
        std::vector<double> trips;
        double weakest = 1e9;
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
            weakest = std::min(weakest, std::min(r.strength / 10, r.margin / 1.5));
            trips.push_back(r.lag + t.offset);
        }
        double mid = medianOf(trips), spread = 0;
        for (double t : trips) spread = std::max(spread, std::fabs(t - mid));
        l.lock();
        if (weakest < 1 || spread > 0.0025 || mid < 0 || mid > 0.5) {
            say("The mic couldn't hear the chirps clearly. Turn the speakers up, move the laptop closer to them, pause the film and try again.");
            return;
        }
        trip_ = mid;
        haveTrip_ = true;
        havePath_ = path(pathAtCheck_);
        skipsAtCheck_ = outClock_.skips + micClock_.skips;
        recheckSpeakers_ = false;
        say("Speaker check done: the laptop's own sound takes " + ms(trip_ * 1000) + " ms from speaker to mic.");
    }

    int64_t micFrameAt(double when) const {
        double n = when * kRate;
        for (int i = 0; i < 4; i++) n += (when - micClock_.timeOf(n)) * kRate;
        return std::llround(n);
    }

    void fail(double now) {
        // A quiet scene isn't an answer: keep trying, then say so once.
        if (now - pendingSince_ < kGiveUp) return;
        if (rows_.empty() || rows_.back().ok || pending_ > std::max(owed_, Check))
            addRow(now, false, 0, 0, "too quiet or too noisy to tell");
        if (pending_ != Check) owed_ = std::max(owed_, pending_);
        pending_ = None;
        lastRow_ = now;
        if (mode_ == Mode::Listening) mutedSince_ = 1e18;
        say("Couldn't hear the Arc clearly enough. Turn the film up, or pick a louder scene.");
    }

    void addRow(double now, bool ok, double lag, int conf, const std::string& why) {
        Row r{};
        r.at = now - began_;
        r.event = name(pending_);
        r.ok = ok;
        r.delayMs = lag * 1000;
        r.confidence = conf;
        r.note = why;
        r.axisMs = timeline_.empty() ? 0 : timeline_.last().axis * 1000;
        r.clockMs = sync_.tripError() * 1000;
        if (std::fabs(pathMoved()) > kPathLimitMs) r.note = "the laptop's own sound path moved " + ms(pathMoved()) + " ms since the chirps";
        if (micClock_.skips != skipsAtRow_ && r.note.empty()) r.note = "the laptop's recording skipped before this";
        skipsAtRow_ = micClock_.skips;
        r.item = timeline_.empty() ? 0 : timeline_.last().item;
        if (ok)
            for (size_t i = rows_.size(); i-- > 0;)
                if (rows_[i].ok) {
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
        const int64_t frames = int64_t(kWindow * kRate);
        int64_t from = micFrameAt(now - 0.05) - frames;
        from = std::min(from, micFrame_ - frames);
        double start = micClock_.timeOf(double(from));
        double hostFrom = sync_.toServer(start) - kMaxLag, hostTo = sync_.toServer(start + kWindow) - kMinLag;
        if (from < 0 || !timeline_.steady(hostFrom, hostTo)) return fail(now);
        // What the front would play at each mic frame if the Arc had no delay,
        // from kMaxLag before the recording to -kMinLag after it.
        int64_t before = int64_t(kMaxLag * kRate), after = int64_t(-kMinLag * kRate), total = before + frames + after;
        std::vector<float> ref(size_t(total), 0.f);
        const int64_t step = 480;
        for (int64_t i = 0; i < total; i += step) {
            auto a = timeline_.at(sync_.toServer(micClock_.timeOf(double(from - before + i))));
            auto b = timeline_.at(sync_.toServer(micClock_.timeOf(double(from - before + i + step))));
            if (!a.moving || !b.moving || a.item != film_.item) return fail(now);
            int64_t first = std::llround(a.source * kRate);
            if (!film_.has(first - 9, std::llround(b.source * kRate) + 9)) return fail(now);
            for (int64_t k = 0; k < step && i + k < total; k++) {
                double pos = (a.source + (b.source - a.source) * double(k) / double(step)) * kRate;
                int64_t n = int64_t(std::floor(pos));
                float f = float(pos - double(n));
                ref[size_t(i + k)] = film_.get(2, n) * (1 - f) + film_.get(2, n + 1) * f;
            }
        }
        std::vector<float> mic = micCopy(from, frames);
        int gen = micClock_.generation;
        double disturbed = disturbed_;
        What what = pending_;
        measure::Fingerprint room = room_;
        l.unlock();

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
        if (gen != micClock_.generation || disturbed != disturbed_ || (mode_ != Mode::Measuring && mode_ != Mode::Listening)) return;
        if (r.strength < 14 || !agree) return fail(now);
        bool known = likeness >= 0.75;  // this room's own echo pattern
        if (r.margin < 1.3 && !(known && r.margin >= 1.02)) {
            // Two times fit about as well. A bare room does that (the rival is
            // an echo, so later), a repeating beat can too. Believe it only when
            // different stretches of film keep giving the same answer.
            repeats_ = std::fabs(lag - lastLag_) < 0.002 ? repeats_ + 1 : 1;
            lastLag_ = lag;
            if (repeats_ < 6 || r.rival < r.lag) return fail(now);
            conf = std::min(conf, 40);
        }
        repeats_ = 0;
        room_ = room;
        pending_ = std::max(what, owed_);
        owed_ = None;
        addRow(now, true, lag, conf, "");
        pending_ = None;
        lastRow_ = now;
        delay_ = lag;
        if (!haveDelay_ || follow_ || mode_ == Mode::Measuring) playedDelay_ = lag;
        haveDelay_ = true;
        if (mode_ == Mode::Listening) mutedSince_ = 1e18;
        say("Measured: " + ms(lag * 1000) + " ms.");
    }
};
