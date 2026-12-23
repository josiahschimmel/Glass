// Runs the test's own engine against a simulated Apple TV, soundbar, room,
// laptop and network, where the true delay is known. Virtual time: hours in
// seconds. `tests` runs everything; `tests NAME` runs one.
#include <cstdio>
#include <cstdlib>
#include <deque>

#include "engine.h"
#include "made_up_film.h"

static int failures = 0;
#define CHECK(cond, ...) do { if (!(cond)) { failures++; printf("  FAIL %s:%d %s  ", __FILE__, __LINE__, #cond); printf(__VA_ARGS__); printf("\n"); } } while (0)

// ---- Message bytes: the same strings as RearSpeakerTests.swift ------------

static std::string hex(const wire::Bytes& b) {
    std::string s;
    char t[3];
    for (uint8_t v : b) { snprintf(t, 3, "%02x", v); s += t; }
    return s;
}
static wire::Bytes bytes(const std::string& h) {
    wire::Bytes b;
    for (size_t i = 0; i + 1 < h.size(); i += 2) b.push_back(uint8_t(strtol(h.substr(i, 2).c_str(), nullptr, 16)));
    return b;
}

static void testWire() {
    CHECK(hex(wire::hello(wire::ClockRole, "012345")) == "47525354010100000700000001303132333435", "hello");
    CHECK(hex(wire::ping(9, 0x0102030405060708)) == "47525354010300000c000000090000000807060504030201", "ping");
    std::string all = "47525354010200000100000001"
                      "47525354010400001c00000007000000010000000000000002000000000000000807060504030201"
                      "475253540105000020000000030000000200000003010000000000000000f83f0100ffff00010000ff7f0180"
                      "4752535401060000240000000300000000ca9a3b00000000000000000000f83f000000000000f03f000000000000e0bf"
                      "475253540107000018000000030000000800000001000000000000000000000000008040";
    auto raw = bytes(all);
    for (size_t cut = 0; cut <= raw.size(); cut++) {
        wire::Reader r;
        std::vector<wire::Message> got;
        wire::Message m;
        r.append(raw.data(), cut);
        while (r.next(m)) got.push_back(m);
        r.append(raw.data() + cut, raw.size() - cut);
        while (r.next(m)) got.push_back(m);
        CHECK(got.size() == 5 && !r.bad, "cut %zu", cut);
        if (got.size() != 5) return;
        wire::PongBody p; wire::AudioBody a; wire::TimelineBody t; wire::EventBody e;
        CHECK(got[0].type == wire::Welcome && got[0].body[0] == wire::WrongCode, "welcome");
        CHECK(wire::parse(got[1], p) && p.seq == 7 && p.client == 1 && p.received == 2 && p.sent == 0x0102030405060708, "pong");
        CHECK(wire::parse(got[2], a) && a.item == 3 && a.source == 1.5 && a.discontinuity && a.samples.size() == 6 && a.samples[5] == -32767, "audio");
        CHECK(wire::parse(got[3], t) && t.host == 1 && t.source == 1.5 && t.rate == 1 && t.axis == -0.5, "timeline");
        CHECK(wire::parse(got[4], e) && e.kind == wire::AudioStatus && e.value == 512, "event");
    }
    wire::Reader bad;
    wire::Message m;
    auto junk = bytes("4745542f2048545450000000");
    bad.append(junk.data(), junk.size());
    CHECK(!bad.next(m) && bad.bad, "junk");
    // Truncated and lying bodies must be refused, not read past the end.
    wire::AudioBody a;
    wire::Message lie{wire::Audio, wire::Bytes(20, 0xff)};
    CHECK(!wire::parse(lie, a), "lying audio");
    lie.body.assign(3, 0);
    CHECK(!wire::parse(lie, a), "short audio");
}

// ---- The simulated living room --------------------------------------------

struct Setup {
    double seconds = 180;
    double arc = 0.180;              // true delay: player's clock to sound at the mic's position
    double hostPpm = 0, outPpm = 0, micPpm = 0;
    double jitter = 0.002, stallEvery = 1e9, stall = 0;  // network
    double rttBase = 0.002;
    double callbackLate = 0.002;     // sound threads
    double echo = 0.5, noise = 0.004;
    double rearsInMic = 0.3;
    double outLatency = 0.045, micLatency = 0.020;
    double surroundLeak = 0.5;       // the Arc also plays the surrounds
    unsigned seed = 1;
    bool listen = false;             // switch to listening once measured
    double dropAudioAt = 1e9;        // Glass drops audio for 3 s
    double glitchAt = 1e9;           // the laptop's output skips 60 ms
    std::vector<float>* phone = nullptr;  // a recording made beside the laptop
    double wobble = 0;               // of Glass's clock readings, either way, in seconds
    bool stamps = false;             // the sound card says when each frame was at it
    std::function<void(Engine&, double, uint32_t)> meanwhile;  // from another thread, while an answer is worked out
    bool loop = false;               // the film is one half-second beat, over and over
};

struct Act {
    double at;
    enum { Pause, Play, Seek, NewFilm, ArcTo, Axis, Stall, Stop, OtherTrack, AtmosTrack, ClockJump, Trim, Phone,
           Listen, Halt, Mute, Chirps, NewMic, MicLate, Disconnect,
           MicStop, StampsStop, Follow, SoundGone } what;  // Halt is the page's Stop
    double value = 0;
};

struct Outcome {
    Engine::State state;
    std::vector<double> errors;      // rears minus Arc, ms, sampled while audible
    double audible = 0;              // share of the last minute with rears on
    std::vector<std::pair<double, double>> truth;  // time, true mic delay
    long jumps = 0;
    std::vector<std::pair<double, float>> rears;  // time each block was asked for, its loudest sample
    std::vector<std::pair<double, double>> errorAt;  // as errors, with the time
    double worstAfter(double T) const {
        double m = 0;
        for (auto& r : errorAt) if (r.first >= T) m = std::max(m, std::fabs(r.second));
        return m;
    }
    double unsyncedFor = 0;                       // time not synced after the first sync
    // Loudest the rears got in a stretch of time.
    float loudest(double from, double to) const {
        float m = 0;
        for (auto& r : rears) if (r.first >= from && r.first < to) m = std::max(m, r.second);
        return m;
    }
};

static Outcome run(const Setup& c, std::vector<Act> acts, bool trace = false) {
    static Film real[2] = {Film(11), Film(22)};
    static Film beat[2] = {Film(11), Film(22)};
    static bool looped = [] {
        for (auto& f : beat) for (auto* ch : {&f.front, &f.left, &f.right}) for (size_t i = 24000; i < ch->size(); i++) (*ch)[i] = (*ch)[i - 24000];
        return true;
    }();
    (void)looped;
    Film* films = c.loop ? beat : real;
    std::mt19937 g(c.seed);
    std::exponential_distribution<double> late(1);
    std::uniform_real_distribution<double> u(0, 1);
    std::normal_distribution<float> gauss(0, 1);
    Engine e;
    Outcome out;
    uint32_t link = e.onConnected(5000);
    double nowT = 0;
    if (c.meanwhile) e.meanwhile = [&] { c.meanwhile(e, nowT, link); };

    // T is true time. Each clock reads it differently.
    auto local = [&](double T) { return 5000 + T; };
    double hostJumpAt = 1e18, hostJump = 0;  // the Apple TV restarting: another clock
    auto host = [&](double T) { return 90000 + T * (1 + c.hostPpm * 1e-6) + (T >= hostJumpAt ? hostJump : 0); };

    // The player: pieces of host time with a start position. `source` is what the
    // tap stamps; the item clock's axis can be corrected without the sound moving.
    struct Piece { double T, source; bool playing; uint32_t item; int film; };
    std::vector<Piece> player{{0, 20, false, 1, 1}};
    std::vector<std::pair<double, double>> arc{{0, c.arc}};
    std::vector<std::pair<double, double>> axis{{0, 0}};  // error in what Glass reports, ms
    auto pieceAt = [&](double T) { size_t i = player.size(); while (i > 1 && player[i - 1].T > T) i--; return player[i - 1]; };
    auto sourceAt = [&](double T) { auto p = pieceAt(T); return p.source + (p.playing ? (T - p.T) * (1 + c.hostPpm * 1e-6) : 0); };
    auto stepAt = [](const std::vector<std::pair<double, double>>& v, double T) { double r = v[0].second; for (auto& x : v) if (x.first <= T) r = x.second; return r; };

    struct Packet { double T; int kind; wire::PongBody pong; wire::AudioBody audio; wire::TimelineBody line; wire::EventBody event; };
    auto later = [](const Packet& a, const Packet& b) { return a.T < b.T; };
    std::deque<Packet> stream, clock;
    double streamFree = 0, clockFree = 0;
    auto travel = [&](double T, double& free) {
        double d = c.rttBase / 2 + c.jitter * late(g);
        double inStall = std::fmod(T, c.stallEvery);
        if (c.stall > 0 && T > 5 && inStall < c.stall) d += c.stall - inStall;
        free = std::max(free, T + d);  // TCP keeps the order: one late packet holds up the rest
        return free;
    };
    auto sendEvent = [&](double T, uint8_t kind, double v = 0) {
        Packet p{};
        p.T = travel(T, streamFree);
        p.kind = 3;
        p.event = {player.back().item, kind, host(T), v};
        stream.push_back(p);
    };
    (void)later;

    acts.insert(acts.begin(), {{1.0, Act::Play}});
    size_t act = 0;
    double tapEnd = 20, tapFrom = 1.05, nextLine = 0, nextPing = 0, nextOut = 0.01, nextMic = 0.013, nextTick = 0;
    uint32_t tapItem = 1;
    int64_t outN = 0, micN = 0;
    double micFrom = 0;
    bool stamps = c.stamps;
    double outSkip = 0, micLate = 0, awayUntil = 0;
    bool stopped = false, breaks = true;  // breaks: the next sound doesn't follow on
    bool wasSynced = false;
    bool glitched = false, calibrated = false, started = false, listening = false;
    std::vector<float> emitted(size_t(kRate) * 4, 0.f);  // laptop speaker, by true time * kRate
    std::vector<std::pair<double, float>> echoes;
    for (int i = 0; i < 14; i++) echoes.push_back({0.002 + 0.25 * u(g) * u(g), float(c.echo * std::pow(0.8, i) * (u(g) < 0.5 ? -1 : 1))});
    const int buf = 480;
    double audibleTime = 0;

    for (double T = 0; T < c.seconds; T += 0.001) {
        nowT = T;
        while (act < acts.size() && acts[act].at <= T) {
            auto a = acts[act++];
            Piece p{T, sourceAt(T), player.back().playing, player.back().item, player.back().film};
            switch (a.what) {
            case Act::Pause: p.playing = false; player.push_back(p); sendEvent(T, wire::Paused); break;
            case Act::Play: p.playing = true; player.push_back(p); sendEvent(T, wire::Played); sendEvent(T, wire::AudioStatus, 512); break;
            case Act::Seek:
                sendEvent(T, wire::SeekStarted);
                p.playing = false; player.push_back(p);
                p = {T + 0.4, a.value, true, p.item, p.film}; player.push_back(p);
                sendEvent(T + 0.4, wire::SeekLanded);
                tapEnd = a.value - 1;
                breaks = true;
                break;
            case Act::NewFilm:
                sendEvent(T, wire::Stopped);
                p = {T, 5, false, p.item + 1, 1 - p.film}; player.push_back(p);
                sendEvent(T, wire::FilmOpened);
                stopped = false;
                p = {T + 1.5, 5, true, p.item, p.film}; player.push_back(p);
                sendEvent(T + 1.5, wire::Played); sendEvent(T + 1.6, wire::AudioStatus, 512);
                tapEnd = 4; tapItem = p.item; tapFrom = T + 1.6; breaks = true;
                break;
            case Act::Stop:
                // Nothing after it: no other film, no more readings or sound.
                sendEvent(T, wire::Stopped);
                p.playing = false; player.push_back(p);
                stopped = true;
                break;
            case Act::OtherTrack:
                // The picture and the clock carry on under a track with no rears.
                p.item++; player.push_back(p);
                sendEvent(T, wire::AudioStatus, 0);
                tapFrom = 1e18;
                break;
            case Act::AtmosTrack:
                p.item++; player.push_back(p);
                sendEvent(T, wire::AudioStatus, 0); sendEvent(T + 1.6, wire::AudioStatus, 512);
                tapItem = p.item; tapFrom = T + 1.6; tapEnd = p.source; breaks = true;
                break;
            case Act::Trim: e.setTrim(a.value); break;
            case Act::Phone: e.startPhoneCheck(); break;
            case Act::Listen: listening = true; e.startListening(local(T)); break;
            case Act::Halt: e.stop(); break;
            case Act::Mute: e.setMuted(a.value != 0); break;
            case Act::Chirps: e.calibrate(local(T)); break;
            case Act::NewMic: e.micRestarted(); micN = 0; micFrom = T; break;
            case Act::MicLate: micLate = a.value; break;
            case Act::MicStop: micFrom += a.value; nextMic += a.value; break;  // and nothing of those seconds is ever heard
            case Act::StampsStop: stamps = false; break;
            case Act::Follow: e.setFollow(a.value != 0); break;
            case Act::SoundGone: tapFrom = 1e18; break;
            case Act::Disconnect:
                e.onDisconnected(link, local(T));
                stream.clear(); clock.clear();
                awayUntil = T + a.value;
                break;
            case Act::ClockJump: hostJumpAt = T; hostJump = a.value; break;
            case Act::ArcTo: arc.push_back({T, a.value}); break;
            case Act::Axis: axis.push_back({T, a.value}); break;
            case Act::Stall:
                sendEvent(T, wire::BufferingStarted);
                p.playing = false; player.push_back(p);
                p.T = T + a.value; p.playing = true; player.push_back(p);
                sendEvent(T + a.value, wire::BufferingEnded);
                break;
            }
        }
        if (T < awayUntil) { stream.clear(); clock.clear(); }
        else if (awayUntil > 0) {
            // Glass starts over with a laptop that comes back.
            awayUntil = 0;
            link = e.onConnected(local(T));
            tapEnd = sourceAt(T) - 1;
            breaks = true;
            sendEvent(T, wire::AudioStatus, 512);
        }
        const Film& film = films[player.back().film];
        // Glass: sound up to 10 s ahead, readings, ping replies.
        double src = sourceAt(T);
        if (!stopped && T >= tapFrom && tapEnd < src + 10 && tapEnd < 390) {
            Packet p{};
            p.kind = 1;
            p.audio.item = tapItem;
            p.audio.source = tapEnd;
            p.audio.channels = 3;
            p.audio.discontinuity = breaks;
            breaks = false;
            int n = 5120;
            p.audio.samples.resize(size_t(n) * 3);
            int64_t base = std::llround(tapEnd * kRate);
            for (int i = 0; i < n; i++) {
                size_t k = size_t(base + i);
                p.audio.samples[size_t(i) * 3] = int16_t(film.left[k] * 32767);
                p.audio.samples[size_t(i) * 3 + 1] = int16_t(film.right[k] * 32767);
                p.audio.samples[size_t(i) * 3 + 2] = int16_t(film.front[k] * 32767);
            }
            tapEnd = double(base + n) / kRate;
            p.T = travel(T, streamFree);
            if (T < c.dropAudioAt || T > c.dropAudioAt + 3) stream.push_back(p);
            else breaks = true;
        }
        if (!stopped && T >= nextLine) {
            nextLine = T + 0.1 + 0.02 * u(g);
            auto pc = pieceAt(T);
            Packet p{};
            p.kind = 2;
            double ax = stepAt(axis, T) / 1000;
            p.line = {pc.item, host(T), src + ax + c.wobble * (2 * u(g) - 1), pc.playing ? 1.0 : 0.0, ax};
            p.T = travel(T, streamFree);
            stream.push_back(p);
        }
        if (T >= nextPing) {
            nextPing = T + (T < 2 ? 0.02 : 0.1);
            double arrive = T + c.rttBase / 2 + c.jitter * late(g) * 1.5;  // worse one way
            Packet p{};
            p.pong = {0, uint64_t(local(T) * 1e9), uint64_t(host(arrive) * 1e9), uint64_t(host(arrive + 0.0001) * 1e9)};
            p.T = travel(arrive + 0.0001, clockFree);
            clock.push_back(p);
        }
        while (!clock.empty() && clock.front().T <= T) { e.onPong(link, clock.front().pong, local(clock.front().T)); clock.pop_front(); }
        while (!stream.empty() && stream.front().T <= T) {
            auto& p = stream.front();
            double now = local(p.T);
            if (p.kind == 1) e.onAudio(link, p.audio, now);
            if (p.kind == 2) e.onTimeline(link, p.line, now);
            if (p.kind == 3) e.onEvent(link, p.event, now);
            stream.pop_front();
        }
        // Speaker: frame n leaves it at (n / rate + outLatency), plus any skip.
        if (T >= nextOut) {
            if (T > c.glitchAt && !glitched) { glitched = true; outSkip = 0.060; }
            double due = 0.01 + double(outN) / kRate / (1 + c.outPpm * 1e-6) + outSkip;
            if (T >= due) {
                float block[buf * 2];
                double s0 = e.playingSource();
                // When the card asked, to the microsecond: the simulation's own steps of a
                // millisecond would look like a clock that creeps and jumps.
                e.render(block, buf, local(std::max(nextOut, due)), stamps ? Stamp{double(outN), local(due + c.outLatency)} : Stamp{});
                float loud = 0;
                for (float v : block) loud = std::max(loud, std::fabs(v));
                out.rears.push_back({T, loud});
                double leaves = due + c.outLatency;
                for (int i = 0; i < buf; i++) emitted[size_t(std::llround((leaves + i / kRate) * kRate)) % emitted.size()] = block[i * 2];
                if (!std::isnan(s0) && listening) {
                    // When does the Arc play the same film sample at the same spot?
                    double arcT = leaves;
                    for (int k = 0; k < 6; k++) arcT += s0 - sourceAt(arcT - stepAt(arc, arcT));
                    double err = (leaves - arcT) * 1000;
                    if (pieceAt(arcT - stepAt(arc, arcT)).playing) { out.errors.push_back(err); out.errorAt.push_back({T, err}); }
                    if (T > c.seconds - 60) audibleTime += buf / kRate;
                }
                outN += buf;
            }
            nextOut = 0.01 + double(outN) / kRate / (1 + c.outPpm * 1e-6) + outSkip + c.callbackLate * std::min(4.0, late(g));
        }
        if (T >= nextMic) {
            // The block just finished recording; its last frame was heard micLatency ago.
            float block[buf];
            double rate = kRate * (1 + c.micPpm * 1e-6);
            for (int i = 0; i < buf; i++) {
                double t = micFrom + double(micN + i) / rate - c.micLatency - micLate;
                double d = stepAt(arc, t);
                double s = sourceAt(t - d);
                auto pc = pieceAt(t - d);
                float v = 0;
                if (pc.playing && t > d) {
                    const Film& f = films[pc.film];
                    v = f.at(f.front, s) + float(c.surroundLeak) * (f.at(f.left, s) - f.at(f.right, s));
                    for (auto& ec : echoes) v += ec.second * f.at(f.front, s - ec.first);
                }
                int64_t em = std::llround(t * kRate);
                if (em > 0) v += float(c.rearsInMic) * emitted[size_t(em) % emitted.size()];
                block[i] = v * 0.4f + float(c.noise) * gauss(g);
            }
            micN += buf;
            if (c.phone) c.phone->insert(c.phone->end(), block, block + buf);
            e.capture(block, buf, local(nextMic), stamps ? Stamp{double(micN), local(micFrom + double(micN) / rate - c.micLatency - micLate)} : Stamp{});
            nextMic = micFrom + double(micN + buf) / rate + c.callbackLate * std::min(4.0, late(g));
        }
        if (T >= nextTick) {
            nextTick = T + 0.1;
            double now = local(T);
            e.tick(now);
            wasSynced |= e.synced();
            if (wasSynced && !e.synced()) out.unsyncedFor += 0.1;
            auto s = e.state(now);
            if (!calibrated && T > 4) { calibrated = true; e.calibrate(now); }
            if (calibrated && !started && T > 9.5) { started = true; e.startMeasuring(now); }
            if (c.listen && started && !listening && s.rows.size() >= 1 && s.haveDelay) { listening = true; e.startListening(now); }
            out.truth.push_back({T, (stepAt(arc, T) + c.micLatency + micLate) * 1000});
        }
    }
    out.state = e.state(local(c.seconds));
    out.audible = audibleTime / 60;
    out.jumps = e.jumps();
    if (trace) {
        printf("    trip %.2f ms (true %.2f), rears at %.1f, clock ±%.2f ms %.1f ppm, hiccups %d, %s\n", out.state.tripMs,
               (c.outLatency + c.micLatency) * 1000, out.state.rearMs, out.state.clockMs, out.state.clockPpm, out.state.hiccups, out.state.message.c_str());
        for (auto& r : out.state.rows)
            printf("    %6.1f s  %-10s %s %7.2f ms  conf %3d  change %+6.2f  %s\n", r.at + 9.5, r.event.c_str(), r.ok ? "ok" : "--", r.delayMs, r.confidence, r.changeMs, r.note.c_str());
        printf("    %s: %s\n", out.state.verdict.word.c_str(), out.state.verdict.text.c_str());
    }
    return out;
}

// Measured minus true, for every good row (the row's delay includes the mic's own).
static double worstRow(const Outcome& o, double& mean) {
    double worst = 0;
    mean = 0;
    int n = 0;
    for (auto& r : o.state.rows) {
        if (!r.ok) continue;
        double T = r.at + 9.5, truth = 0;
        for (auto& t : o.truth) if (t.first <= T - 1) truth = t.second;
        worst = std::max(worst, std::fabs(r.delayMs - truth));
        mean += r.delayMs - truth;
        n++;
    }
    if (n) mean /= n;
    return worst;
}
static double percentile(std::vector<double> v, double p) {
    if (v.empty()) return 1e9;
    for (auto& x : v) x = std::fabs(x);
    std::sort(v.begin(), v.end());
    return v[size_t(p * double(v.size() - 1))];
}

static const std::vector<Act> kEvening = {{40, Act::Pause}, {45, Act::Play}, {70, Act::Seek, 150}, {100, Act::NewFilm},
                                          {130, Act::Pause}, {134, Act::Play}, {155, Act::Seek, 60}};

// ---- What must never play ----------------------------------------------------

static void testClockSyncStartsOver() {
    ClockSync s;
    auto trip = [&](double t, double offset) { s.add(t, t + offset + 0.001, t + offset + 0.001, t + 0.002); };
    double t = 0;
    for (int i = 0; i < 100; i++, t += 0.1) trip(t, 500);
    CHECK(s.ready(), "ready after 100 trips");
    // The Apple TV restarts. Eight readings in a row off the line are what gives it away.
    int n = 0;
    while (s.resets == 0 && n < 50) { trip(t, -300); t += 0.1; n++; }
    CHECK(s.resets == 1 && !s.ready(), "ready with one reading of the new clock (%d trips)", n);
    for (int i = 0; i < 18; i++, t += 0.1) trip(t, -300);
    CHECK(!s.ready(), "ready too soon");
    trip(t, -300);
    CHECK(s.ready(), "20 fresh readings are enough");
    CHECK(std::fabs(s.toServer(t) - (t - 300)) < 1e-6, "%.6f", s.toServer(t) - t);
}

static void testSoundBreaks() {
    FilmAudio f;
    std::vector<int16_t> a(4800 * 3, 1000), b(4800 * 3, 2000);
    f.add(1, 10.0, a.data(), 4800);
    f.add(1, 10.1, a.data(), 4800);
    // Two samples late: rounding, so it joins, unless it says it doesn't follow on.
    f.add(1, 10.2 + 2 / kRate, a.data(), 4800);
    CHECK(f.has(480000, 480000 + 3 * 4800), "joined");
    // The same place again after a break: the new sound counts, what was before it stays.
    f.breakAt(10.15);
    f.add(1, 10.15, b.data(), 4800);
    CHECK(f.has(480000, 480000 + 7200 + 4800) && !f.has(480000, 480000 + 7200 + 4801), "old sound past the break is gone");
    CHECK(f.get(0, 480000 + 7199) < 0.05f && f.get(0, 480000 + 7200) > 0.05f, "old before, new after");
}

struct Case { const char* name; void (*go)(bool); };

static void expectMeasured(const char* name, const Setup& c, const std::vector<Act>& acts, double withinMs, const char* verdict, int minRows, bool trace) {
    auto o = run(c, acts, trace);
    double mean, worst = worstRow(o, mean);
    int good = 0;
    for (auto& r : o.state.rows) good += r.ok;
    CHECK(worst <= withinMs, "%s: worst %.2f ms, mean %.2f", name, worst, mean);
    CHECK(good >= minRows, "%s: %d good rows", name, good);
    CHECK(o.state.verdict.word == verdict, "%s: verdict %s: %s", name, o.state.verdict.word.c_str(), o.state.verdict.text.c_str());
    printf("    %d good rows, worst %.2f ms, trip off by %.2f ms, verdict %s\n", good, worst,
           o.state.tripMs - (c.outLatency + c.micLatency) * 1000, o.state.verdict.word.c_str());
}

static const Case kCases[] = {
    {"steady", [](bool t) { Setup c; expectMeasured("steady", c, kEvening, 3, "steady", 6, t); }},
    {"drifting clocks", [](bool t) {
         Setup c; c.hostPpm = 100; c.outPpm = -60; c.micPpm = 75; c.seconds = 260;
         expectMeasured("drifting clocks", c, kEvening, 3, "steady", 6, t); }},
    {"slow apple tv clock", [](bool t) {
         Setup c; c.hostPpm = -80; c.outPpm = 40; c.micPpm = -90; c.seconds = 260; c.seed = 4;
         expectMeasured("slow clock", c, kEvening, 3, "steady", 6, t); }},
    {"bad wifi", [](bool t) {
         Setup c; c.jitter = 0.012; c.stallEvery = 7; c.stall = 0.35; c.callbackLate = 0.004; c.hostPpm = 50; c.seconds = 260; c.seed = 5;
         expectMeasured("bad wifi", c, kEvening, 5, "steady", 5, t); }},
    {"echo and noise", [](bool t) {
         Setup c; c.echo = 0.9; c.noise = 0.03; c.seconds = 260; c.seed = 6;
         expectMeasured("echo and noise", c, kEvening, 4, "steady", 4, t); }},
    {"40 ms jump on a skip", [](bool t) {
         Setup c; c.seconds = 300;
         expectMeasured("jump", c, {{60, Act::Seek, 100}, {60.4, Act::ArcTo, 0.220}, {110, Act::Pause}, {114, Act::Play}, {150, Act::Seek, 200},
                                    {150.4, Act::ArcTo, 0.180}, {200, Act::NewFilm}}, 3, "events", 6, t); }},
    {"arc drifting by itself", [](bool t) {
         Setup c; c.seconds = 330;
         std::vector<Act> a;
         for (int i = 0; i < 300; i++) a.push_back({20.0 + i, Act::ArcTo, 0.150 + 0.0001 * i});
         auto o = run(c, a, t);
         CHECK(o.state.verdict.word == "drifts", "%s", o.state.verdict.text.c_str()); }},
    {"long delay", [](bool t) { Setup c; c.arc = 0.640; c.seconds = 200; expectMeasured("long", c, kEvening, 3, "steady", 6, t); }},
    {"tiny delay", [](bool t) { Setup c; c.arc = 0.012; c.seconds = 200; expectMeasured("tiny", c, kEvening, 3, "steady", 6, t); }},
    {"mild echo, noisy room", [](bool t) {
         Setup c; c.echo = 0.6; c.noise = 0.02; c.seconds = 260; c.seed = 7;
         expectMeasured("mild echo", c, kEvening, 4, "steady", 6, t); }},
    {"repeating beat", [](bool t) {
         // Half-second loop: several lags fit equally well. Right or nothing.
         Setup c; c.loop = true; c.seconds = 120;
         auto o = run(c, {}, t);
         for (auto& r : o.state.rows) CHECK(!r.ok || std::fabs(r.delayMs - 200) < 5, "wrong: %.1f ms, confidence %d", r.delayMs, r.confidence); }},
    {"arc silent", [](bool t) {
         // The mic hears a room that isn't playing this film: no number may come out.
         Setup c; c.arc = 3.0; c.noise = 0.05; c.seconds = 200;
         auto o = run(c, {}, t);
         for (auto& r : o.state.rows) CHECK(!r.ok, "made up %.1f ms, confidence %d", r.delayMs, r.confidence);
         CHECK(!o.state.rows.empty(), "should say it couldn't hear"); }},
    {"noise only", [](bool t) {
         for (unsigned s = 1; s <= 6; s++) {
             Setup c; c.arc = 5.0 + s; c.noise = 0.02 * s; c.seconds = 120; c.seed = 100 + s;
             auto o = run(c, {}, t);
             for (auto& r : o.state.rows) CHECK(!r.ok, "seed %u made up %.1f ms, confidence %d", s, r.delayMs, r.confidence);
         } }},
    {"rears in time", [](bool t) {
         Setup c; c.listen = true; c.hostPpm = 100; c.outPpm = -50; c.micPpm = 30; c.seconds = 260;
         auto o = run(c, kEvening, t);
         printf("    rears: median %.2f ms, 99%% within %.2f ms, on %.0f%% of the last minute, %ld jumps\n", percentile(o.errors, .5), percentile(o.errors, .99), 100 * o.audible, o.jumps);
         CHECK(o.errors.size() > 1000, "%zu", o.errors.size());
         CHECK(percentile(o.errors, 0.99) < 5, "%.2f", percentile(o.errors, 0.99));
         CHECK(o.audible > 0.5, "%.2f", o.audible); }},
    {"rears follow a 40 ms jump", [](bool t) {
         Setup c; c.listen = true; c.hostPpm = 60; c.seconds = 200;
         auto o = run(c, {{60, Act::Seek, 100}, {60.4, Act::ArcTo, 0.220}, {120, Act::Seek, 200}, {120.4, Act::ArcTo, 0.180}}, t);
         printf("    rears: median %.2f ms, 99%% within %.2f ms\n", percentile(o.errors, .5), percentile(o.errors, .99));
         CHECK(percentile(o.errors, 0.98) < 5, "%.2f", percentile(o.errors, 0.98)); }},
    {"rears on bad wifi", [](bool t) {
         Setup c; c.listen = true; c.jitter = 0.012; c.stallEvery = 7; c.stall = 0.35; c.hostPpm = 60; c.outPpm = -60; c.callbackLate = 0.004; c.seconds = 260; c.dropAudioAt = 80; c.seed = 9;
         auto o = run(c, kEvening, t);
         printf("    rears: median %.2f ms, 99%% within %.2f ms\n", percentile(o.errors, .5), percentile(o.errors, .99));
         CHECK(percentile(o.errors, 0.99) < 8, "%.2f", percentile(o.errors, 0.99)); }},
    {"stop and nothing after it", [](bool t) {
         Setup c; c.listen = true; c.seconds = 60;
         auto o = run(c, {{40.8, Act::Stop}}, t);
         CHECK(o.loudest(35, 40.8) > 0.02f, "the rears were on before it: %.3f", o.loudest(35, 40.8));
         // The message takes a few ms, the fade 5 more.
         CHECK(o.loudest(40.85, 60) == 0, "still playing after Stop: %.3f", o.loudest(40.85, 60)); }},
    {"a track without rears", [](bool t) {
         // Seconds of the old track's sound are held, more is still on its way, and
         // the clock readings carry on. None of it may play.
         Setup c; c.listen = true; c.seconds = 110; c.jitter = 0.012;
         auto o = run(c, {{40, Act::OtherTrack}, {75, Act::AtmosTrack}}, t);
         CHECK(o.loudest(35, 40) > 0.02f, "the rears were on before it: %.3f", o.loudest(35, 40));
         CHECK(o.loudest(40.2, 76) == 0, "old track still playing: %.3f", o.loudest(40.2, 76));
         CHECK(o.loudest(95, 110) > 0.02f, "back on an Atmos track: %.3f", o.loudest(95, 110));
         bool row = false;
         for (auto& r : o.state.rows) row |= r.ok && r.event == "audio track";
         CHECK(row, "not measured again after the track change"); }},
    {"apple tv clock replaced", [](bool t) {
         for (double jump : {-5000.0, 5000.0}) {
             Setup c; c.listen = true; c.seconds = 100;
             auto o = run(c, {{40, Act::ClockJump, jump}}, t);
             CHECK(o.unsyncedFor > 1.5, "synced again after %.1f s", o.unsyncedFor);
             // Silent from finding out until it has measured again.
             CHECK(o.loudest(41, 49) == 0, "playing on a clock it doesn't know: %.3f", o.loudest(41, 49));
             CHECK(o.loudest(70, 100) > 0.02f, "never came back: %.3f", o.loudest(70, 100));
             CHECK(o.errors.size() > 1000, "%zu", o.errors.size());
             std::vector<double> end(o.errors.end() - std::min<long>(2000, long(o.errors.size())), o.errors.end());
             CHECK(percentile(end, 0.99) < 5, "%.2f", percentile(end, 0.99));
         } }},
    {"no stale delay after a failed measurement", [](bool t) {
         // The skip moves the Arc 40 ms and nothing can be heard for over a minute.
         // Rears at the old delay would be 40 ms off, for good.
         Setup c; c.listen = true; c.seconds = 180;
         auto o = run(c, {{50, Act::Seek, 100}, {50.4, Act::ArcTo, 9}, {130, Act::ArcTo, 0.220}}, t);
         CHECK(o.loudest(40, 50) > 0.02f, "the rears were on before it: %.3f", o.loudest(40, 50));
         CHECK(o.loudest(50.1, 130) == 0, "playing on a delay nobody could check: %.3f", o.loudest(50.1, 130));
         int failed = 0;
         for (auto& r : o.state.rows) failed += !r.ok;
         CHECK(failed == 1, "%d failed rows", failed);
         CHECK(o.loudest(150, 180) > 0.02f, "never tried again: %.3f", o.loudest(150, 180));
         CHECK(o.worstAfter(130) < 5, "%.2f ms off", o.worstAfter(130)); }},
    {"listen while a measurement is owed", [](bool t) {
         // Stopped, then a skip that moves the Arc, then Listen.
         Setup c; c.seconds = 90;
         auto o = run(c, {{30, Act::Halt}, {35, Act::Seek, 100}, {35.4, Act::ArcTo, 0.220}, {50, Act::Listen}}, t);
         CHECK(o.loudest(50, 57) == 0, "played at once: %.3f", o.loudest(50, 57));
         CHECK(o.loudest(70, 90) > 0.02f, "never came on: %.3f", o.loudest(70, 90));
         CHECK(o.worstAfter(0) < 5, "%.2f ms off", o.worstAfter(0));
         // Measuring failed after a skip, then Listen.
         c.seconds = 150;
         o = run(c, {{30, Act::Seek, 100}, {30.4, Act::ArcTo, 9}, {90, Act::Listen}, {110, Act::ArcTo, 0.220}}, t);
         CHECK(o.loudest(90, 110) == 0, "played after a failure: %.3f", o.loudest(90, 110));
         CHECK(o.loudest(130, 150) > 0.02f, "never came on: %.3f", o.loudest(130, 150));
         CHECK(o.worstAfter(0) < 5, "%.2f ms off", o.worstAfter(0));
         // Nothing happened since the last one: no need to wait.
         c.seconds = 60;
         o = run(c, {{30, Act::Halt}, {40, Act::Listen}}, t);
         CHECK(o.loudest(40, 42) > 0.02f, "waited for nothing: %.3f", o.loudest(40, 42)); }},
    {"connection lost", [](bool t) {
         // Same film when it comes back, but the Arc moved meanwhile.
         Setup c; c.listen = true; c.seconds = 110;
         auto o = run(c, {{40, Act::Disconnect, 8}, {43, Act::ArcTo, 0.220}}, t);
         CHECK(o.loudest(35, 40) > 0.02f, "the rears were on before it: %.3f", o.loudest(35, 40));
         CHECK(o.loudest(40.1, 55) == 0, "back at the old delay: %.3f", o.loudest(40.1, 55));
         CHECK(o.loudest(80, 110) > 0.02f, "never came back: %.3f", o.loudest(80, 110));
         CHECK(o.worstAfter(41) < 5, "%.2f ms off", o.worstAfter(41)); }},
    {"chirps while a measurement is owed", [](bool t) {
         Setup c; c.listen = true; c.seconds = 110;
         auto o = run(c, {{40, Act::Pause}, {42, Act::Chirps}, {44, Act::Play}, {44, Act::ArcTo, 0.220}}, t);
         CHECK(o.loudest(48, 52) == 0, "the event during the chirps was forgotten: %.3f", o.loudest(48, 52));
         CHECK(o.loudest(80, 110) > 0.02f, "never came back: %.3f", o.loudest(80, 110));
         CHECK(o.worstAfter(44.5) < 5, "%.2f ms off", o.worstAfter(44.5)); }},
    {"the laptop's own path moves", [](bool t) {
         // The mic gets 30 ms later. The Arc hasn't moved, and the table mustn't say so.
         Setup c; c.stamps = true; c.seconds = 200;
         std::vector<Act> acts = {{40, Act::Pause}, {42, Act::Play}, {60, Act::MicLate, 0.030}, {75, Act::Seek, 100}, {120, Act::Chirps}, {140, Act::Seek, 200}, {165, Act::Pause}, {168, Act::Play}};
         auto o = run(c, acts, t);
         int moved = 0, after = 0;
         for (auto& r : o.state.rows) {
             moved += r.rejected;
             after += counts(r, o.state.rows);
             if (r.at + 9.5 > 66 && r.at + 9.5 < 120) CHECK(!counts(r, o.state.rows), "counts at %.0f s", r.at + 9.5);
         }
         CHECK(moved >= 1 && after >= 3, "%d moved, %d after the chirps", moved, after);
         CHECK(o.state.verdict.word == "steady", "%s", o.state.verdict.text.c_str());
         CHECK(o.state.verdict.text.find("Not counted") != std::string::npos, "%s", o.state.verdict.text.c_str());
         // With the rears on: off until the chirps and the Arc are both done again.
         c.listen = true;
         o = run(c, acts, t);
         CHECK(o.loudest(66, 119) == 0, "playing with the laptop's delay unknown: %.3f", o.loudest(66, 119));
         CHECK(o.loudest(180, 200) > 0.02f, "never came back: %.3f", o.loudest(180, 200));
         CHECK(o.worstAfter(66) < 5, "%.2f ms off", o.worstAfter(66)); }},
    {"another mic", [](bool t) {
         Setup c; c.listen = true; c.seconds = 110;
         auto o = run(c, {{40, Act::NewMic}, {40, Act::MicLate, 0.030}, {50, Act::Chirps}}, t);
         CHECK(o.loudest(40.1, 49) == 0, "playing unchecked: %.3f", o.loudest(40.1, 49));
         CHECK(o.loudest(80, 110) > 0.02f, "never came back: %.3f", o.loudest(80, 110));
         CHECK(o.worstAfter(41) < 5, "%.2f ms off", o.worstAfter(41)); }},
    {"phone check", [](bool t) {
         Setup c; c.listen = true; c.seconds = 95;
         auto o = run(c, {{30, Act::Phone}}, t);
         CHECK(!o.state.phoneFailed && !o.state.phoneCheck && o.state.phoneNote.find("finished") != std::string::npos, "whole minute: %s", o.state.phoneNote.c_str());
         c.seconds = 88;
         o = run(c, {{30, Act::Phone}}, t);
         CHECK(o.state.phoneCheck && o.state.phoneNote.find("finished") == std::string::npos, "done after 58 s: %s", o.state.phoneNote.c_str());
         // Before the rears play there is nothing to check.
         c.seconds = 30; c.listen = false;
         o = run(c, {{25, Act::Phone}}, t);
         CHECK(!o.state.phoneCheck && o.state.phoneNote.empty(), "started with the rears off: %s", o.state.phoneNote.c_str());
         c.listen = true; c.seconds = 95;
         struct Break { const char* name; std::vector<Act> acts; const char* says; double drop = 1e9, glitch = 1e9; };
         const Break breaks[] = {
             {"Stop", {{60, Act::Halt}}, "Stop was pressed"},
             {"film stopped", {{60, Act::Stop}}, "the film was stopped"},
             {"pause", {{60, Act::Pause}, {61, Act::Play}}, "paused"},
             {"skip", {{60, Act::Seek, 200}}, "skipped"},
             {"new film", {{60, Act::NewFilm}}, "the film"},
             {"disconnect", {{60, Act::Disconnect, 1}}, "connection"},
             {"no Atmos", {{60, Act::OtherTrack}}, "audio track"},
             {"clock replaced", {{60, Act::ClockJump, 5000}}, "the film was skipped"},
             {"slider", {{60, Act::Trim, 10}}, "slider"},
             {"mute", {{60, Act::Mute, 1}, {61, Act::Mute, 0}}, "muted"},
             {"chirps", {{60, Act::Chirps}}, "chirps"},
             {"mic", {{60, Act::NewMic}}, "mic"},
             {"sound missing", {}, "sound was missing", 50},
             {"laptop skips", {}, "sound skipped", 1e9, 60},
             {"last second", {{89, Act::Pause}}, "paused"},
         };
         for (auto& b : breaks) {
             auto acts = b.acts;
             acts.insert(acts.begin(), {30, Act::Phone});
             c.dropAudioAt = b.drop; c.glitchAt = b.glitch;
             o = run(c, acts, t);
             CHECK(o.state.phoneFailed && !o.state.phoneCheck && o.state.phoneNote.find(b.says) != std::string::npos, "%s: %s", b.name, o.state.phoneNote.c_str());
         } }},
    {"chirps that never work", [](bool t) {
         // The mic can't hear the laptop's own speakers, echo cancelling for one. How late
         // the Arc is can still be written down, every time, marked as not counted.
         Setup c; c.rearsInMic = 0; c.seconds = 200;
         auto o = run(c, {{40, Act::Pause}, {43, Act::Play}, {70, Act::Seek, 150}, {150, Act::Listen}}, t);
         CHECK(!o.state.haveTrip && o.state.chirpsFailed, "trip %d", o.state.haveTrip);
         int checks = 0, others = 0;
         for (auto& r : o.state.rows) {
             CHECK(r.ok && r.rejected && std::fabs(r.delayMs - 200) < 3, "%s %.1f ms, ok %d", r.event.c_str(), r.delayMs, r.ok);
             (r.event == "check" ? checks : others)++;
         }
         CHECK(others == 3 && checks >= 1, "%d events, %d checks", others, checks);
         CHECK(o.state.rows[0].event == "start" && o.state.rows[1].event == "pause" && o.state.rows[2].event == "skip", "%s, %s, %s",
               o.state.rows[0].event.c_str(), o.state.rows[1].event.c_str(), o.state.rows[2].event.c_str());
         CHECK(o.state.verdict.word == "waiting", "%s", o.state.verdict.text.c_str());
         CHECK(o.state.mode == Mode::Measuring && o.loudest(9, 200) == 0, "rears that can't be lined up: %.3f", o.loudest(9, 200)); }},
    {"chirps that come out unsteady", [](bool t) {
         // The mic's delay moves 8 ms halfway through the first four. Again, by itself.
         Setup c; c.seconds = 25;
         auto o = run(c, {{5.6, Act::MicLate, 0.008}}, t);
         CHECK(o.state.haveTrip && !o.state.chirpsFailed && std::fabs(o.state.tripMs - 73) < 1, "trip %.1f ms: %s", o.state.tripMs, o.state.message.c_str());
         // It never holds still: that's what is wrong, not the volume.
         std::vector<Act> acts;
         for (int i = 0; i < 30; i++) acts.push_back({4.6 + 0.7 * i, Act::MicLate, i % 2 ? 0 : 0.008});
         o = run(c, acts, t);
         CHECK(!o.state.haveTrip && o.state.chirpsFailed && o.state.message.find("wasn't steady") != std::string::npos, "%s", o.state.message.c_str()); }},
    {"how the chirps went isn't hidden", [](bool t) {
         // Played again with the film paused, as the page asks: both things have to be said.
         Setup c; c.seconds = 50;
         auto o = run(c, {{40, Act::Pause}, {42, Act::Chirps}}, t);
         CHECK(o.state.chirpNews && o.state.message.find("Speaker check done") != std::string::npos && o.state.holdup.find("Paused") != std::string::npos,
               "%s / %s", o.state.message.c_str(), o.state.holdup.c_str());
         c.seconds = 75;
         o = run(c, {{40, Act::Pause}, {42, Act::Chirps}, {50, Act::Play}}, t);
         CHECK(!o.state.chirpNews && o.state.message.find("Measured") != std::string::npos, "%s", o.state.message.c_str()); }},
    {"the player's clock wobbles", [](bool t) {
         // A little is no reason to give up: it evens out over seven seconds.
         Setup c; c.wobble = 0.0008; c.seconds = 200;
         expectMeasured("wobble", c, kEvening, 3, "steady", 6, t);
         // This much is. No number may come out, and the page has to say what it waits for.
         c.wobble = 0.004; c.seconds = 90;
         auto o = run(c, {}, t);
         for (auto& r : o.state.rows) CHECK(!r.ok, "%.1f ms", r.delayMs);
         CHECK(o.state.holdup.find("more seconds") != std::string::npos, "says: %s", o.state.holdup.c_str());
         CHECK(!o.state.details.empty() && o.state.details[0].find(" 0 jumps") == std::string::npos, "%s", o.state.details.empty() ? "" : o.state.details[0].c_str()); }},
    {"the film's sound stops coming", [](bool t) {
         Setup c; c.seconds = 120;
         auto o = run(c, {{40, Act::SoundGone}, {41, Act::Seek, 200}}, t);
         auto& last = o.state.rows.back();
         CHECK(!last.ok && last.note.find("film's sound") != std::string::npos, "blamed on: %s", last.note.c_str()); }},
    {"a paused film says so", [](bool t) {
         Setup c; c.seconds = 60;
         auto o = run(c, {{40, Act::Pause}}, t);
         CHECK(o.state.holdup.find("Paused") != std::string::npos, "%s", o.state.holdup.c_str());
         c.seconds = 44.5;
         o = run(c, {{40, Act::Pause}, {42, Act::Play}}, t);
         CHECK(o.state.holdup.find("7 more seconds") != std::string::npos, "%s", o.state.holdup.c_str());
         c.seconds = 60;
         o = run(c, {{40, Act::Pause}, {42, Act::Play}}, t);
         CHECK(o.state.holdup.empty(), "%s", o.state.holdup.c_str()); }},
    {"phone check, late interruptions", [](bool t) {
         // 60 ms gone from the output just before the end, or around the turn from late
         // to early. The clock takes two seconds to be sure of one, so the check mustn't
         // be called finished before it could have been.
         for (bool stamps : {false, true})
             for (double at : {88.0, 89.0, 89.6, 89.9, 59.8, 60.0, 60.2}) {
                 Setup c; c.listen = true; c.stamps = stamps; c.seconds = 100; c.glitchAt = at;
                 auto o = run(c, {{30, Act::Phone}}, t);
                 CHECK(o.state.phoneFailed && !o.state.phoneCheck, "%.1f s in, stamps %d: %s", at - 30, stamps, o.state.phoneNote.c_str());
             }
         // Whole again with stamps, and not called finished while the end is still being checked.
         Setup c; c.listen = true; c.stamps = true; c.seconds = 95;
         auto o = run(c, {{30, Act::Phone}}, t);
         CHECK(o.state.phoneNote.find("finished") != std::string::npos, "%s", o.state.phoneNote.c_str());
         c.seconds = 92;
         o = run(c, {{30, Act::Phone}}, t);
         CHECK(o.state.phoneCheck && o.state.phoneNote.find("Keep recording") != std::string::npos, "%s", o.state.phoneNote.c_str()); }},
    {"mic stops, old sound is no measurement", [](bool t) {
         // Codex's case. Twenty seconds of old sound are still held and still match the film.
         Setup c; c.listen = true; c.seconds = 120;
         std::vector<Act> acts = {{39, Act::MicStop, 1e9}, {40, Act::Pause}, {42, Act::ArcTo, 0.220}, {42, Act::Play}};
         auto o = run(c, acts, t);
         CHECK(o.loudest(35, 39) > 0.02f, "the rears were on before it: %.3f", o.loudest(35, 39));
         CHECK(o.loudest(40.2, 120) == 0, "playing on old sound: %.3f", o.loudest(40.2, 120));
         for (auto& r : o.state.rows) CHECK(!r.ok || r.at + 9.5 < 39, "measured %.1f ms at %.0f s", r.delayMs, r.at + 9.5);
         CHECK(!o.state.rows.back().ok && o.state.rows.back().note.find("mic stopped") != std::string::npos, "%s", o.state.rows.back().note.c_str());
         // Back after half a minute. Without stamps its delay may have changed: chirps first.
         acts[0].value = 31;
         acts.push_back({90, Act::Chirps});
         c.seconds = 130;
         o = run(c, acts, t);
         CHECK(o.loudest(40.2, 90) + o.loudest(93.4, 101) == 0, "playing before the chirps and a new measurement: %.3f", o.loudest(40.2, 90));
         CHECK(o.loudest(115, 130) > 0.02f, "never came back: %.3f", o.loudest(115, 130));
         CHECK(o.worstAfter(41) < 5, "%.2f ms off", o.worstAfter(41));
         // With stamps that say it is as it was, a whole new recording is enough.
         acts.pop_back();
         c.stamps = true;
         o = run(c, acts, t);
         CHECK(o.loudest(40.2, 76.9) == 0, "playing without seven seconds of new sound: %.3f", o.loudest(40.2, 76.9)); }},
    {"a rejected measurement leaves the rears alone", [](bool t) {
         // 60 ms of recording lost, no stamps to say what that did to its delay, then a skip.
         Setup c; c.listen = true; c.seconds = 150;
         auto o = run(c, {{40, Act::MicStop, 0.06}, {50, Act::Seek, 100}, {50.4, Act::ArcTo, 0.220}, {100, Act::Chirps}}, t);
         CHECK(o.loudest(43, 100) + o.loudest(103.4, 111) == 0, "set by a measurement that doesn't count: %.3f", o.loudest(43, 100));
         int rejected = 0;
         for (auto& r : o.state.rows) rejected += r.rejected;
         CHECK(rejected == 1, "%d rejected rows", rejected);
         CHECK(o.loudest(130, 150) > 0.02f, "never came back: %.3f", o.loudest(130, 150));
         CHECK(o.worstAfter(43) < 5, "%.2f ms off", o.worstAfter(43)); }},
    {"stamps stop coming", [](bool t) {
         // The last ones said nothing had moved. Then the mic gets 30 ms later.
         Setup c; c.listen = true; c.stamps = true; c.seconds = 150;
         auto o = run(c, {{40, Act::StampsStop}, {42, Act::MicLate, 0.030}, {43, Act::Seek, 100}, {100, Act::Chirps}}, t);
         CHECK(o.loudest(43.2, 100) + o.loudest(103.4, 111) == 0, "taken for no movement: %.3f", o.loudest(43.2, 100));
         CHECK(o.loudest(130, 150) > 0.02f, "never came back: %.3f", o.loudest(130, 150));
         CHECK(o.worstAfter(0) < 5, "%.2f ms off", o.worstAfter(0)); }},
    {"new chirps want a new measurement", [](bool t) {
         // No stamps, so nobody sees the mic get 30 ms later. The chirps then do.
         Setup c; c.listen = true; c.seconds = 100;
         auto o = run(c, {{40, Act::MicLate, 0.030}, {45, Act::Chirps}}, t);
         CHECK(o.loudest(49.5, 55) == 0, "the new trip with the old delay: %.3f", o.loudest(49.5, 55));
         CHECK(o.loudest(80, 100) > 0.02f, "never came back: %.3f", o.loudest(80, 100));
         CHECK(o.worstAfter(41) < 5, "%.2f ms off", o.worstAfter(41));
         CHECK(!counts(o.state.rows[0], o.state.rows), "a row from before is set beside new ones"); }},
    {"the laptop's own path moves for a moment", [](bool t) {
         Setup c; c.listen = true; c.stamps = true; c.seconds = 70;
         std::vector<Act> acts = {{40, Act::MicLate, 0.030}, {42, Act::MicLate, 0}};
         auto o = run(c, acts, t);
         CHECK(o.loudest(30, 40) > 0.02f, "on before it: %.3f", o.loudest(30, 40));
         CHECK(o.loudest(40.6, 41.9) == 0, "still on %.3f", o.loudest(40.6, 41.9));
         CHECK(o.loudest(43, 45) > 0.02f && !o.state.pathBroken, "not back by itself: %.3f", o.loudest(43, 45));
         acts.push_back({30, Act::Phone});
         std::rotate(acts.begin(), acts.end() - 1, acts.end());
         o = run(c, acts, t);
         CHECK(o.state.phoneFailed, "%s", o.state.phoneNote.c_str()); }},
    {"things change while an answer is worked out", [](bool t) {
         // A measurement, with the chirps started meanwhile.
         Setup c; c.listen = true; c.seconds = 60;
         int times = 0;
         c.meanwhile = [&](Engine& e, double T, uint32_t) { if (T > 45 && times++ == 0) { e.calibrate(5000 + T); } };
         auto o = run(c, {{45, Act::Pause}, {46, Act::Play}}, t);
         CHECK(times > 1, "hook ran %d times", times);
         CHECK(o.state.rows.size() == 1, "%zu rows: one was taken from before the chirps", o.state.rows.size());
         // The first chirps, with Stop pressed meanwhile: nothing may come of them.
         times = 0; c.seconds = 9; c.listen = false;
         c.meanwhile = [&](Engine& e, double, uint32_t) { times++; e.stop(); };
         o = run(c, {}, t);
         CHECK(times == 1 && !o.state.haveTrip && o.state.mode == Mode::Idle, "%d, trip %d, mode %d", times, o.state.haveTrip, int(o.state.mode));
         // Chirps begun again meanwhile: still calibrating, on the new ones.
         times = 0;
         c.meanwhile = [&](Engine& e, double T, uint32_t) { if (times++ == 0) { CHECK(e.state(5000 + T).mode == Mode::Calibrating, "already accepted"); e.calibrate(5000 + T); } };
         c.seconds = 8.5;
         o = run(c, {}, t);
         CHECK(!o.state.haveTrip && o.state.mode == Mode::Calibrating, "took the old chirps");
         // The mic is swapped meanwhile.
         times = 0; c.seconds = 8.5;
         c.meanwhile = [&](Engine& e, double, uint32_t) { if (times++ == 0) e.micRestarted(); };
         o = run(c, {}, t);
         CHECK(!o.state.haveTrip, "a trip through the old mic"); }},
    {"late replies from an old connection", [](bool) {
         Engine e;
         auto pong = [](double t, double offset) { return wire::PongBody{0, uint64_t(t * 1e9), uint64_t((t + offset + .001) * 1e9), uint64_t((t + offset + .001) * 1e9)}; };
         uint32_t old = e.onConnected(100);
         for (int i = 0; i < 40; i++) e.onPong(old, pong(100 + i * .1, 500), 100.002 + i * .1);
         CHECK(e.synced(), "in sync");
         e.onDisconnected(old, 105);
         for (int i = 0; i < 40; i++) e.onPong(old, pong(105 + i * .1, 500), 105.002 + i * .1);
         CHECK(!e.synced(), "set by a connection that is gone");
         uint32_t fresh = e.onConnected(110);
         for (int i = 0; i < 40; i++) e.onPong(old, pong(110 + i * .1, 500), 110.002 + i * .1);
         CHECK(!e.synced(), "the old connection set the new one's clock");
         for (int i = 0; i < 40; i++) e.onPong(fresh, pong(114 + i * .1, 900), 114.002 + i * .1);
         e.onDisconnected(old, 119);
         CHECK(e.synced(), "the old connection ended the new one"); }},
    {"following switched off", [](bool t) {
         Setup c; c.listen = true; c.seconds = 80;
         auto o = run(c, {{35, Act::Follow, 0}, {40, Act::Seek, 100}, {40.4, Act::ArcTo, 0.220}}, t);
         CHECK(std::fabs(o.state.playedMs - 200) < 3 && std::fabs(o.state.delayMs - 240) < 3 && !o.state.follow, "played %.0f, latest %.0f", o.state.playedMs, o.state.delayMs);
         o = run(c, {{35, Act::Follow, 0}, {40, Act::Seek, 100}, {40.4, Act::ArcTo, 0.220}, {60, Act::Follow, 1}}, t);
         CHECK(o.state.playedMs == o.state.delayMs && o.worstAfter(61) < 5, "played %.0f, latest %.0f, %.1f off", o.state.playedMs, o.state.delayMs, o.worstAfter(61)); }},
    {"laptop sound skips", [](bool t) {
         Setup c; c.listen = true; c.seconds = 160; c.glitchAt = 60;
         auto o = run(c, {}, t);
         std::vector<double> end(o.errors.end() - std::min<long>(4000, long(o.errors.size())), o.errors.end());
         printf("    rears at the end: 99%% within %.2f ms, hiccups %d\n", percentile(end, .99), o.state.hiccups);
         CHECK(percentile(end, 0.99) < 5, "%.2f", percentile(end, 0.99)); }},
    {"buffering and a clock fix", [](bool t) {
         Setup c; c.seconds = 220;
         auto o = run(c, {{50, Act::Stall, 2.0}, {100, Act::Seek, 120}, {103, Act::Axis, 42}}, t);
         // The report has to show the engine's correction beside the delay it caused.
         bool seen = false;
         for (auto& r : o.state.rows) seen |= r.ok && std::fabs(r.axisMs - 42) < 1;
         CHECK(seen, "no row carries the axis");
         bool told = false;
         for (auto& r : o.state.rows) told |= r.note.find("own clock") != std::string::npos;
         CHECK(told, "the change isn't put down to Glass"); }},
    {"skip into a silent scene", [](bool t) {
         // The Arc goes quiet with the skip and comes back 40 ms later in time.
         // That is a change on a skip, not a drift.
         Setup c; c.seconds = 260;
         auto o = run(c, {{60, Act::Seek, 100}, {60.4, Act::ArcTo, 9}, {130, Act::ArcTo, 0.220}, {200, Act::Pause}, {203, Act::Play}}, t);
         CHECK(o.state.verdict.word == "events", "%s", o.state.verdict.text.c_str()); }},
};

// ---- Verdict words ----------------------------------------------------------

// The phone check's gaps: each second its own, late ones then early ones, and no two pairs
// of them alike, so that the pattern a little off in time or gap never fits.
static void testPattern() {
    for (int half = 0; half < 2; half++) {
        std::vector<double> gaps;
        for (int k = 0; k < kPhoneEach; k++) gaps.push_back(phoneGap(half * kPhoneEach + k));
        for (double g : gaps) CHECK(half ? g < -0.084 && g > -0.136 : g > 0.084 && g < 0.136, "%.4f", g);
        for (int shift = 1; shift < kPhoneEach; shift++)
            for (int a = 0; a + shift < kPhoneEach; a++)
                for (int b = 0; b < a; b++)
                    CHECK(std::fabs((gaps[size_t(a + shift)] - gaps[size_t(a)]) - (gaps[size_t(b + shift)] - gaps[size_t(b)])) > 1e-6, "%d and %d, %d later", a, b, shift);
    }
}

static void testVerdict() {
    auto row = [](const char* ev, double d) { Row r{}; r.event = ev; r.ok = true; r.delayMs = d; return r; };
    CHECK(judge({}).word == "waiting", " ");
    CHECK(judge({row("start", 180), row("pause", 183), row("skip", 178), row("new film", 181)}).word == "steady", " ");
    CHECK(judge({row("start", 180), row("check", 181), row("skip", 221), row("check", 220), row("pause", 221)}).word == "events", " ");
    CHECK(judge({row("start", 180), row("check", 186), row("check", 193), row("check", 201)}).word == "drifts", " ");
    // Each within 10 ms of the middle one, but 20 ms from end to end: not steady.
    auto wide = judge({row("start", 190), row("pause", 200), row("skip", 210)});
    CHECK(wide.word == "unsteady", "%s", wide.word.c_str());
    CHECK(wide.text.find("Lowest 190, highest 210, so a range of 20 ms") != std::string::npos && wide.text.find("furthest is 10 ms") != std::string::npos, "%s", wide.text.c_str());
    CHECK(judge({row("start", 190), row("pause", 200), row("skip", 195)}).word == "steady", "a range of 10 is still steady");
    // What was measured with the laptop's own delay moved doesn't count, and what
    // came before the chirps that put it right can't be compared with what came after.
    Row off = row("skip", 230), later = row("start", 260);
    off.rejected = true;
    CHECK(judge({row("start", 180), off, row("pause", 183), row("check", 181)}).word == "steady", "a moved path counted");
    later.path = 1;
    CHECK(judge({row("start", 180), row("pause", 183), row("check", 181), later}).word == "waiting", "compared across new chirps");
    // The skip's own row doesn't count, so the check after it speaks for the skip.
    CHECK(judge({row("start", 180), off, row("check", 221), row("check", 220)}).word == "events", "a skip taken for a drift");
    // Many small steps on events only.
    CHECK(judge({row("start", 180), row("pause", 188), row("pause", 196), row("pause", 204)}).word == "unsteady", " ");
    Row bad = row("skip", 900);
    bad.ok = false;
    CHECK(judge({row("start", 180), bad, row("pause", 183), row("skip", 178)}).word == "steady", "a rejected row doesn't count");
}

int main(int argc, char** argv) {
    std::string only = argc > 1 ? argv[1] : "";
    // tests --phone FILE ERROR_MS: a phone recording of the phone check in HOW-TO.txt, with
    // the rears that far off (+ late), as 48 kHz floats. For phone_check.py.
    if (only == "--phone" && argc > 3) {
        std::vector<float> rec;
        double off = atof(argv[3]);
        Setup c;
        c.listen = true; c.seconds = 120; c.phone = &rec; c.noise = 0.01; c.echo = 0.6; c.hostPpm = 40; c.outPpm = -30;
        c.rearsInMic = 0.6;  // about as loud as the Arc, as HOW-TO.txt asks
        c.arc = argc > 4 ? atof(argv[4]) : c.arc;
        run(c, {{12, Act::Seek, 160}, {25, Act::Trim, off}, {38, Act::Phone}});  // to a busy scene, as it asks too
        FILE* f = fopen(argv[2], "wb");
        if (!f) return 1;
        fwrite(rec.data() + size_t(25 * kRate), 4, rec.size() - size_t(25 * kRate), f);
        fclose(f);
        return 0;
    }
    if (only.empty()) { testWire(); testVerdict(); testPattern(); testClockSyncStartsOver(); testSoundBreaks(); }
    for (auto& c : kCases) {
        if (!only.empty() && std::string(c.name).find(only) == std::string::npos) continue;
        printf("%s\n", c.name);
        c.go(!only.empty());
    }
    printf(failures ? "%d FAILED\n" : "all passed\n", failures);
    return failures ? 1 : 0;
}
