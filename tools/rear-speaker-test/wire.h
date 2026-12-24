// The messages between Glass and this program. The Glass half is
// Packages/GlassCore/Sources/GlassCore/RearSpeakerWire.swift; both sides' tests
// check the same bytes. Little-endian, like every machine this runs on.
#pragma once
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace wire {

using Bytes = std::vector<uint8_t>;

constexpr uint8_t kVersion = 1;
constexpr size_t kHeader = 12;
constexpr uint32_t kMaxBody = 1 << 20;
constexpr uint16_t kPorts[] = {8777, 8778, 8779};

enum Type : uint8_t { Hello = 1, Welcome, Ping, Pong, Audio, Timeline, Event };
enum Role : uint8_t { StreamRole = 0, ClockRole = 1 };
enum Answer : uint8_t { Accepted = 0, WrongCode = 1, TryLater = 2 };
enum Kind : uint8_t {
    FilmOpened = 1, Played, Paused, SeekStarted, SeekLanded, RateChanged, Stopped,
    AudioStatus, BufferingStarted, BufferingEnded, AudioDropped, AudioUntimed, AudioUnlabelled
};

struct Message {
    uint8_t type = 0;
    Bytes body;
};

template <class T> void put(Bytes& out, T v) {
    uint8_t raw[sizeof(T)];
    memcpy(raw, &v, sizeof(T));
    out.insert(out.end(), raw, raw + sizeof(T));
}

template <class T> T get(const Bytes& in, size_t at) {
    T v{};
    if (at + sizeof(T) <= in.size()) memcpy(&v, in.data() + at, sizeof(T));
    return v;
}

inline Bytes frame(uint8_t type, const Bytes& body) {
    Bytes out{'G', 'R', 'S', 'T', kVersion, type, 0, 0};
    put<uint32_t>(out, uint32_t(body.size()));
    out.insert(out.end(), body.begin(), body.end());
    return out;
}

inline Bytes hello(Role role, const std::string& code) {
    Bytes b{uint8_t(role)};
    b.insert(b.end(), code.begin(), code.end());
    return frame(Hello, b);
}

inline Bytes ping(uint32_t seq, uint64_t nanos) {
    Bytes b;
    put(b, seq);
    put(b, nanos);
    return frame(Ping, b);
}

struct PongBody { uint32_t seq; uint64_t client, received, sent; };
struct AudioBody { uint32_t item; double source; bool discontinuity; int channels; std::vector<int16_t> samples; };
struct TimelineBody { uint32_t item; double host, source, rate, axis; };
struct EventBody { uint32_t item; uint8_t kind; double host, value; };

inline bool parse(const Message& m, PongBody& p) {
    if (m.type != Pong || m.body.size() != 28) return false;
    p = {get<uint32_t>(m.body, 0), get<uint64_t>(m.body, 4), get<uint64_t>(m.body, 12), get<uint64_t>(m.body, 20)};
    return true;
}

inline bool parse(const Message& m, AudioBody& a) {
    if (m.type != Audio || m.body.size() < 20) return false;
    uint64_t frames = get<uint32_t>(m.body, 4);
    a.item = get<uint32_t>(m.body, 0);
    a.channels = m.body[8];
    a.discontinuity = m.body[9] & 1;
    a.source = get<double>(m.body, 12);
    if (a.channels != 3 || !(a.source > -1e7 && a.source < 1e7) || m.body.size() != 20 + frames * a.channels * 2) return false;
    a.samples.resize(size_t(frames) * a.channels);
    if (!a.samples.empty()) memcpy(a.samples.data(), m.body.data() + 20, a.samples.size() * 2);
    return true;
}

inline bool parse(const Message& m, TimelineBody& t) {
    if (m.type != Timeline || m.body.size() != 36) return false;
    t = {get<uint32_t>(m.body, 0), double(get<uint64_t>(m.body, 4)) * 1e-9, get<double>(m.body, 12), get<double>(m.body, 20),
         get<double>(m.body, 28)};
    return t.source > -1e7 && t.source < 1e7 && t.rate > -10 && t.rate < 10 && t.axis > -1e7 && t.axis < 1e7;
}

inline bool parse(const Message& m, EventBody& e) {
    if (m.type != Event || m.body.size() != 24) return false;
    e = {get<uint32_t>(m.body, 0), m.body[4], double(get<uint64_t>(m.body, 8)) * 1e-9, get<double>(m.body, 16)};
    return true;
}

// Cuts a byte stream into messages; `bad` once the stream can't be trusted.
class Reader {
public:
    bool bad = false;

    void append(const uint8_t* data, size_t n) { buf_.insert(buf_.end(), data, data + n); }

    bool next(Message& m) {
        if (bad || buf_.size() - at_ < kHeader) return compact();
        const uint8_t* h = buf_.data() + at_;
        uint32_t len;
        memcpy(&len, h + 8, 4);
        if (memcmp(h, "GRST", 4) != 0 || h[4] != kVersion || len > kMaxBody) {
            bad = true;
            return false;
        }
        if (buf_.size() - at_ < kHeader + len) return compact();
        m.type = h[5];
        m.body.assign(h + kHeader, h + kHeader + len);
        at_ += kHeader + len;
        return true;
    }

private:
    Bytes buf_;
    size_t at_ = 0;

    bool compact() {
        if (at_ > 0) {
            buf_.erase(buf_.begin(), buf_.begin() + long(at_));
            at_ = 0;
        }
        return false;
    }
};

}  // namespace wire
