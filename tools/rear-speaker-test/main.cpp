// Glass rear speaker test, the laptop half. Connects to Glass on the Apple TV,
// plays the two rear channels through the laptop, and measures how late the
// soundbar is with the laptop's microphone. The page is served to this laptop
// only (127.0.0.1).
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <audioclient.h>
#include <shellapi.h>
#include <timeapi.h>
using Socket = SOCKET;
#define closeSocket closesocket
#else
#include <arpa/inet.h>
#include <cerrno>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
using Socket = int;
#define INVALID_SOCKET (-1)
#define closeSocket close
#endif

#include <chrono>
#include <cstdio>
#include <ctime>
#include <random>
#include <thread>

#define MA_NO_DECODING
#define MA_NO_ENCODING
#define MA_NO_GENERATION
#define MA_NO_ENGINE
#define MA_NO_NODE_GRAPH
#define MA_NO_RESOURCE_MANAGER
#define MINIAUDIO_IMPLEMENTATION
#include "miniaudio.h"

#include "engine.h"
#include "page.h"

static const char kVersionText[] = "4";

static double nowSeconds() {
#ifdef _WIN32
    static const double period = [] { LARGE_INTEGER f; QueryPerformanceFrequency(&f); return 1.0 / double(f.QuadPart); }();
    LARGE_INTEGER c;
    QueryPerformanceCounter(&c);
    return double(c.QuadPart) * period;
#else
    timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return double(t.tv_sec) + double(t.tv_nsec) * 1e-9;
#endif
}

static void nap(int millis) { std::this_thread::sleep_for(std::chrono::milliseconds(millis)); }

static Engine engine;

// ---- Sockets ---------------------------------------------------------------

static bool sendAll(Socket s, const void* data, size_t n) {
    const char* p = static_cast<const char*>(data);
    while (n > 0) {
#ifdef MSG_NOSIGNAL
        auto k = send(s, p, n, MSG_NOSIGNAL);
#else
        auto k = send(s, p, int(n), 0);
#endif
        if (k <= 0) return false;
        p += k;
        n -= size_t(k);
    }
    return true;
}

static long receive(Socket s, void* into, size_t n) { return long(recv(s, static_cast<char*>(into), int(n), 0)); }

static void setBlocking(Socket s, bool blocking) {
#ifdef _WIN32
    u_long mode = blocking ? 0 : 1;
    ioctlsocket(s, FIONBIO, &mode);
#else
    int f = fcntl(s, F_GETFL, 0);
    fcntl(s, F_SETFL, blocking ? f & ~O_NONBLOCK : f | O_NONBLOCK);
#endif
}

static void setTimeout(Socket s, int millis) {
#ifdef _WIN32
    DWORD t = DWORD(millis);
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&t), sizeof t);
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, reinterpret_cast<const char*>(&t), sizeof t);
#else
    timeval t{millis / 1000, (millis % 1000) * 1000};
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof t);
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &t, sizeof t);
#endif
}

// Something to read, or an end to find out about, within that time. A receive that
// times out would do as well, but Windows doesn't promise the connection survives one.
static bool readable(Socket s, int millis) {
    fd_set r;
    FD_ZERO(&r);
    FD_SET(s, &r);
    timeval t{millis / 1000, (millis % 1000) * 1000};
    return select(int(s) + 1, &r, nullptr, nullptr, &t) != 0;
}

// Gives up early when `go` turns false.
static Socket dial(const std::string& ip, uint16_t port, int millis, const std::function<bool()>& go) {
    sockaddr_in a{};
    a.sin_family = AF_INET;
    a.sin_port = htons(port);
    if (inet_pton(AF_INET, ip.c_str(), &a.sin_addr) != 1) return INVALID_SOCKET;
    Socket s = socket(AF_INET, SOCK_STREAM, 0);
    if (s == INVALID_SOCKET) return s;
    setBlocking(s, false);
    (void)!connect(s, reinterpret_cast<sockaddr*>(&a), sizeof a);
    int err = 1;
    for (int waited = 0; waited < millis && go(); waited += 100) {
        fd_set w, e;
        FD_ZERO(&w);
        FD_SET(s, &w);
        FD_ZERO(&e);
        FD_SET(s, &e);
        timeval t{0, 100000};
        if (select(int(s) + 1, nullptr, &w, &e, &t) <= 0) continue;
        socklen_t len = sizeof err;
        if (FD_ISSET(s, &w)) getsockopt(s, SOL_SOCKET, SO_ERROR, reinterpret_cast<char*>(&err), &len);
        break;
    }
    if (err != 0) {
        closeSocket(s);
        return INVALID_SOCKET;
    }
    setBlocking(s, true);
    int one = 1;
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&one), sizeof one);
    return s;
}

// A socket one thread waits on and another may have to wake it from.
class Waking {
public:
    // Whoever opened it still closes it, after taking it back out with clear().
    bool hold(Socket s) {
        std::lock_guard<std::mutex> l(mu_);
        if (woken_) return false;
        s_ = s;
        return true;
    }
    void clear() { std::lock_guard<std::mutex> l(mu_); s_ = INVALID_SOCKET; }
    // Every wait on it ends now, and none starts again.
    void wake() {
        std::lock_guard<std::mutex> l(mu_);
        woken_ = true;
#ifdef _WIN32
        if (s_ != INVALID_SOCKET) shutdown(s_, SD_BOTH);
#else
        if (s_ != INVALID_SOCKET) shutdown(s_, SHUT_RDWR);
#endif
    }
    void ready() { std::lock_guard<std::mutex> l(mu_); woken_ = false; }

private:
    std::mutex mu_;
    Socket s_ = INVALID_SOCKET;
    bool woken_ = false;
};

// ---- The Apple TV ------------------------------------------------------------

class Link {
public:
    enum class Phase { Off, Dialing, Up, Lost, WrongCode, TryLater, NotFound };

    void start(const std::string& address, const std::string& code) {
        std::lock_guard<std::mutex> l(mu_);
        halt();
        ip_ = address;
        port_ = 0;
        auto colon = address.find(':');
        if (colon != std::string::npos) {
            ip_ = address.substr(0, colon);
            port_ = uint16_t(atoi(address.c_str() + colon + 1));
        }
        code_ = code;
        wanted_ = true;
        stream_.ready();
        phase_ = Phase::Dialing;
        thread_ = std::thread([this] { work(); });
    }

    void stop() {
        std::lock_guard<std::mutex> l(mu_);
        halt();
        phase_ = Phase::Off;
    }

    Phase phase() const { return phase_; }
    bool wanted() const { return wanted_; }

private:
    std::mutex mu_;
    std::thread thread_;
    std::string ip_, code_;
    uint16_t port_ = 0;
    std::atomic<bool> wanted_{false};
    std::atomic<Phase> phase_{Phase::Off};
    Waking stream_, clock_;

    void halt() {
        wanted_ = false;
        stream_.wake();
        clock_.wake();
        if (thread_.joinable()) thread_.join();
    }

    // The server's answer, or -1 when nobody of ours is there.
    int greet(Socket s, wire::Role role, wire::Reader& r) {
        setTimeout(s, 3000);
        auto h = wire::hello(role, code_);
        if (!sendAll(s, h.data(), h.size())) return -1;
        wire::Message m;
        uint8_t buf[256];
        while (!r.next(m)) {
            if (r.bad) return -1;
            long n = receive(s, buf, sizeof buf);
            if (n <= 0) return -1;
            r.append(buf, size_t(n));
        }
        return m.type == wire::Welcome && !m.body.empty() ? m.body[0] : -1;
    }

    void work() {
        bool wasUp = false;
        while (wanted_) {
            std::vector<uint16_t> ports;
            if (port_) ports.push_back(port_);
            else ports.assign(std::begin(wire::kPorts), std::end(wire::kPorts));
            int answer = -1;
            for (uint16_t p : ports) {
                if (!wanted_) return;
                Socket s = dial(ip_, p, 2000, [this] { return bool(wanted_); });
                if (s == INVALID_SOCKET) continue;
                if (!stream_.hold(s)) { closeSocket(s); return; }
                wire::Reader r;
                answer = greet(s, wire::StreamRole, r);
                if (answer == wire::Accepted) {
                    session(s, r, p);
                    wasUp = true;
                }
                stream_.clear();
                closeSocket(s);
                if (answer >= 0) break;
            }
            if (answer == wire::WrongCode || answer == wire::TryLater) {
                phase_ = answer == wire::WrongCode ? Phase::WrongCode : Phase::TryLater;
                wanted_ = false;
                return;
            }
            if (!wanted_) return;
            phase_ = wasUp ? Phase::Lost : Phase::NotFound;
            for (int i = 0; i < 15 && wanted_; i++) nap(100);
        }
    }

    void session(Socket s, wire::Reader& r, uint16_t port) {
        std::atomic<bool> up{true};
        const uint32_t link = engine.onConnected(nowSeconds());
        clock_.ready();
        if (!wanted_) clock_.wake();
        std::thread clock([&] { pings(port, link, up); });
        phase_ = Phase::Up;
        std::vector<uint8_t> buf(1 << 16);
        while (wanted_ && up) {
            wire::Message m;
            while (r.next(m)) {
                double now = nowSeconds();
                wire::AudioBody a;
                wire::TimelineBody t;
                wire::EventBody e;
                if (wire::parse(m, a)) engine.onAudio(link, a, now);
                else if (wire::parse(m, t)) engine.onTimeline(link, t, now);
                else if (wire::parse(m, e)) engine.onEvent(link, e, now);
            }
            if (r.bad) break;
            // Between films Glass says nothing, so silence isn't a loss. The clock
            // connection, always busy, is what notices one.
            if (!readable(s, 500)) continue;
            long n = receive(s, buf.data(), buf.size());
            if (n <= 0) break;
            r.append(buf.data(), size_t(n));
        }
        // The engine first: the rears stop now, not when the other thread is done.
        up = false;
        engine.onDisconnected(link, nowSeconds());
        phase_ = Phase::Lost;
        clock_.wake();
        clock.join();
    }

    // Its own connection, so the sound can't hold a ping up.
    void pings(uint16_t port, uint32_t link, std::atomic<bool>& up) {
#ifdef _WIN32
        SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_TIME_CRITICAL);
#endif
        Socket s = dial(ip_, port, 2000, [&] { return up && wanted_; });
        wire::Reader r;
        if (s != INVALID_SOCKET && clock_.hold(s) && greet(s, wire::ClockRole, r) == wire::Accepted) {
            uint32_t seq = 0;
            while (up && wanted_ && roundTrip(s, r, link, ++seq)) nap(seq < 60 ? 20 : 100);
        }
        clock_.clear();
        if (s != INVALID_SOCKET) closeSocket(s);
        // The other side of it: this one noticed first, so don't wait for the sound's.
        if (up.exchange(false)) engine.onDisconnected(link, nowSeconds());
    }

    bool roundTrip(Socket s, wire::Reader& r, uint32_t link, uint32_t seq) {
        auto p = wire::ping(seq, uint64_t(nowSeconds() * 1e9));
        if (!sendAll(s, p.data(), p.size())) return false;
        uint8_t buf[256];
        for (;;) {
            long n = receive(s, buf, sizeof buf);
            double now = nowSeconds();
            if (n <= 0) return false;
            r.append(buf, size_t(n));
            wire::Message m;
            wire::PongBody b;
            while (r.next(m)) {
                if (!wire::parse(m, b) || b.seq != seq) continue;
                engine.onPong(link, b, now);
                return true;
            }
            if (r.bad) return false;
        }
    }
};

static Link link_;

// ---- The sound card ------------------------------------------------------------

// Goes up each time the speakers are opened. Speakers that were pulled out don't
// always say that they stopped, so this is how their clock is known to be old.
static std::atomic<int> speakersOpened{0};

#ifdef _WIN32
// Which frame the speakers are at, from Windows. Asked for, used and released on
// the sound thread, as WASAPI wants.
static IAudioClock* speakerClock = nullptr;
static int speakerClockOf = 0;

static Stamp speakerStamp(ma_device* d) {
    static const IID clockID = {0xCD63314F, 0x3FBA, 0x4A1B, {0x81, 0x2C, 0xEF, 0x96, 0x35, 0x87, 0x28, 0xE7}};
    int opened = speakersOpened;
    if (speakerClockOf != opened && d->pContext->backend == ma_backend_wasapi && d->wasapi.pAudioClientPlayback) {
        speakerClockOf = opened;
        speakerClock = nullptr;  // one still here lost its thread without a word, and no other may release it
        auto client = static_cast<IAudioClient*>(d->wasapi.pAudioClientPlayback);
        if (FAILED(client->GetService(clockID, reinterpret_cast<void**>(&speakerClock)))) speakerClock = nullptr;
    }
    UINT64 position = 0, when = 0, perSecond = 0;
    if (!speakerClock || FAILED(speakerClock->GetFrequency(&perSecond)) || perSecond == 0 || speakerClock->GetPosition(&position, &when) != S_OK || position == 0)
        return {};
    return {double(position) / double(perSecond) * kRate, double(when) * 1e-7};
}

static Stamp micStamp(ma_device* d) {
    if (d->pContext->backend != ma_backend_wasapi || ma_glass_stamp_time == 0 || d->capture.internalSampleRate == 0) return {};
    return {double(ma_glass_stamp_frame) / d->capture.internalSampleRate * kRate, double(ma_glass_stamp_time) * 1e-7};
}

static void onChange(const ma_device_notification* n) {
    if (n->type != ma_device_notification_type_stopped || n->pDevice->type != ma_device_type_playback) return;
    if (speakerClock) speakerClock->Release();
    speakerClock = nullptr;
    speakerClockOf = 0;
}
#else
static Stamp speakerStamp(ma_device*) { return {}; }
static Stamp micStamp(ma_device*) { return {}; }
static void onChange(const ma_device_notification*) {}
#endif

static void onPlay(ma_device* d, void* out, const void*, ma_uint32 frames) {
    double now = nowSeconds();
    engine.render(static_cast<float*>(out), int(frames), now, speakerStamp(d));
}
static void onRecord(ma_device* d, void*, const void* in, ma_uint32 frames) {
    double now = nowSeconds();
    engine.capture(static_cast<const float*>(in), int(frames), now, micStamp(d));
}

class Sound {
public:
    std::mutex mu;
    std::vector<std::string> outs, ins;
    int out = -1, in = -1;
    std::string outError, inError;

    void begin() {
        std::lock_guard<std::mutex> l(mu);
        if (ma_context_init(nullptr, 0, nullptr, &ctx_) != MA_SUCCESS) {
            outError = "Sound isn't available on this laptop.";
            return;
        }
        ready_ = true;
        list();
        openOut();
        openIn();
    }

    // Open, but nothing heard from it for two seconds.
    bool outDead(double now) const { return playing_ && now - std::max(outOpened_, engine.outHeard()) > 2; }
    bool inDead(double now) const { return recording_ && now - std::max(inOpened_, engine.micHeard()) > 2; }

    // Keeps what is in use if it is still there and working, else opens it again or
    // takes the default.
    void refresh() {
        std::lock_guard<std::mutex> l(mu);
        if (!ready_) return;
        double now = nowSeconds();
        std::string o = out >= 0 ? outs[size_t(out)] : "", i = in >= 0 ? ins[size_t(in)] : "";
        list();
        int no = find(outs, o), ni = find(ins, i);
        if (no >= 0) out = no;
        if (no < 0 || !playing_ || outDead(now)) openOut();
        if (ni >= 0) in = ni;
        if (ni < 0 || !recording_ || inDead(now)) openIn();
    }

    void chooseOut(int n) {
        std::lock_guard<std::mutex> l(mu);
        if (n < 0 || n >= int(outs.size()) || n == out) return;
        out = n;
        openOut();
    }

    void chooseIn(int n) {
        std::lock_guard<std::mutex> l(mu);
        if (n < 0 || n >= int(ins.size()) || n == in) return;
        in = n;
        openIn();
    }

    // What the report says about the mic's processing.
    static std::string micProcessing() {
#ifdef MA_GLASS_RAW_CAPTURE
        return ma_glass_raw_capture == 1 ? "bypassed" : ma_glass_raw_capture == 0 ? "not known" : "could not be bypassed";
#else
        return "not changed";
#endif
    }

private:
    ma_context ctx_{};
    ma_device play_{}, rec_{};
    std::vector<ma_device_id> outIDs_, inIDs_;
    bool ready_ = false, playing_ = false, recording_ = false;
    double outOpened_ = 0, inOpened_ = 0;

    static int find(const std::vector<std::string>& v, const std::string& n) {
        for (size_t i = 0; i < v.size(); i++)
            if (!n.empty() && v[i] == n) return int(i);
        return -1;
    }

    static int gather(ma_device_info* from, ma_uint32 count, std::vector<std::string>& names, std::vector<ma_device_id>& ids) {
        int chosen = count ? 0 : -1;
        names.clear();
        ids.clear();
        for (ma_uint32 k = 0; k < count; k++) {
            names.push_back(from[k].name);
            ids.push_back(from[k].id);
            if (from[k].isDefault) chosen = int(k);
        }
        return chosen;
    }

    void list() {
        ma_device_info *po = nullptr, *pi = nullptr;
        ma_uint32 no = 0, ni = 0;
        if (ma_context_get_devices(&ctx_, &po, &no, &pi, &ni) != MA_SUCCESS) no = ni = 0;
        out = gather(po, no, outs, outIDs_);
        in = gather(pi, ni, ins, inIDs_);
    }

    static ma_device_config common(ma_device_type t) {
        auto c = ma_device_config_init(t);
        c.sampleRate = 48000;
        c.periodSizeInMilliseconds = 10;
        c.periods = 4;
        c.performanceProfile = ma_performance_profile_conservative;
        c.wasapi.noHardwareOffloading = MA_TRUE;  // one fixed path, one fixed delay
        return c;
    }

    bool open(ma_device_config& c, ma_device& d) {
        if (ma_device_init(&ctx_, &c, &d) != MA_SUCCESS) return false;
        if (ma_device_start(&d) == MA_SUCCESS) return true;
        ma_device_uninit(&d);
        return false;
    }

    void openOut() {
        if (playing_) ma_device_uninit(&play_);
        playing_ = false;
        engine.outputRestarted();
        if (out < 0) {
            outError = "No speakers found. Plug them in and press Find new devices.";
            return;
        }
        auto c = common(ma_device_type_playback);
        c.playback.pDeviceID = &outIDs_[size_t(out)];
        c.playback.format = ma_format_f32;
        c.playback.channels = 2;
        c.dataCallback = onPlay;
        c.notificationCallback = onChange;
        speakersOpened++;
        playing_ = open(c, play_);
        outOpened_ = nowSeconds();
        outError = playing_ ? "" : "Those speakers wouldn't open. Another program may be using them.";
    }

    void openIn() {
        if (recording_) ma_device_uninit(&rec_);
        recording_ = false;
        engine.micRestarted();
        if (in < 0) {
            inError = "No microphone found.";
            return;
        }
        auto c = common(ma_device_type_capture);
        c.capture.pDeviceID = &inIDs_[size_t(in)];
        c.capture.format = ma_format_f32;
        c.capture.channels = 1;
        c.dataCallback = onRecord;
        recording_ = open(c, rec_);
#ifdef MA_GLASS_RAW_CAPTURE
        if (!recording_) {
            // A driver can agree to raw sound and then not open with it. Processed
            // sound is worse, but not as bad as none; the report says which it was.
            ma_glass_want_raw = 0;
            recording_ = open(c, rec_);
            ma_glass_want_raw = 1;
        }
#endif
        inOpened_ = nowSeconds();
        inError = recording_ ? "" : "The microphone wouldn't open. In Windows Settings, Privacy & security, Microphone, let desktop apps use it.";
    }
};

static Sound sound;

// ---- Words -----------------------------------------------------------------------

static bool wireless(std::string n) {
    for (auto& c : n) c = char(tolower(uint8_t(c)));
    for (const char* w : {"bluetooth", "airpods", "buds", "hands-free", "handsfree", "wireless"})
        if (n.find(w) != std::string::npos) return true;
    return false;
}

// "Josiah's AirPods" says whose they are; the report shouldn't.
static std::string anonymous(const std::string& n) {
    return n.find("'s ") != std::string::npos || n.find("\xE2\x80\x99s ") != std::string::npos ? "(a device with a person's name)" : n;
}

static std::string quote(const std::string& s) {
    std::string o = "\"";
    char b[8];
    for (char ch : s) {
        uint8_t c = uint8_t(ch);
        if (c == '"' || c == '\\') {
            o += '\\';
            o += ch;
        } else if (c < 0x20) {
            snprintf(b, sizeof b, "\\u%04x", c);
            o += b;
        } else o += ch;
    }
    return o + "\"";
}

static std::string clockText(double s) {
    char b[32];
    int t = int(std::max(0.0, s));
    snprintf(b, sizeof b, "%d:%02d", t / 60, t % 60);
    return b;
}

static std::string num(double v, int places = 1) {
    char b[64];
    if (!std::isfinite(v)) v = 0;
    snprintf(b, sizeof b, "%.*f", places, v);
    return b;
}

static std::string flag(bool b) { return b ? "true" : "false"; }

static std::string stateJson() {
    auto s = engine.state(nowSeconds());
    auto phase = link_.phase();
    bool up = phase == Link::Phase::Up, bad = false;
    std::string big, msg = s.message, sub, alert;
    switch (phase) {
    case Link::Phase::Off:
        big = "Not connected";
        if (!s.haveTrip && s.mode == Mode::Idle && s.message.empty()) msg = "Start with step 1.";
        break;
    case Link::Phase::Dialing: big = "Connecting"; msg = "Looking for the Apple TV."; break;
    case Link::Phase::Lost: big = "Connection lost"; msg = "Trying again. Is Glass 2.0 still open on the TV?"; bad = true; break;
    case Link::Phase::WrongCode: big = "Wrong code"; msg = "Check the six digits in Glass 2.0 and connect again."; bad = true; break;
    case Link::Phase::TryLater: big = "Locked for a minute"; msg = "Too many wrong codes. Wait a minute, then connect again."; bad = true; break;
    case Link::Phase::NotFound:
        big = "No answer";
        msg = "Is Glass 2.0 open on the TV with the test switched on, and is the laptop on the same network (not a guest one)? If a VPN is on, turn it off and try again: some block devices at home.";
        bad = true;
        break;
    case Link::Phase::Up:
        big = s.haveDelay ? num(s.delayMs, 0) + " ms" : "Connected";
        if (!s.chirpNews) msg.clear();
        else if (!msg.empty()) msg += " ";
        if (!s.holdup.empty()) msg += (s.mode == Mode::Listening ? "The rears stay off until the Arc has been measured. " : "") + s.holdup;
        else if (s.mode == Mode::Listening && s.waiting && !s.failing) msg += "Measuring the Arc before the rears play. They stay off until that works.";
        else msg = s.message;
        if (msg.empty()) msg = s.haveTrip ? "Play a film and start measuring (step 3)." : "Next: the speaker and mic check (step 2).";
        break;
    }
    if (s.mode == Mode::Calibrating) { big = "Chirping"; msg = s.message; bad = false; }
    if (up) {
        if (s.needsAtmos) alert = "Glass isn't playing TrueHD Atmos right now. Play a film whose badge says TrueHD Atmos. DD+ Atmos won't work for this test.";
        else if (s.unlabelled) alert = "This film's sound came without channel labels, so Glass can't tell which are the rears. Try another film.";
        else if (s.stalled) alert = "Nothing is playing on the Apple TV.";
        else if (!s.playing && s.holdup.empty()) alert = "Nothing is playing on the Apple TV, or it is paused.";
        if (s.haveDelay) {
            sub = "How long after the Apple TV's clock the laptop hears the Arc.";
            if (s.haveTrip && !s.follow && std::fabs(s.playedMs - s.delayMs) >= 1)
                sub += " Following is off, so the rears are lined up with an earlier " + num(s.playedMs, 0) + " ms, not with this.";
            else if (s.waiting) sub += " This is the last measurement, and a new one is due.";
            else if (s.haveTrip) sub += " The rears are sent " + num(s.rearMs, 0) + " ms after it to match.";
        }
    }
    bool blue;
    std::string outs, ins;
    int out, in;
    {
        std::lock_guard<std::mutex> l(sound.mu);
        for (auto& n : sound.outs) outs += (outs.empty() ? "" : ",") + quote(n);
        for (auto& n : sound.ins) ins += (ins.empty() ? "" : ",") + quote(n);
        out = sound.out;
        in = sound.in;
        blue = (out >= 0 && wireless(sound.outs[size_t(out)])) || (in >= 0 && wireless(sound.ins[size_t(in)]));
        if (blue && alert.empty()) alert = "That looks like a Bluetooth device. It adds its own changing delay, so use a cable.";
        if (s.recheckSpeakers) alert = "The speakers or mic changed. Play the test chirps again.";
        if (s.skippedSinceCheck && s.mode == Mode::Listening && alert.empty())
            alert = "The laptop's sound skipped since the chirps. If the rears sound off, close other programs and play the chirps again.";
        if (s.pathBroken && !s.recheckSpeakers)
            alert = "The rears are off and new measurements don't count: " + s.pathWhy + ". Close other programs, pause the film, then play the test chirps again.";
        else if (s.pathSuspect && s.haveTrip && s.mode == Mode::Listening) alert = "The laptop's own sound delay just moved. The rears are off for a moment to see if it comes back.";
        double now = nowSeconds();
        if (sound.outDead(now)) alert = "The speakers have stopped taking sound. Press Find new devices, then play the test chirps again.";
        if (sound.inDead(now)) alert = "The microphone has stopped sending sound, so nothing can be measured. Press Find new devices, then play the test chirps again.";
        else if (s.micSilent) alert = "The microphone is completely silent. Check the laptop's mic mute key and Windows Settings, Privacy & security, Microphone.";
        if (!sound.outError.empty()) alert = sound.outError;
        if (!sound.inError.empty()) alert = sound.inError;
    }
    static const char* modes[] = {"idle", "calibrating", "measuring", "listening"};
    std::string rows;
    for (auto& r : s.rows)
        rows += (rows.empty() ? "" : ",") + std::string("{\"at\":") + quote(clockText(r.at)) + ",\"event\":" + quote(r.event) + ",\"ok\":" + flag(r.ok) + ",\"counts\":" + flag(counts(r, s.rows)) +
                ",\"delay\":" + num(r.delayMs) + ",\"change\":" + (r.hasChange ? num(r.changeMs) : "null") + ",\"sure\":" + std::to_string(r.confidence) +
                ",\"note\":" + quote(r.note) + "}";
    return "{\"big\":" + quote(big) + ",\"message\":" + quote(msg) + ",\"bad\":" + flag(bad) + ",\"sub\":" + quote(sub) + ",\"alert\":" + quote(alert) +
           ",\"wanted\":" + flag(link_.wanted()) + ",\"connected\":" + flag(up) + ",\"mode\":" + quote(modes[int(s.mode)]) + ",\"trip\":" + flag(s.haveTrip) + ",\"chirpsFailed\":" + flag(s.chirpsFailed) +
           ",\"phone\":" + flag(s.phoneCheck) + ",\"phoneNote\":" + quote(s.phoneNote) + ",\"phoneBad\":" + flag(s.phoneFailed) + ",\"muted\":" + flag(s.muted) + ",\"follow\":" + flag(s.follow) + ",\"playing\":" + (s.haveDelay ? num(s.playedMs, 0) : "null") +
           ",\"latest\":" + (s.haveDelay ? num(s.delayMs, 0) : "null") + ",\"level\":" + num(s.micLevel, 5) + ",\"outs\":[" + outs + "],\"ins\":[" + ins + "],\"out\":" + std::to_string(out) +
           ",\"in\":" + std::to_string(in) + ",\"word\":" + quote(s.verdict.word) + ",\"verdict\":" + quote(s.rows.empty() ? "" : s.verdict.text) +
           ",\"rows\":[" + rows + "]}";
}

static std::string report() {
    auto s = engine.state(nowSeconds());
    char date[40];
    time_t t = time(nullptr);
    tm local{};
#ifdef _WIN32
    localtime_s(&local, &t);
#else
    localtime_r(&t, &local);
#endif
    strftime(date, sizeof date, "%Y-%m-%d %H:%M", &local);
    Spread d = spreadOf(s.rows);
    std::string o = "Glass rear speaker test, laptop program version " + std::string(kVersionText) + "\r\n" + date + "\r\n\r\n";
    o += "DOES THE DELAY HOLD STILL? " + s.verdict.text + "\r\n\r\n";
    o += "ARE THE REARS IN TIME WITH THE ARC? This table can't say: a steady delay can still be matched wrongly. The phone recording answers that. " +
         (s.phoneNote.empty() ? "Phone check: not done." : s.phoneNote) + "\r\n\r\n";
    o += "Measurements that count: " + std::to_string(d.good.size()) + " of " + std::to_string(s.rows.size()) + ". " + d.leftOut() + "\r\n";
    if (d.good.empty()) o += "Arc delay at the laptop's mic: none\r\n";
    else o += "Arc delay at the laptop's mic (includes the mic's own delay): lowest " + num(d.lo) + ", middle " + num(d.mid) + ", highest " + num(d.hi) + " ms. Range " +
              num(d.range()) + " ms, furthest from the middle " + num(d.furthest()) + " ms\r\n";
    o += "Laptop's own speaker-to-mic delay: " + (s.haveTrip ? num(s.tripMs) + " ms" : std::string("not checked")) + "\r\n";
    if (s.haveTrip && s.haveDelay)
        o += "So the rears are sent " + num(s.rearMs) + " ms after the Apple TV's clock (includes " + num(s.trimMs, 0) + " ms set by hand)\r\n";
    o += "Follow each new measurement: " + std::string(s.follow ? "on" : "OFF, so the rears are held at one delay") + ". Latest measured delay: " +
         (s.haveDelay ? num(s.delayMs) + " ms, delay the rears are lined up with: " + num(s.playedMs) + " ms" : std::string("none")) + "\r\n";
    o += "Clock match with the Apple TV: estimated at " + num(s.clockMs, 2) + " ms (half the fastest round trip, not a guaranteed limit), drifting " + num(s.clockPpm, 1) + " parts per million\r\n";
    o += "Atmos layout from Glass: " + std::string(s.atmos == 512 ? "5.1.2" : s.atmos == 714 ? "7.1.4" : "none seen") + "\r\n";
    o += "Sound dropped by the network: " + std::to_string(s.drops) + " pieces. Left out by Glass because the exact time wasn't known: " + std::to_string(s.untimed) + " film segments.\r\nLaptop sound skips: " + std::to_string(s.hiccups) + ". Laptop's own sound path since the chirps: " +
         (!s.pathWhy.empty() ? "NOT VALID, " + s.pathWhy : !s.haveTrip ? std::string("none of them worked") : s.pathKnown ? "moved " + num(s.pathMs) + " ms" : std::string("not known, Windows gives no times for it")) + "\r\n";
    {
        std::lock_guard<std::mutex> l(sound.mu);
        o += "Speakers: " + (sound.out >= 0 ? anonymous(sound.outs[size_t(sound.out)]) : "none") + "\r\n";
        o += "Microphone: " + (sound.in >= 0 ? anonymous(sound.ins[size_t(sound.in)]) : "none") + ", sound processing " + Sound::micProcessing() + "\r\n";
    }
    o += "\r\ntime    after        delay ms   change  sure  Glass clock ms  clock est.  note\r\n";
    for (auto& r : s.rows) {
        char b[200];
        bool in = counts(r, s.rows);
        std::string change = r.ok && r.hasChange ? (r.changeMs >= 0 ? "+" : "") + num(r.changeMs) : "";
        snprintf(b, sizeof b, "%-7s %-12s %8s  %7s  %4s  %14s  %10s  ", clockText(r.at).c_str(), r.event.c_str(), r.ok ? num(r.delayMs).c_str() : "FAILED",
                 change.c_str(), r.ok ? (std::to_string(r.confidence) + "%").c_str() : "", num(r.axisMs).c_str(), num(r.clockMs, 2).c_str());
        o += b + std::string(r.ok && !in ? "NOT COUNTED" : "") + (r.ok && !in && !r.note.empty() ? ": " : "") + r.note + "\r\n";
    }
    o += "\r\nDetails, for working out what went wrong:\r\n";
    for (auto& d : s.details) o += "- " + d + "\r\n";
    o += "\r\n\"check\" is a measurement with nothing happening. \"Glass clock\" is the player's own time correction: a delay that changes together with it "
         "changed inside Glass, not in the Arc. \"Clock est.\" is an estimate of how well the two clocks matched, half the fastest round trip in ms; the real error can be larger.\r\n";
    return o;
}

// ---- The page's server --------------------------------------------------------------

static std::string token;
static uint16_t pagePort = 0;

static void command(const std::string& name, const std::string& value) {
    double now = nowSeconds(), v = atof(value.c_str());
    if (name == "connect") {
        auto bar = value.find('|');
        if (bar != std::string::npos) link_.start(value.substr(0, bar), value.substr(bar + 1));
    } else if (name == "disconnect") link_.stop();
    else if (name == "out") sound.chooseOut(int(v));
    else if (name == "in") sound.chooseIn(int(v));
    else if (name == "refresh") sound.refresh();
    else if (name == "calibrate") engine.calibrate(now);
    else if (name == "measure") engine.startMeasuring(now);
    else if (name == "listen") engine.startListening(now);
    else if (name == "stop") engine.stop();
    else if (name == "phone") engine.startPhoneCheck();
    else if (name == "mute") engine.setMuted(v != 0);
    else if (name == "trim") engine.setTrim(v);
    else if (name == "volume") engine.setVolume(v / 100);
    else if (name == "follow") engine.setFollow(v != 0);
}

static void answer(Socket s) {
    setTimeout(s, 3000);
    std::string in;
    char buf[4096];
    size_t head = std::string::npos, length = 0;
    while (in.size() < 65536) {
        if (head == std::string::npos && (head = in.find("\r\n\r\n")) != std::string::npos) {
            std::string low = in.substr(0, head);
            for (auto& c : low) c = char(tolower(uint8_t(c)));
            auto at = low.find("\r\ncontent-length:");
            if (at != std::string::npos) length = size_t(std::clamp(atoi(low.c_str() + at + 17), 0, 4096));
        }
        if (head != std::string::npos && in.size() >= head + 4 + length) break;
        long n = receive(s, buf, sizeof buf);
        if (n <= 0) return;
        in.append(buf, size_t(n));
    }
    if (head == std::string::npos) return;
    std::string line = in.substr(0, in.find("\r\n")), body = in.substr(head + 4, length);
    // Another web page can aim requests at 127.0.0.1, but it can't know the
    // token, and one that points its own name here fails the Host check.
    bool ours = in.substr(0, head).find("127.0.0.1:" + std::to_string(pagePort)) != std::string::npos && line.find("k=" + token) != std::string::npos;
    std::string type = "text/plain; charset=utf-8", extra, out, status = "200 OK";
    if (!ours) {
        status = "403 Forbidden";
        out = "Open the page from the program's window.";
    } else if (line.rfind("GET /?", 0) == 0) {
        type = "text/html; charset=utf-8";
        out = kPage;
        out.replace(out.find("__TOKEN__"), 9, token);
    } else if (line.rfind("GET /state?", 0) == 0) {
        type = "application/json";
        out = stateJson();
    } else if (line.rfind("GET /report?", 0) == 0) {
        out = report();
        extra = "Content-Disposition: attachment; filename=\"Glass rear speaker report.txt\"\r\n";
    } else if (line.rfind("POST /cmd?", 0) == 0) {
        auto eq = body.find('=');
        if (eq != std::string::npos) command(body.substr(0, eq), body.substr(eq + 1));
        out = "ok";
    } else {
        status = "404 Not Found";
        out = "Nothing here.";
    }
    out = "HTTP/1.1 " + status + "\r\nContent-Type: " + type + "\r\n" + extra +
          "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nContent-Length: " + std::to_string(out.size()) + "\r\nConnection: close\r\n\r\n" + out;
    sendAll(s, out.data(), out.size());
}

int main(int argc, char** argv) {
#ifdef _WIN32
    WSADATA w;
    WSAStartup(MAKEWORD(2, 2), &w);
    timeBeginPeriod(1);
    SetConsoleTitleA("Glass rear speaker test");
    SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED);
#endif
    bool browser = !(argc > 1 && std::string(argv[1]) == "--no-browser");
    printf("Glass rear speaker test\n\nStarting...\n");
    fflush(stdout);

    Socket server = socket(AF_INET, SOCK_STREAM, 0);
    sockaddr_in a{};
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t len = sizeof a;
    if (server == INVALID_SOCKET || bind(server, reinterpret_cast<sockaddr*>(&a), sizeof a) != 0 || listen(server, 16) != 0 ||
        getsockname(server, reinterpret_cast<sockaddr*>(&a), &len) != 0) {
        printf("Couldn't start its page. Close the program and try again.\n");
        fflush(stdout);
        nap(8000);
        return 1;
    }
    pagePort = ntohs(a.sin_port);
    std::random_device rd;
    for (int i = 0; i < 4; i++) {
        char b[12];
        snprintf(b, sizeof b, "%08x", unsigned(rd()));
        token += b;
    }

    sound.begin();
    std::thread([] {
        for (;;) {
            engine.tick(nowSeconds());
            nap(100);
        }
    }).detach();

    std::string url = "http://127.0.0.1:" + std::to_string(pagePort) + "/?k=" + token;
    printf("\nThe test opens in your web browser. If it doesn't, copy this address into it:\n\n%s\n\nLeave this window open. Closing it ends the test.\n", url.c_str());
    fflush(stdout);
#ifdef _WIN32
    if (browser) ShellExecuteA(nullptr, "open", url.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
#else
    (void)browser;
#endif
    for (;;) {
        Socket s = accept(server, nullptr, nullptr);
        if (s == INVALID_SOCKET) {
            nap(50);
            continue;
        }
        std::thread([s] {
            answer(s);
            closeSocket(s);
        }).detach();
    }
}
