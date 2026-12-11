// Off-device tests for the Vektur Interstellar DSP (build with Tests/run_tests.sh on macOS or Linux).
//   dsp_test parity <sr> <in.f32> <out.f32> <params.txt>   - render through the kernel in 128-frame blocks
//   dsp_test stress <presets.txt>                          - every preset, 48k + 96k, NaN / level / CPU checks
#include "../Core/InterstellarKernel.hpp"
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

using namespace vi;

static const char* kIds[kNumBaseParams] = {
    "source","freeze","capture","captureLen","span","tonal","band1","band2","band3","band4","band5","band6",
    "segments","segSync","segDiv","segTime","segOrder","stretch","bloom","density","life","pitchUp","upProb",
    "pitchDown","downProb","body","particles","spread","snap","scale","key","resonance","ring","strum","resTune",
    "evolve","drift","space","size","decay","predelay","damp","revMod","width","shimmer","revFreeze","character",
    "mix","level","quality"};

static int idOf(const std::string& s) { for (int i = 0; i < kNumBaseParams; i++) if (s == kIds[i]) return i; return -1; }

struct Preset { std::string name; std::vector<std::pair<int, float>> vals; };

static std::vector<Preset> loadPresets(const char* path) {
    std::vector<Preset> out; std::ifstream f(path); std::string line;
    while (std::getline(f, line)) {
        if (line.empty()) continue;
        if (line[0] == '#') { out.push_back({line.substr(2), {}}); continue; }
        std::istringstream ss(line); std::string k; float v; ss >> k >> v;
        const int id = idOf(k); if (id >= 0 && !out.empty()) out.back().vals.push_back({id, v});
    }
    return out;
}

static void signal(std::vector<float>& L, std::vector<float>& R, double sr, double secs) {
    const size_t n = (size_t)(sr * secs); L.resize(n); R.resize(n); uint32_t s = 777;
    for (size_t i = 0; i < n; i++) {
        const double t = i / sr; s = s * 1664525u + 1013904223u;
        const double base = (int)(t / 3) % 2 ? 196.0 : 261.63;
        double x = 0.15 * std::sin(2 * M_PI * base * t) + 0.1 * std::sin(2 * M_PI * base * 1.25 * t) + 0.1 * std::sin(2 * M_PI * base * 1.5 * t);
        x *= 0.5 + 0.5 * std::sin(2 * M_PI * 0.3 * t); x += ((s >> 8) / 16777216.0 - 0.5) * 0.01;
        L[i] = (float)x; R[i] = (float)(x * 0.8);
    }
}

int main(int argc, char** argv) {
    if (argc >= 6 && !strcmp(argv[1], "parity")) {
        const double sr = atof(argv[2]);
        std::ifstream in(argv[3], std::ios::binary); std::vector<char> raw((std::istreambuf_iterator<char>(in)), {});
        const size_t frames = raw.size() / 8; const float* x = (const float*)raw.data();
        InterstellarKernel k; auto ps = loadPresets(argv[5]);
        if (!ps.empty()) for (auto& [id, v] : ps[0].vals) k.setParameter(id, v);
        k.prepare(sr, 128, 1);
        std::vector<float> out(frames * 2), L(128), R(128), oL(128), oR(128);
        for (size_t s = 0; s + 128 <= frames; s += 128) {
            for (int i = 0; i < 128; i++) { L[i] = x[2 * (s + i)]; R[i] = x[2 * (s + i) + 1]; }
            k.process(L.data(), R.data(), oL.data(), oR.data(), 128, 120.0);
            for (int i = 0; i < 128; i++) { out[2 * (s + i)] = oL[i]; out[2 * (s + i) + 1] = oR[i]; }
        }
        std::ofstream o(argv[4], std::ios::binary); o.write((const char*)out.data(), out.size() * 4);
        return 0;
    }
    if (argc >= 3 && !strcmp(argv[1], "stress")) {
        auto ps = loadPresets(argv[2]); int fails = 0;
        for (double sr : {44100.0, 48000.0, 96000.0}) {
            std::vector<float> L, R; const double secs = 14; signal(L, R, sr, secs);
            for (auto& pr : ps) {
                InterstellarKernel k; for (auto& [id, v] : pr.vals) k.setParameter(id, v);
                const int block = sr > 50000 ? 512 : 256;   // hosts vary; also try odd sizes below
                k.prepare(sr, block);
                std::vector<float> oL(L.size()), oR(L.size());
                auto t0 = std::chrono::steady_clock::now();
                size_t pos = 0; int cycle = 0; bool nan = false; double peak = 0, acc = 0;
                while (pos < L.size()) {
                    int n = (int)std::min<size_t>(L.size() - pos, (cycle++ % 3 == 0) ? 77 : block);
                    if (cycle == 200) k.setParameter(kParamCapture, 1);   // press capture
                    if (cycle == 220) k.setParameter(kParamCapture, 0);
                    k.process(&L[pos], &R[pos], &oL[pos], &oR[pos], n, 96.0);
                    pos += n;
                }
                const double el = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
                for (size_t i = (size_t)(sr * 4); i < L.size(); i++) {
                    if (!std::isfinite(oL[i]) || !std::isfinite(oR[i])) nan = true;
                    peak = std::max(peak, (double)std::max(std::fabs(oL[i]), std::fabs(oR[i])));
                    acc += 0.5 * (oL[i] * oL[i] + oR[i] * oR[i]);
                }
                const double rms = std::sqrt(acc / (L.size() - sr * 4));
                const auto& t = k.telemetry();
                const bool bad = nan || peak > 1.0001 || rms < 1e-4;
                if (bad) fails++;
                printf("%s %6.0f Hz  %-20s rms %.4f peak %.3f  key %s%d%s  x%.0f realtime  %s\n", bad ? "FAIL" : " ok ", sr, pr.name.c_str(), rms, peak,
                       t.hasKey.load() ? "" : "?", t.root.load(), t.minor.load() ? "m" : "", secs / el, nan ? "NaN!" : "");
            }
        }
        // quality switching + bypass while running
        {
            InterstellarKernel k; k.prepare(48000, 512); std::vector<float> L, R; signal(L, R, 48000, 6);
            std::vector<float> o1(512), o2(512); bool nan = false;
            for (size_t p = 0; p + 512 <= L.size(); p += 512) {
                const int blk = (int)(p / 512);
                if (blk % 40 == 0) k.setParameter(kParamQuality, (float)((blk / 40) % 3));
                k.setBypass(blk % 97 == 50);
                k.process(&L[p], &R[p], o1.data(), o2.data(), 512, 120);
                for (int i = 0; i < 512; i++) if (!std::isfinite(o1[i]) || !std::isfinite(o2[i])) nan = true;
            }
            // mono in / mono out
            std::vector<float> m(512);
            for (size_t p = 0; p + 512 <= L.size(); p += 512) { k.process(&L[p], nullptr, m.data(), nullptr, 512, 0); for (float v : m) if (!std::isfinite(v)) nan = true; }
            printf("%s quality switching / bypass / mono I/O\n", nan ? "FAIL" : " ok ");
            if (nan) fails++;
        }
        // LFOs: route all 12 to destinations with every shape, synced and free, with a moving host beat
        {
            InterstellarKernel k; k.prepare(48000, 512); std::vector<float> L, R; signal(L, R, 48000, 12);
            for (int l = 0; l < kNumLfos; l++) {
                const int base = kNumBaseParams + l * kLfoFieldCount;
                k.setParameter(base + kLfoRate, 0.05f + 0.7f * l);
                k.setParameter(base + kLfoSync, (float)(l % 2));
                k.setParameter(base + kLfoDiv, (float)(l % kNumLfoDivs));
                k.setParameter(base + kLfoShape, (float)(l % 7));
                k.setParameter(base + kLfoDepth, l % 3 == 0 ? -1.f : 1.f);
                k.setParameter(base + kLfoDest, (float)(1 + l % kLfoDestCount[l / 2]));
            }
            std::vector<float> o1(512), o2(512); bool nan = false; double peak = 0; float minV = 1e9, maxV = -1e9;
            double beat = 0;
            for (size_t p = 0; p + 512 <= L.size(); p += 512) {
                k.process(&L[p], &R[p], o1.data(), o2.data(), 512, 120, beat);
                beat += 512 * 120.0 / 60.0 / 48000.0;
                for (int i = 0; i < 512; i++) { if (!std::isfinite(o1[i]) || !std::isfinite(o2[i])) nan = true; peak = std::max(peak, (double)std::fabs(o1[i])); }
                const float e = k.telemetry().effective[kParamEvolve].load();
                minV = std::min(minV, e); maxV = std::max(maxV, e);
            }
            const bool moved = maxV - minV > 0.05f;
            printf("%s 12 LFOs routed (all shapes, sync + free): peak %.3f, evolve swept %.2f..%.2f\n", (nan || !moved || peak > 1.0001) ? "FAIL" : " ok ", peak, minV, maxV);
            if (nan || !moved || peak > 1.0001) fails++;
        }
        printf("%d failure(s)\n", fails);
        return fails ? 1 : 0;
    }
    fprintf(stderr, "usage: dsp_test parity|stress ...\n");
    return 2;
}
