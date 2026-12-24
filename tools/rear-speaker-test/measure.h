// Finds how late one sound is inside a recording: a whitened cross-correlation
// (GCC with smoothed SCOT weights), with a verdict on whether to believe it.
#pragma once
#include <algorithm>
#include <cmath>
#include <complex>
#include <vector>

namespace measure {

using Cx = std::complex<double>;
constexpr double kPi = 3.14159265358979323846;

inline void fft(std::vector<Cx>& a, bool inverse) {
    size_t n = a.size();
    for (size_t i = 1, j = 0; i < n; i++) {
        size_t bit = n >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) std::swap(a[i], a[j]);
    }
    std::vector<Cx> tw(n / 2);
    for (size_t i = 0; i < n / 2; i++) tw[i] = std::polar(1.0, (inverse ? 2 : -2) * kPi * double(i) / double(n));
    for (size_t len = 2; len <= n; len <<= 1) {
        size_t half = len / 2, step = n / len;
        for (size_t i = 0; i < n; i += len)
            for (size_t k = 0; k < half; k++) {
                Cx u = a[i + k], w = tw[k * step];
                Cx v(a[i + k + half].real() * w.real() - a[i + k + half].imag() * w.imag(),
                     a[i + k + half].real() * w.imag() + a[i + k + half].imag() * w.real());
                a[i + k] = u + v;
                a[i + k + half] = u - v;
            }
    }
}

// Low-pass and keep every third sample: 48 kHz to 16 kHz.
constexpr int kDecimate = 3;
constexpr double kLowRate = 16000;
inline std::vector<float> decimate(const std::vector<float>& in) {
    constexpr int half = 45;
    static const std::vector<float> h = [] {
        std::vector<float> t(2 * half + 1);
        double sum = 0;
        for (int i = -half; i <= half; i++) {
            double x = 2 * 7000.0 / 48000 * i, w = 0.54 + 0.46 * std::cos(kPi * i / half);
            double v = (i == 0 ? 1 : std::sin(kPi * x) / (kPi * x)) * w;
            t[size_t(i + half)] = float(v);
            sum += v;
        }
        for (auto& v : t) v = float(v / sum);
        return t;
    }();
    std::vector<float> out(in.size() / kDecimate);
    for (size_t o = 0; o < out.size(); o++) {
        long c = long(o) * kDecimate;
        float acc = 0;
        for (int i = -half; i <= half; i++) {
            long k = c + i;
            if (k >= 0 && k < long(in.size())) acc += h[size_t(i + half)] * in[size_t(k)];
        }
        out[o] = acc;
    }
    return out;
}

struct Result {
    double lag = 0;       // seconds the recording is behind the reference
    double strength = 0;  // peak over the noise around it
    double margin = 0;    // peak over the best rival more than 30 ms away
    double rival = 0;     // that rival's lag
    std::vector<float> shape;  // envelope over the searched lags, peak = 1
    double firstLag = 0;       // lag of shape[0]
};

inline std::vector<double> smooth(const std::vector<double>& v, size_t half) {
    std::vector<double> sum(v.size() + 1, 0), out(v.size());
    for (size_t i = 0; i < v.size(); i++) sum[i + 1] = sum[i] + v[i];
    for (size_t i = 0; i < v.size(); i++) {
        size_t lo = i > half ? i - half : 0, hi = std::min(v.size(), i + half + 1);
        out[i] = (sum[hi] - sum[lo]) / double(hi - lo);
    }
    return out;
}

// Both at 16 kHz. ref[0] is `lead` samples before mic[0], so a mic sample is
// compared with reference up to `lead` samples older. Lags from
// lead - (ref.size() - mic.size()) to lead samples are searched.
inline Result correlate(const std::vector<float>& ref, const std::vector<float>& mic, long lead, double lowHz, double highHz) {
    Result r;
    long span = long(ref.size()) - long(mic.size());
    if (span <= 0 || mic.empty()) return r;
    size_t n = 1;
    while (n < ref.size() + mic.size()) n <<= 1;
    std::vector<Cx> x(n), y(n);
    for (size_t i = 0; i < ref.size(); i++) x[i] = double(ref[i]);
    for (size_t i = 0; i < mic.size(); i++) y[i] = double(mic[i]);
    fft(x, false);
    fft(y, false);
    size_t half = n / 2;
    std::vector<double> px(half), py(half);
    for (size_t k = 0; k < half; k++) { px[k] = std::norm(x[k]); py[k] = std::norm(y[k]); }
    size_t width = size_t(40 * double(n) / kLowRate);
    auto sx = smooth(px, width), sy = smooth(py, width);
    std::vector<Cx> g(n);
    double hz = kLowRate / double(n);
    for (size_t k = 1; k < half; k++) {
        double f = double(k) * hz;
        if (f < lowHz || f > highHz) continue;
        double edge = std::min({1.0, (f - lowHz) / (0.3 * lowHz), (highHz - f) / (0.15 * highHz)});
        double d = std::sqrt(sx[k] * sy[k]);
        // One-sided spectrum, so the inverse is the analytic signal and its
        // size is the envelope: the phase of the speakers doesn't move the peak.
        if (d > 1e-12) g[k] = x[k] * std::conj(y[k]) * (edge / d);
    }
    fft(g, true);
    // g[j] pairs mic[i] with ref[i + j]; ref[i + j] is lead - j samples older.
    std::vector<double> env(size_t(span) + 1);
    for (long j = 0; j <= span; j++) env[size_t(span - j)] = std::abs(g[size_t(j)]);
    long best = long(std::max_element(env.begin(), env.end()) - env.begin());
    double peak = env[size_t(best)];
    if (!(peak > 0)) return r;
    long guard = long(0.030 * kLowRate);
    std::vector<double> rest;
    double rival = 0;
    long rivalAt = 0;
    for (long i = 0; i <= span; i++) {
        if (std::labs(i - best) <= guard) continue;
        rest.push_back(env[size_t(i)]);
        if (rest.back() > rival) { rival = rest.back(); rivalAt = i; }
    }
    if (rest.size() < 100) return r;
    std::nth_element(rest.begin(), rest.begin() + long(rest.size() / 2), rest.end());
    double noise = rest[rest.size() / 2] / 1.1774;
    double frac = 0;
    if (best > 0 && best < span) {
        double l = env[size_t(best - 1)], c = peak, h = env[size_t(best + 1)], d = l - 2 * c + h;
        if (d < 0) frac = 0.5 * (l - h) / d;
    }
    r.firstLag = double(lead - span) / kLowRate;
    r.lag = r.firstLag + (double(best) + frac) / kLowRate;
    r.rival = r.firstLag + double(rivalAt) / kLowRate;
    r.strength = peak / std::max(noise, 1e-12);
    r.margin = peak / std::max(rival, 1e-12);
    r.shape.resize(env.size());
    for (size_t i = 0; i < env.size(); i++) r.shape[i] = float(env[i] / peak);
    return r;
}

// An echo can come out louder than the direct sound. The first clear arrival in
// the 12 ms before the loudest one is what the ear takes as the time.
inline double firstArrival(const Result& r) {
    double exact = (r.lag - r.firstLag) * kLowRate;
    long peak = std::lround(exact);
    for (long i = std::max(1L, peak - long(0.012 * kLowRate)); i < peak - 8; i++) {
        float v = r.shape[size_t(i)];
        if (v >= 0.6f && v >= r.shape[size_t(i - 1)] && v > r.shape[size_t(i + 1)]) return r.firstLag + double(i) / kLowRate;
    }
    return r.lag;
}

// The room's echo pattern around the first measurement. Later ones are slid
// against the whole pattern, so a different echo coming out loudest doesn't
// read as the soundbar having moved in time.
class Fingerprint {
public:
    bool set = false;

    void learn(const Result& r, double lag) {
        shape_ = cut(r, lag);
        set = norm(shape_) > 0;
    }

    // The lag by pattern, and how alike the two patterns are (1 = the same).
    double match(const Result& r, double& likeness) const {
        likeness = 0;
        if (!set || r.shape.size() < shape_.size()) return r.lag;
        long before = long(kBefore * kLowRate), size = long(shape_.size());
        double mine = norm(shape_), best = 0;
        long at = 0;
        std::vector<double> score(r.shape.size(), 0);
        for (long c = before; c + (size - before) <= long(r.shape.size()); c++) {
            // Only near something loud: the rest is noise.
            double dot = 0, e = 0;
            for (long i = 0; i < size; i++) {
                double v = lift(r.shape[size_t(c - before + i)]);
                dot += v * shape_[size_t(i)];
                e += v * v;
            }
            score[size_t(c)] = e > 0 ? dot / (mine * std::sqrt(e)) * std::sqrt(e) / mine : 0;
            double alike = e > 0 ? dot / (mine * std::sqrt(e)) : 0;
            if (score[size_t(c)] > best) { best = score[size_t(c)]; at = c; likeness = alike; }
        }
        if (best <= 0) return r.lag;
        double frac = 0;
        if (at > 0 && at + 1 < long(score.size())) {
            double l = score[size_t(at - 1)], c = score[size_t(at)], h = score[size_t(at + 1)], d = l - 2 * c + h;
            if (d < 0 && l > 0 && h > 0) frac = 0.5 * (l - h) / d;
        }
        return r.firstLag + (double(at) + frac) / kLowRate + cutError_;
    }

private:
    static constexpr double kBefore = 0.010, kAfter = 0.040;
    std::vector<float> shape_;
    double cutError_ = 0;
    
    static float lift(float v) { return v > 0.12f ? v - 0.12f : 0; }  // leave the noise floor out
    static double norm(const std::vector<float>& v) {
        double e = 0;
        for (float x : v) e += double(x) * x;
        return std::sqrt(e);
    }
    std::vector<float> cut(const Result& r, double lag) {
        double exact = (lag - r.firstLag) * kLowRate;
        long c = std::lround(exact), before = long(kBefore * kLowRate), size = long((kBefore + kAfter) * kLowRate);
        cutError_ = (exact - double(c)) / kLowRate;
        std::vector<float> out(size_t(size), 0.f);
        for (long i = 0; i < size; i++) {
            long k = c - before + i;
            if (k >= 0 && k < long(r.shape.size())) out[size_t(i)] = lift(r.shape[size_t(k)]);
        }
        return out;
    }
};

// 0.25 s rising sweep, 48 kHz.
inline const std::vector<float>& chirp() {
    static const std::vector<float> c = [] {
        std::vector<float> v(12000);
        double f0 = 500, f1 = 7000, len = 0.25;
        for (size_t i = 0; i < v.size(); i++) {
            double t = double(i) / 48000;
            double phase = 2 * kPi * (f0 * t + (f1 - f0) * t * t / (2 * len));
            double fade = std::min({1.0, t / 0.01, (len - t) / 0.01});
            v[i] = float(0.35 * std::sin(phase) * std::max(0.0, fade));
        }
        return v;
    }();
    return c;
}

// Is it believable? One number a person can read.
inline int confidence(const Result& r) {
    double s = std::clamp((r.strength - 8) / 24, 0.0, 1.0), m = std::clamp((r.margin - 1) / 1.0, 0.0, 1.0);
    return int(std::lround(100 * std::sqrt(s * m)));
}

}  // namespace measure
