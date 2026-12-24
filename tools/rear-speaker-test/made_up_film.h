// Sound with a film's habits, for the tests: bursts, chords, rumble, near silence.
#pragma once
#include <random>
#include <vector>

#include "timing.h"

struct Film {
    std::vector<float> front, left, right;
    explicit Film(unsigned seed, double seconds = 400) {
        std::mt19937 g(seed);
        std::normal_distribution<float> n(0, 1);
        std::uniform_real_distribution<float> u(0, 1);
        size_t len = size_t(seconds * kRate);
        for (auto* ch : {&front, &left, &right}) {
            ch->assign(len, 0);
            size_t i = 0;
            while (i < len) {
                // A stretch of speech-like bursts, a held chord, rumble, or near silence.
                size_t d = size_t((0.15 + 1.1 * u(g)) * kRate);
                float kind = u(g), level = 0.02f + 0.25f * u(g) * u(g), a = 0, b = 0;
                float tilt = 0.3f + 0.6f * u(g);
                double f0 = 90 * std::pow(2, 4 * u(g));
                for (size_t k = 0; k < d && i < len; k++, i++) {
                    float env = std::min(1.f, std::min(float(k), float(d - k)) / 480);
                    float v;
                    if (kind < 0.55f) { a += (1 - tilt) * (n(g) - a); v = a * (0.6f + 0.4f * std::sin(float(k) * 0.0008f)); }
                    else if (kind < 0.8f) { v = 0; for (int h = 1; h < 7; h++) v += float(std::sin(2 * M_PI * f0 * h * double(i) / kRate)) / float(h); v *= 0.5f; }
                    else if (kind < 0.9f) { b += 0.02f * (n(g) - b); v = 6 * b; }
                    else v = 0.01f * n(g);
                    (*ch)[i] = std::clamp(level * env * v, -1.f, 1.f);
                }
            }
        }
    }
    float at(const std::vector<float>& c, double source) const {
        double p = source * kRate;
        if (p < 0 || p >= double(c.size()) - 2) return 0;
        size_t i = size_t(p);
        float f = float(p - double(i));
        return c[i] * (1 - f) + c[i + 1] * f;
    }
};
