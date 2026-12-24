// Clocks. Four of them drift against each other here: the Apple TV's, the
// laptop's, the speaker output's and the microphone's. All times are seconds.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <deque>
#include <vector>

constexpr double kRate = 48000;

// A straight line y = value(x) through points that each have an uncertainty,
// with the slope held near zero until the points say otherwise.
struct Line {
    double x0 = 0, a = 0, b = 0;
    double at(double x) const { return a + b * (x - x0); }

    struct Point { double x, y, sigma; };

    static Line fit(const std::vector<Point>& pts, double slopeSigma) {
        Line l;
        if (pts.empty()) return l;
        double w = 0, wx = 0, wy = 0;
        double base = pts.back().y;  // keep the sums small
        for (auto& p : pts) {
            double k = 1 / (p.sigma * p.sigma);
            w += k; wx += k * p.x; wy += k * (p.y - base);
        }
        l.x0 = wx / w;
        l.a = wy / w;
        double sxx = 1 / (slopeSigma * slopeSigma), sxy = 0;
        for (auto& p : pts) {
            double k = 1 / (p.sigma * p.sigma);
            sxx += k * (p.x - l.x0) * (p.x - l.x0);
            sxy += k * (p.x - l.x0) * (p.y - base - l.a);
        }
        l.b = sxy / sxx;
        l.a += base;
        return l;
    }
};

// Apple TV clock from pings. A message can be held up on its way, never hurried,
// so whichever got through quickest says the most. The way there and the way back
// are looked at apart: what the clocks differ by makes one look longer and the
// other shorter by the same, and it takes far less luck for each to be quick once
// than for one ping to be quick both ways. Half the difference is the answer, if
// the quickest way there takes as long as the quickest way back.
class ClockSync {
public:
    void add(double t0, double t1, double t2, double t3) {
        double there = t1 - t0, back = t3 - t2, rtt = there + back;
        if (!(rtt >= 0) || rtt > 2) return;
        double x = (t0 + t3) / 2, off = (there - back) / 2;
        if (!best_.empty() && std::fabs(off - line_.at(x)) > rtt / 2 + minRtt_ / 2 + 0.01) {
            // The Apple TV restarted, or its clock was replaced.
            if (++odd_ < 8) return;
            // Nothing learned about the old clock says anything about this one:
            // not ready again until it has readings enough of its own.
            best_.clear();
            line_ = Line();
            samples_ = 0;
            resets++;
        }
        odd_ = 0;
        if (best_.empty() || x - best_.back().start >= 1) best_.push_back({x, t0, there, t3, back, rtt});
        else {
            auto& b = best_.back();
            if (there < b.there) { b.there = there; b.atThere = t0; }
            if (back < b.back) { b.back = back; b.atBack = t3; }
            b.rtt = std::min(b.rtt, rtt);
        }
        while (best_.size() > 90) best_.pop_front();
        samples_++;
        minRtt_ = 1e9;
        for (auto& s : best_) minRtt_ = std::min(minRtt_, s.rtt);
        fit();
    }

    bool ready() const { return samples_ >= 20; }
    double toServer(double local) const { return local + line_.at(local); }
    double toLocal(double server) const {
        double t = server - line_.a;
        for (int i = 0; i < 3; i++) t = server - line_.at(t);
        return t;
    }
    // Half the fastest round trip. A good guess at the match, not a guarantee:
    // nothing shows whether the way there takes as long as the way back.
    double tripError() const { return best_.empty() ? 0 : minRtt_ / 2; }
    double ppm() const { return line_.b * 1e6; }
    void clear() { *this = ClockSync(); }
    int resets = 0;

private:
    struct Best { double start, atThere, there, atBack, back, rtt; };  // the quickest each way in one second
    std::deque<Best> best_;
    Line line_;
    double minRtt_ = 0;
    int odd_ = 0;
    long samples_ = 0;

    // One straight line for the difference, with every trip there above it and every
    // trip back, turned over, below it, and as much room between them as they allow:
    // that is the drift between the clocks that explains the trips best. Held near
    // none until there is enough to go by.
    void fit() {
        double x0 = best_.back().start, a = 0;
        auto room = [&](double drift) {
            double there = 1e18, back = 1e18;
            for (auto& s : best_) {
                there = std::min(there, s.there - drift * (s.atThere - x0));
                back = std::min(back, s.back + drift * (s.atBack - x0));
            }
            a = (there - back) / 2;
            return there + back - 0.0001 * (drift / 60e-6) * (drift / 60e-6);
        };
        double lo = -500e-6, hi = 500e-6;
        for (int i = 0; i < 40; i++) {
            double l = lo + (hi - lo) / 3, h = hi - (hi - lo) / 3;
            if (room(l) < room(h)) lo = l;
            else hi = h;
        }
        line_.b = (lo + hi) / 2;
        room(line_.b);
        line_.x0 = x0;
        line_.a = a;
    }
};

// When an audio device's frame n is due, learned from when its callbacks come.
// A callback can be late, never early, so the earliest ones mark the line.
class DeviceClock {
public:
    // Frame counts restarted or the line jumped (an underrun, lost input).
    int generation = 0;
    int skips = 0;

    void add(double frame, double now) {
        double x = frame / kRate, y = now - x;
        if (buckets_.empty() || x - buckets_.back().x0 >= 0.5) {
            if (!buckets_.empty()) check();
            buckets_.push_back({x, x, y});
            while (buckets_.size() > 80) buckets_.pop_front();
        } else if (y < buckets_.back().y) {
            buckets_.back().x = x;
            buckets_.back().y = y;
        }
        fit();
    }

    double timeOf(double frame) const { double x = frame / kRate; return x + line_.at(x); }
    bool ready() const { return buckets_.size() >= 3; }
    double ppm() const { return line_.b * 1e6; }
    void clear() { int g = generation, s = skips; *this = DeviceClock(); generation = g + 1; skips = s; }

private:
    struct Bucket { double x0, x, y; };
    std::deque<Bucket> buckets_;
    Line line_;
    int off_ = 0;

    // Runs when a bucket closes: three in a row well off the line of the ones
    // before them mean the device skipped, not that a thread was slow.
    void check() {
        double d = buckets_.back().y - line_.at(buckets_.back().x);
        if (buckets_.size() < 6 || std::fabs(d) < 0.004) { off_ = 0; return; }
        if (++off_ < 3) return;
        std::deque<Bucket> kept(buckets_.end() - 3, buckets_.end());
        buckets_ = kept;
        off_ = 0;
        generation++;
        skips++;
    }

    void fit() {
        std::vector<Line::Point> pts;
        for (auto& b : buckets_) pts.push_back({b.x, b.y, 0.0003});
        // The bucket being filled hasn't found its earliest callback yet.
        if (pts.size() > 3) pts.pop_back();
        // Lower envelope: drop what sits above the line and fit again.
        for (int pass = 0; pass < 4 && pts.size() > 3; pass++) {
            line_ = Line::fit(pts, 100e-6);
            double mean = 0;
            for (auto& p : pts) mean += std::fabs(p.y - line_.at(p.x));
            mean = std::max(mean / double(pts.size()), 0.00005);
            std::vector<Line::Point> low;
            for (auto& p : pts) if (p.y - line_.at(p.x) <= mean) low.push_back(p);
            if (low.size() < 3 || low.size() == pts.size()) break;
            pts = low;
        }
        line_ = Line::fit(pts, 100e-6);
    }
};

// Windows' own word on which frame was at the sound card when, if it gives one.
struct Stamp { double frame = -1, time = 0; };

// What a value has been in the last moments: the low end, but for the odd wild
// one, because lateness only ever adds. Goes out of date by itself.
class Recent {
public:
    static constexpr double kKeep = 0.3;
    void add(double now, double v) {
        q_.push_back({now, v});
        while (q_.front().first < now - kKeep) q_.pop_front();
    }
    bool fresh(double now) const { return q_.size() >= 5 && now - q_.back().first < 0.5; }
    double low() const {
        std::vector<double> v;
        for (auto& p : q_) v.push_back(p.second);
        if (v.empty()) return 0;
        std::nth_element(v.begin(), v.begin() + long(v.size() / 10), v.end());
        return v[v.size() / 10];
    }
    void clear() { q_.clear(); }

private:
    std::deque<std::pair<double, double>> q_;
};

// A second opinion on a DeviceClock. Call times can't see the buffering behind
// the call change; stamps can, but how good they are is up to the sound driver.
// So the call times set the clock and the stamps say when not to trust it.
class Witness {
public:
    void add(Stamp s, const DeviceClock& calls, double now) {
        if (s.frame <= last_ || std::fabs(s.time - now) > 1 || !calls.ready()) return;
        last_ = s.frame;
        gap_.add(now, s.time - calls.timeOf(s.frame));
    }
    // Stamps that stopped coming say nothing, least of all that nothing moved.
    bool fresh(double now) const { return gap_.fresh(now); }
    // Stamp minus call time; only changes in it mean anything.
    double gap() const { return gap_.low(); }
    void clear() { *this = Witness(); }

private:
    Recent gap_;
    double last_ = 0;
};

// Where the player was, from Glass's ten readings a second.
class PlayerTimeline {
public:
    struct Point { uint32_t item; double host, source, rate, axis; };
    struct Where { bool moving = false; uint32_t item = 0; double source = 0; };

    void add(const Point& p) {
        if (!pts_.empty() && p.host <= pts_.back().host) return;
        pts_.push_back(p);
        while (pts_.size() > 2 && pts_[1].host < p.host - 60) pts_.pop_front();
    }

    bool empty() const { return pts_.empty(); }
    const Point& last() const { return pts_.back(); }
    void clear() { pts_.clear(); }

    // `moving` is false while paused, seeking, at another speed, or unknown.
    Where at(double host) const {
        Where w;
        auto it = std::upper_bound(pts_.begin(), pts_.end(), host, [](double h, const Point& p) { return h < p.host; });
        if (it == pts_.begin()) return w;
        const Point& p = *(it - 1);
        const Point* n = it == pts_.end() ? nullptr : &*it;
        w.item = p.item;
        w.source = p.source;
        bool same = n && n->item == p.item;
        if (!normal(p.rate)) {
            // Started between the two readings: work back to when.
            if (same && normal(n->rate) && n->source > p.source - 0.002) {
                double start = n->host - (n->source - p.source);
                if (start >= p.host - 0.005 && host >= start) {
                    w.source = n->source - (n->host - host);
                    w.moving = true;
                }
            }
            return w;
        }
        double s = p.source + (host - p.host);
        if (!n) {
            w.moving = host - p.host < 2;  // nothing heard for 2 s: don't guess on
            w.source = s;
            return w;
        }
        double predicted = p.source + (n->host - p.host);
        if (same && normal(n->rate) && std::fabs(n->source - predicted) < 0.003) {
            w.source = p.source + (host - p.host) / (n->host - p.host) * (n->source - p.source);
            w.moving = true;
            return w;
        }
        if (same && !normal(n->rate) && n->source >= p.source - 0.005 && n->source <= predicted + 0.005) {
            w.moving = s < n->source;  // stopped between the two readings
            w.source = std::min(s, n->source);
            return w;
        }
        w.source = s;
        w.moving = true;
        return w;
    }

    // More than this from one reading to the next is a jump; less is only wobble.
    static constexpr double kStep = 0.002;

    // Steady play across [from, to]: one film, normal speed, no jump.
    bool steady(double from, double to) const {
        if (pts_.empty() || pts_.front().host > from || pts_.back().host < to - 0.5) return false;
        const Point* first = nullptr;
        const Point* prev = nullptr;
        for (auto& p : pts_) {
            if (p.host < from) { first = prev = &p; continue; }
            if (!first || p.item != first->item || !normal(p.rate) || !normal(prev->rate)) return false;
            if (std::fabs((p.source - prev->source) - (p.host - prev->host)) > kStep) return false;
            prev = &p;
            if (p.host > to) break;
        }
        return first && normal(first->rate);
    }

    static bool normal(double rate) { return std::fabs(rate - 1) < 0.01; }

private:
    std::deque<Point> pts_;
};

// The film's last minute of rear left, rear right and front reference, by
// source position. A seek or a new film writes elsewhere; what no longer fits
// in the ring is forgotten.
class FilmAudio {
public:
    static constexpr int64_t kSize = 1 << 22;  // 87 s
    uint32_t item = 0;

    FilmAudio() { for (auto& c : ch_) c.assign(size_t(kSize), 0); }

    void add(uint32_t newItem, double source, const int16_t* s, int64_t frames) {
        if (newItem != item) { spans_.clear(); item = newItem; end_ = INT64_MIN; }
        if (frames <= 0 || frames > kSize / 2) return;
        int64_t from = std::llround(source * kRate);
        if (end_ != INT64_MIN && std::llabs(from - end_) <= 4) from = end_;  // rounding between messages
        int64_t to = from + frames;
        for (int64_t i = 0; i < frames; i++)
            for (int c = 0; c < 3; c++) ch_[c][size_t((from + i) & (kSize - 1))] = s[i * 3 + c];
        std::vector<Span> next;
        int64_t lo = from, hi = to;
        for (auto sp : spans_) {
            sp.from = std::max(sp.from, to - kSize);
            sp.to = std::min(sp.to, from + kSize);
            if (sp.from >= sp.to) continue;
            if (sp.from <= hi && sp.to >= lo) { lo = std::min(lo, sp.from); hi = std::max(hi, sp.to); }
            else next.push_back(sp);
        }
        // Merging can stretch a span past the ring; keep the newest part.
        lo = std::max(lo, hi - kSize);
        next.push_back({lo, hi});
        spans_ = next;
        end_ = to;
    }

    // The next message doesn't follow on from the last. What it brings replaces
    // anything held from there on; what comes before it is still to be played.
    void breakAt(double source) {
        int64_t from = std::llround(source * kRate);
        std::vector<Span> kept;
        for (auto sp : spans_) {
            sp.to = std::min(sp.to, from);
            if (sp.from < sp.to) kept.push_back(sp);
        }
        spans_ = kept;
        end_ = INT64_MIN;
    }

    bool has(int64_t from, int64_t to) const {
        for (auto& s : spans_) if (from >= s.from && to <= s.to) return true;
        return false;
    }

    // Seconds of film waiting beyond `source`.
    double ahead(double source) const {
        int64_t n = std::llround(source * kRate);
        for (auto& s : spans_) if (n >= s.from && n < s.to) return double(s.to - n) / kRate;
        return 0;
    }

    float get(int channel, int64_t n) const { return float(ch_[channel][size_t(n & (kSize - 1))]) * (1.f / 32767); }
    void clear() { spans_.clear(); end_ = INT64_MIN; }

private:
    struct Span { int64_t from, to; };
    std::vector<int16_t> ch_[3];
    std::vector<Span> spans_;
    int64_t end_ = INT64_MIN;
};
