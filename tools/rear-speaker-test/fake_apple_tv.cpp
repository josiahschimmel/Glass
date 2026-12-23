// Stands in for Glass on a real network: serves the test's protocol and plays
// the "Arc" out of this computer's sound card a chosen time late.
//   fake-apple-tv CODE DELAY_MS CLOCK_PPM   (then type: play, pause, seek S, film, delay MS, align 0/1)
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include <atomic>
#include <cstdio>
#include <iostream>
#include <mutex>
#include <sstream>
#include <thread>

#define MA_NO_DECODING
#define MA_NO_ENCODING
#define MA_NO_ENGINE
#define MA_NO_NODE_GRAPH
#define MA_NO_RESOURCE_MANAGER
#define MINIAUDIO_IMPLEMENTATION
#include "miniaudio.h"

#include "made_up_film.h"
#include "wire.h"

static double now() {
    timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return double(t.tv_sec) + double(t.tv_nsec) * 1e-9;
}

static double ppm = 0, born = now();
static double host(double t) { return 123456 + (t - born) * (1 + ppm * 1e-6); }

struct Piece { double t, source; bool playing; uint32_t item; };
static std::mutex mu;
static std::vector<Piece> pieces;
static std::atomic<double> delay{0.1};
static std::atomic<int> stream{-1};
static std::atomic<bool> align{false};
static std::atomic<double> tapEnd{0};
static Film films[2] = {Film(11), Film(22)};

static Piece at(double t) { size_t i = pieces.size(); while (i > 1 && pieces[i - 1].t > t) i--; return pieces[i - 1]; }
static double source(const Piece& p, double t) { return p.source + (p.playing ? (t - p.t) * (1 + ppm * 1e-6) : 0); }

static std::mutex sending;
static void out(int s, const wire::Bytes& b) {
    std::lock_guard<std::mutex> l(sending);
    if (s >= 0) (void)!send(s, b.data(), b.size(), MSG_NOSIGNAL);
}
static void event(uint8_t kind, double value = 0, int to = -1) {
    wire::Bytes b;
    uint32_t item;
    { std::lock_guard<std::mutex> l(mu); item = pieces.back().item; }
    wire::put(b, item);
    b.insert(b.end(), {kind, 0, 0, 0});
    wire::put(b, uint64_t(host(now()) * 1e9));
    wire::put(b, value);
    out(to >= 0 ? to : stream.load(), wire::frame(wire::Event, b));
}

static DeviceClock card;
static int64_t played = 0;
static void arc(ma_device*, void* o, const void*, ma_uint32 n) {
    float* f = static_cast<float*>(o);
    card.add(double(played), now());
    std::lock_guard<std::mutex> l(mu);
    double t = card.timeOf(double(played)) - delay;
    auto p = at(t);
    auto& film = films[p.item % 2];
    for (ma_uint32 i = 0; i < n; i++) {
        double s = source(p, t + i / kRate);
        float v = p.playing ? 0.35f * (film.at(film.front, s) + 0.5f * (film.at(film.left, s) - film.at(film.right, s))) : 0;
        f[i * 2] = f[i * 2 + 1] = v;
        // "align": the rear left film channel on the right output only, so a stereo
        // recording holds it twice, once from here and once from the laptop program.
        if (align) { f[i * 2] = 0; f[i * 2 + 1] = p.playing ? 0.8f * film.at(film.left, s) : 0; }
    }
    played += n;
}

static void client(int s, std::string code) {
    int one = 1;
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    wire::Reader r;
    uint8_t buf[512];
    int role = -1;
    for (;;) {
        auto n = recv(s, buf, sizeof buf, 0);
        double got = host(now());
        if (n <= 0) break;
        r.append(buf, size_t(n));
        wire::Message m;
        while (r.next(m)) {
            if (m.type == wire::Hello) {
                bool ok = m.body.size() == 7 && std::string(m.body.begin() + 1, m.body.end()) == code;
                role = ok ? m.body[0] : -1;
                out(s, wire::frame(wire::Welcome, {uint8_t(ok ? 0 : 1)}));
                if (role == wire::StreamRole) {
                    std::lock_guard<std::mutex> l(mu);
                    tapEnd = std::max(0.0, source(pieces.back(), now()) - 1);
                    printf("laptop connected\n");
                }
                // The status goes first: sound before it is thrown away.
                if (ok && role == wire::StreamRole) { event(wire::AudioStatus, 512, s); stream = s; }
            } else if (m.type == wire::Ping && role == wire::ClockRole) {
                wire::Bytes b;
                wire::put(b, wire::get<uint32_t>(m.body, 0));
                wire::put(b, wire::get<uint64_t>(m.body, 4));
                wire::put(b, uint64_t(got * 1e9));
                wire::put(b, uint64_t(host(now()) * 1e9));
                out(s, wire::frame(wire::Pong, b));
            }
        }
        if (r.bad) break;
    }
    int mine = s;
    if (stream.compare_exchange_strong(mine, -1)) printf("laptop left\n");
    close(s);
}

static void sender() {
    for (;; usleep(100000)) {
        int s = stream;
        if (s < 0) continue;
        Piece p;
        double t = now(), src;
        { std::lock_guard<std::mutex> l(mu); p = at(t); src = source(p, t); }
        wire::Bytes b;
        wire::put(b, p.item);
        wire::put(b, uint64_t(host(t) * 1e9));
        wire::put(b, src);
        wire::put(b, p.playing ? 1.0 : 0.0);
        wire::put(b, 0.0);
        out(s, wire::frame(wire::Timeline, b));
        auto& f = films[p.item % 2];
        while (tapEnd < src + 10 && tapEnd < 395) {
            const uint32_t n = 5120;
            wire::Bytes a;
            wire::put(a, p.item);
            wire::put(a, n);
            a.insert(a.end(), {3, 0, 0, 0});
            wire::put(a, tapEnd.load());
            size_t k = size_t(std::llround(tapEnd * kRate));
            for (size_t i = 0; i < n; i++)
                for (auto* ch : {&f.left, &f.right, &f.front}) wire::put(a, int16_t((*ch)[k + i] * 32767));
            out(s, wire::frame(wire::Audio, a));
            tapEnd = double(k + n) / kRate;
        }
    }
}

int main(int argc, char** argv) {
    std::string code = argc > 1 ? argv[1] : "123456";
    delay = (argc > 2 ? atof(argv[2]) : 150) / 1000;
    ppm = argc > 3 ? atof(argv[3]) : 0;
    setvbuf(stdout, nullptr, _IOLBF, 0);
    pieces.push_back({now(), 10, true, 1});
    auto c = ma_device_config_init(ma_device_type_playback);
    c.playback.format = ma_format_f32;
    c.playback.channels = 2;
    c.sampleRate = 48000;
    c.periodSizeInMilliseconds = 10;
    c.dataCallback = arc;
    ma_device d;
    if (ma_device_init(nullptr, &c, &d) != MA_SUCCESS || ma_device_start(&d) != MA_SUCCESS) { printf("no sound card\n"); return 1; }
    int server = socket(AF_INET, SOCK_STREAM, 0), one = 1;
    setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    sockaddr_in a{};
    a.sin_family = AF_INET;
    a.sin_port = htons(wire::kPorts[0]);
    if (bind(server, reinterpret_cast<sockaddr*>(&a), sizeof a) != 0 || listen(server, 8) != 0) { printf("port in use\n"); return 1; }
    std::thread([&] { for (;;) { int s = accept(server, nullptr, nullptr); if (s >= 0) std::thread(client, s, code).detach(); } }).detach();
    std::thread(sender).detach();
    printf("ready, Arc %.0f ms late, clock %+.0f ppm\n", delay * 1000, ppm);
    auto change = [&](double wait, double src, bool playing, bool film) {
        std::lock_guard<std::mutex> l(mu);
        double t = now() + wait;
        auto p = pieces.back();
        pieces.push_back({t, src < 0 ? source(p, t) : src, playing, p.item + (film ? 1 : 0)});
    };
    std::string line;
    while (std::getline(std::cin, line)) {
        std::istringstream in(line);
        std::string what;
        double v = 0;
        in >> what >> v;
        if (what == "pause") { change(0, -1, false, false); event(wire::Paused); }
        if (what == "play") { change(0, -1, true, false); event(wire::Played); }
        if (what == "seek") { event(wire::SeekStarted); change(0, -1, false, false); usleep(400000); tapEnd = std::max(0.0, v - 1); change(0, v, true, false); event(wire::SeekLanded); }
        if (what == "film") { event(wire::Stopped); change(0, 5, false, true); event(wire::FilmOpened); usleep(1500000); tapEnd = 4; change(0, 5, true, false); event(wire::Played); event(wire::AudioStatus, 512); }
        if (what == "delay") delay = v / 1000;
        if (what == "align") align = v != 0;
        if (what == "quit") break;
        printf("did %s\n", line.c_str());
    }
    ma_device_uninit(&d);
}
