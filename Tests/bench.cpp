// Off-device performance and reliability harness for the Vektur Interstellar render path.
// Build: see Tests/run_bench.sh. Runs on macOS and Linux; mirrors the AU render path (kernel -> engine).
//
//   bench perf  <presets.txt> <sr> <block> [seconds]   per-preset render cost: CPU % of real time, mean / p99 / max per callback,
//                                                       heap allocations inside process(), output fingerprint
//   bench quality <sr> <block>                          cost of switching Quality while running (worst callback)
//   bench nan   <presets.txt>                           one NaN / Inf input sample: does the output recover?
//   bench tail  <presets.txt> <sr> [seconds]            long silence after audio: denormal slow-down, NaN, residual level
//   bench clicks <sr>                                   LFO / automation on time-domain parameters: worst sample-to-sample jump
//   bench rates                                         22.05k .. 192k, odd block sizes, re-prepare cycles, extreme parameters
//   bench bypass <sr>                                   bypass on/off while playing: worst jump at the switch
#include "../Core/InterstellarKernel.hpp"
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <new>
#include <sstream>
#include <string>
#include <vector>
#include <time.h>

using namespace vi;

// Thread CPU time: excludes time the OS spends running other things (this matters on shared machines).
static double cpuUs() { timespec t; clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t); return t.tv_sec * 1e6 + t.tv_nsec / 1e3; }

// ---------------------------------------------------------------- allocation counter (operator new is global)
static std::atomic<bool> gCount{false};
static std::atomic<long> gAllocs{0};
void* operator new(std::size_t n) {
    if (gCount.load(std::memory_order_relaxed)) gAllocs.fetch_add(1, std::memory_order_relaxed);
    if (void* p = std::malloc(n ? n : 1)) return p;
    throw std::bad_alloc();
}
void* operator new[](std::size_t n) { return operator new(n); }
void operator delete(void* p) noexcept { std::free(p); }
void operator delete[](void* p) noexcept { std::free(p); }
void operator delete(void* p, std::size_t) noexcept { std::free(p); }
void operator delete[](void* p, std::size_t) noexcept { std::free(p); }

// ---------------------------------------------------------------- presets
static const char* kIds[kNumBaseParams] = {
    "source","freeze","capture","captureLen","span","tonal","band1","band2","band3","band4","band5","band6",
    "segments","segSync","segDiv","segTime","segOrder","stretch","bloom","density","life","pitchUp","upProb",
    "pitchDown","downProb","body","particles","spread","snap","scale","key","resonance","ring","strum","resTune",
    "evolve","drift","space","size","decay","predelay","damp","revMod","width","shimmer","revFreeze","character",
    "mix","level","quality"};
static const char* kLfoField[6] = {"Rate", "Sync", "Div", "Shape", "Depth", "Dest"};
static const char* kScreens[6] = {"source", "bands", "chop", "particle", "harmony", "space"};

static int idOf(const std::string& s) {
    for (int i = 0; i < kNumBaseParams; i++) if (s == kIds[i]) return i;
    for (int l = 0; l < kNumLfos; l++)
        for (int f = 0; f < 6; f++) {
            const std::string id = std::string(kScreens[l / 2]) + "Lfo" + std::to_string(l % 2 + 1) + kLfoField[f];
            if (s == id) return kNumBaseParams + l * 6 + f;
        }
    return -1;
}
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

// ---------------------------------------------------------------- test signal: two chords, swelling, a little noise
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

static uint64_t fnv(const float* p, size_t n, uint64_t h = 1469598103934665603ull) {
    const unsigned char* b = (const unsigned char*)p;
    for (size_t i = 0; i < n * 4; i++) { h ^= b[i]; h *= 1099511628211ull; }
    return h;
}

using clk = std::chrono::steady_clock;
static std::vector<double> gTimes;   // per-callback times of the last run()

struct RunStats { double cpuPct, meanUs, p99Us, p999Us, maxUs, deadlineUs; long allocs; uint64_t hash; bool finite; double peak; };

static RunStats run(InterstellarKernel& k, const std::vector<float>& L, const std::vector<float>& R, double sr, int block,
                    double warmSecs, double bpm = 120.0) {
    std::vector<float> oL(block), oR(block);
    std::vector<double> times;
    times.reserve(L.size() / block + 1);
    RunStats st{}; st.finite = true; st.hash = 1469598103934665603ull;
    const size_t warm = (size_t)(warmSecs * sr);
    double total = 0;
    gTimes.clear(); gTimes.reserve(L.size() / block + 1);      // harness storage, reserved before counting starts
    gAllocs = 0; gCount = true;
    for (size_t p = 0; p + block <= L.size(); p += block) {
        const double t0 = cpuUs();
        k.process(&L[p], &R[p], oL.data(), oR.data(), block, bpm);
        const double us = cpuUs() - t0;
        if (p >= warm) { times.push_back(us); gTimes.push_back(us); total += us; }
        st.hash = fnv(oL.data(), block, fnv(oR.data(), block, st.hash));
        for (int i = 0; i < block; i++) {
            if (!std::isfinite(oL[i]) || !std::isfinite(oR[i])) st.finite = false;
            st.peak = std::max(st.peak, (double)std::max(std::fabs(oL[i]), std::fabs(oR[i])));
        }
    }
    gCount = false; st.allocs = gAllocs.load();
    std::sort(times.begin(), times.end());
    const double audioUs = times.size() * block / sr * 1e6;
    st.cpuPct = 100.0 * total / audioUs;
    st.meanUs = total / times.size();
    st.p99Us = times[(size_t)(times.size() * 0.99)];
    st.p999Us = times[(size_t)(times.size() * 0.999)];
    st.maxUs = times.back();
    st.deadlineUs = block / sr * 1e6;
    return st;
}

static void applyPreset(InterstellarKernel& k, const Preset& p) { for (auto& [id, v] : p.vals) k.setParameter(id, v); }

// The render is deterministic, so callback i does the same work in every repeat. Taking the minimum time per
// callback across repeats removes one-off noise from the machine (preemption, VM steal) and leaves the real cost.
static RunStats runMin(const Preset& pr, const std::vector<float>& L, const std::vector<float>& R, double sr, int block,
                       double warmSecs, int repeats, void (*setup)(InterstellarKernel&) = nullptr) {
    std::vector<double> best; RunStats first{};
    for (int r = 0; r < repeats; r++) {
        InterstellarKernel k; applyPreset(k, pr); if (setup) setup(k); k.prepare(sr, block, 1);
        RunStats s = run(k, L, R, sr, block, warmSecs);
        if (r == 0) { first = s; best = gTimes; } else for (size_t i = 0; i < best.size() && i < gTimes.size(); i++) best[i] = std::min(best[i], gTimes[i]);
    }
    double total = 0; for (double t : best) total += t;
    std::vector<double> sorted = best; std::sort(sorted.begin(), sorted.end());
    first.cpuPct = 100.0 * total / (sorted.size() * block / sr * 1e6);
    first.meanUs = total / sorted.size();
    first.p99Us = sorted[(size_t)(sorted.size() * 0.99)];
    first.p999Us = sorted[(size_t)(sorted.size() * 0.999)];
    first.maxUs = sorted.back();
    return first;
}

int main(int argc, char** argv) {
    if (argc < 2) { fprintf(stderr, "usage: bench perf|quality|nan|tail|clicks|rates|bypass ...\n"); return 2; }
    const std::string mode = argv[1];

    if (mode == "perf" && argc >= 5) {
        auto ps = loadPresets(argv[2]); const double sr = atof(argv[3]); const int block = atoi(argv[4]);
        const double secs = argc >= 6 ? atof(argv[5]) : 20;
        std::vector<float> L, R; signal(L, R, sr, secs);
        double sumCpu = 0, worstMax = 0, worstP999 = 0; long allocs = 0; uint64_t h = 0;
        for (auto& pr : ps) {
            RunStats s = runMin(pr, L, R, sr, block, 2.0, 3);
            sumCpu += s.cpuPct; worstMax = std::max(worstMax, s.maxUs / s.deadlineUs * 100); worstP999 = std::max(worstP999, s.p999Us / s.deadlineUs * 100); allocs += s.allocs; h ^= s.hash + 0x9e3779b97f4a7c15ull + (h << 6) + (h >> 2);
            printf("%-20s cpu %5.2f%%  mean %7.1fus  p99 %7.1fus  p99.9 %7.1fus  max %7.1fus (%5.1f%% of %6.0fus deadline)  allocs %ld  %s  hash %016llx\n",
                   pr.name.c_str(), s.cpuPct, s.meanUs, s.p99Us, s.p999Us, s.maxUs, s.maxUs / s.deadlineUs * 100, s.deadlineUs, s.allocs,
                   s.finite ? "finite" : "NaN!", (unsigned long long)s.hash);
        }
        printf("SUMMARY sr %.0f block %d: mean cpu %.2f%%  worst p99.9 callback %.1f%% of deadline, worst max %.1f%%  allocations in render %ld  combined hash %016llx\n",
               sr, block, sumCpu / ps.size(), worstP999, worstMax, allocs, (unsigned long long)h);
        return 0;
    }

    if (mode == "maxload" && argc >= 4) {
        // Heaviest supported setting: Lush quality, every particle, resonators, shimmer, 3 LFOs routed.
        const double sr = atof(argv[2]); const int block = atoi(argv[3]);
        std::vector<float> L, R; signal(L, R, sr, 20);
        auto setup = [](InterstellarKernel& k) {
            k.setParameter(kParamQuality, 2); k.setParameter(kParamDensity, 1); k.setParameter(kParamResonance, 0.8f);
            k.setParameter(kParamShimmer, 0.6f); k.setParameter(kParamCharacter, 0.6f);
            for (int l : {0, 6, 10}) { const int b = kNumBaseParams + l * kLfoFieldCount; k.setParameter(b + kLfoDest, 1); k.setParameter(b + kLfoDepth, 0.5f); k.setParameter(b + kLfoSync, 0); k.setParameter(b + kLfoRate, 0.3f); }
        };
        RunStats s = runMin(Preset{"maxload", {}}, L, R, sr, block, 2.0, 3, setup);
        printf("MAXLOAD sr %.0f block %d: cpu %.2f%%  mean %.1fus  p99 %.1fus  p99.9 %.1fus (%.1f%% of %.0fus deadline)  max %.1fus  allocs %ld  hash %016llx\n",
               sr, block, s.cpuPct, s.meanUs, s.p99Us, s.p999Us, s.p999Us / s.deadlineUs * 100, s.deadlineUs, s.maxUs, s.allocs, (unsigned long long)s.hash);
        return 0;
    }

    if (mode == "quality" && argc >= 4) {
        const double sr = atof(argv[2]); const int block = atoi(argv[3]);
        std::vector<float> L, R; signal(L, R, sr, 12);
        std::vector<float> oL(block), oR(block); double worst = 0, worstSwitch = 0; long allocs = 0;
        std::vector<double> best; std::vector<char> isSwitch;
        for (int rep = 0; rep < 3; rep++) {
            InterstellarKernel k; k.prepare(sr, block, 1);
            int q = 1; size_t idx = 0;
            for (size_t p = 0, b = 0; p + block <= L.size(); p += block, b++, idx++) {
                bool sw = false;
                if (b > 200 && b % 97 == 0) { q = (q + 1) % 3; k.setParameter(kParamQuality, (float)q); sw = true; }
                gAllocs = 0; gCount = true;
                const double t0 = cpuUs();
                k.process(&L[p], &R[p], oL.data(), oR.data(), block, 120);
                const double us = cpuUs() - t0;
                gCount = false; allocs += gAllocs;
                if (rep == 0) { best.push_back(us); isSwitch.push_back(sw); } else best[idx] = std::min(best[idx], us);
            }
        }
        for (size_t i = 201; i < best.size(); i++) { if (isSwitch[i]) worstSwitch = std::max(worstSwitch, best[i]); else worst = std::max(worst, best[i]); }
        const double dl = block / sr * 1e6;
        printf("QUALITY sr %.0f block %d: worst normal callback %.0fus, worst callback with a Quality switch %.0fus (%.0f%% of %.0fus deadline), allocations %ld\n",
               sr, block, worst, worstSwitch, worstSwitch / dl * 100, dl, allocs);
        return 0;
    }

    if (mode == "nan" && argc >= 3) {
        auto ps = loadPresets(argv[2]); int bad = 0;
        const double sr = 48000; std::vector<float> L, R; signal(L, R, sr, 16);
        for (float poison : {NAN, INFINITY}) {
            for (auto& pr : ps) {
                InterstellarKernel k; applyPreset(k, pr); k.prepare(sr, 256, 1);
                std::vector<float> l = L, r = R; l[(size_t)(sr * 3)] = poison;
                std::vector<float> oL(256), oR(256); double lateEnergy = 0; bool finite = true;
                for (size_t p = 0; p + 256 <= l.size(); p += 256) {
                    k.process(&l[p], &r[p], oL.data(), oR.data(), 256, 120);
                    for (int i = 0; i < 256; i++) {
                        if (!std::isfinite(oL[i]) || !std::isfinite(oR[i])) finite = false;
                        if (p > sr * 12) lateEnergy += oL[i] * oL[i] + oR[i] * oR[i];
                    }
                }
                const bool ok = finite && lateEnergy > 1e-3;
                if (!ok) bad++;
                printf("%s %-4s at 3s  %-20s output %s, energy 12-16s %.3g\n", ok ? " ok " : "FAIL", std::isnan(poison) ? "NaN" : "Inf",
                       pr.name.c_str(), finite ? "finite" : "NaN", lateEnergy);
            }
        }
        printf("NAN-RECOVERY failures: %d\n", bad);
        return bad ? 1 : 0;
    }

    if (mode == "tail" && argc >= 4) {
        auto ps = loadPresets(argv[2]); const double sr = atof(argv[3]); const double silence = argc >= 5 ? atof(argv[4]) : 600;
        std::vector<float> L, R; signal(L, R, sr, 6);
        const int block = 256; std::vector<float> z(block, 0.f), oL(block), oR(block);
        for (auto& pr : ps) {
            InterstellarKernel k; applyPreset(k, pr); k.prepare(sr, block, 1);
            for (size_t p = 0; p + block <= L.size(); p += block) k.process(&L[p], &R[p], oL.data(), oR.data(), block, 120);
            // reference cost: one second of silence right after the audio
            const size_t blocksPerSec = (size_t)(sr / block);
            auto t0 = clk::now();
            for (size_t b = 0; b < blocksPerSec; b++) k.process(z.data(), z.data(), oL.data(), oR.data(), block, 120);
            const double early = std::chrono::duration<double>(clk::now() - t0).count();
            double worstLate = 0, lastPeak = 0; bool finite = true;
            const size_t total = (size_t)(silence * sr / block);
            for (size_t b = 0; b < total; b += blocksPerSec) {
                t0 = clk::now(); double pk = 0;
                for (size_t j = 0; j < blocksPerSec; j++) {
                    k.process(z.data(), z.data(), oL.data(), oR.data(), block, 120);
                    for (int i = 0; i < block; i++) { if (!std::isfinite(oL[i])) finite = false; pk = std::max(pk, (double)std::fabs(oL[i])); }
                }
                worstLate = std::max(worstLate, std::chrono::duration<double>(clk::now() - t0).count());
                lastPeak = pk;
            }
            printf("%-20s silence %4.0fs: 1s of silence costs %.1fms early, worst later second %.1fms (x%.2f)  final peak %.2g  %s\n",
                   pr.name.c_str(), silence, early * 1e3, worstLate * 1e3, worstLate / early, lastPeak, finite ? "finite" : "NaN!");
        }
        return 0;
    }

    if (mode == "clicks" && argc >= 3) {
        // Square-wave LFO on one destination at a time, steady pad input. Measures the largest jump between adjacent
        // output samples in the second half, relative to the same render with the LFO off.
        const double sr = atof(argv[2]);
        struct Dest { const char* name; int screen; int destIndex; float depth; };
        // destination indices follow tools/gen_params.py LFO_DESTS (1-based)
        const Dest dests[] = {{"space/predelay", 5, 4, 1.f}, {"space/shimmer", 5, 8, 1.f}, {"space/width", 5, 7, 1.f},
                              {"space/revMod", 5, 6, 1.f}, {"space/damp", 5, 5, 1.f}, {"harmony/resonance", 4, 1, 1.f},
                              {"space/decay", 5, 3, 1.f}, {"space/space", 5, 1, 1.f}};
        std::vector<float> L(size_t(sr * 12)), R; for (size_t i = 0; i < L.size(); i++) L[i] = (float)(0.2 * std::sin(2 * M_PI * 220 * i / sr) + 0.1 * std::sin(2 * M_PI * 330 * i / sr)); R = L;
        auto render = [&](int screen, int dest, float depth, double& maxJump, double& hf) {
            InterstellarKernel k;
            k.setParameter(kParamResonance, 0.6f); k.setParameter(kParamShimmer, 0.5f); k.setParameter(kParamSpace, 0.7f);
            const int base = kNumBaseParams + (screen * 2) * kLfoFieldCount;
            if (dest > 0) {
                k.setParameter(base + kLfoDest, (float)dest); k.setParameter(base + kLfoDepth, depth);
                k.setParameter(base + kLfoShape, 4); k.setParameter(base + kLfoSync, 0); k.setParameter(base + kLfoRate, 2.0f);
            }
            k.prepare(sr, 256, 1);
            std::vector<float> oL(256), oR(256); double prev = 0, prev2 = 0; maxJump = 0; hf = 0; size_t n = 0;
            for (size_t p = 0; p + 256 <= L.size(); p += 256) {
                k.process(&L[p], &R[p], oL.data(), oR.data(), 256, 120);
                for (int i = 0; i < 256; i++) {
                    const double x = oL[i];
                    if (p > L.size() / 2) {
                        const double d2 = x - 2 * prev + prev2;          // second difference: spikes at discontinuities
                        maxJump = std::max(maxJump, std::fabs(d2)); hf += d2 * d2; n++;
                    }
                    prev2 = prev; prev = x;
                }
            }
            hf = std::sqrt(hf / std::max<size_t>(1, n));
        };
        double refJ, refHf; render(0, 0, 0, refJ, refHf);
        printf("reference (no LFO): max 2nd-difference %.4f, rms %.5f\n", refJ, refHf);
        for (auto& d : dests) {
            double j, h; render(d.screen, d.destIndex, d.depth, j, h);
            printf("%-20s square LFO 2 Hz: max 2nd-difference %.4f (x%.1f of reference), rms %.5f\n", d.name, j, j / refJ, h);
        }
        return 0;
    }

    if (mode == "rates") {
        int bad = 0;
        for (double sr : {22050.0, 32000.0, 44100.0, 48000.0, 88200.0, 96000.0, 176400.0, 192000.0}) {
            std::vector<float> L, R; signal(L, R, sr, 8);
            InterstellarKernel k;
            // extreme but valid settings
            k.setParameter(kParamStretch, 50); k.setParameter(kParamSegments, 16); k.setParameter(kParamDensity, 1);
            k.setParameter(kParamDecay, 1); k.setParameter(kParamRevFreeze, 1); k.setParameter(kParamShimmer, 1);
            k.setParameter(kParamResonance, 1); k.setParameter(kParamRing, 12); k.setParameter(kParamLevel, 12);
            k.setParameter(kParamQuality, 2); k.setParameter(kParamBand1, 12); k.setParameter(kParamBand6, 12);
            k.setParameter(kParamPredelay, 0.35f); k.setParameter(kParamSize, 1); k.setParameter(kParamWidth, 1);
            bool finite = true; double peak = 0; long allocs = 0;
            for (int cycle = 0; cycle < 3; cycle++) {               // re-prepare like a host changing configuration
                const int maxFrames = cycle == 1 ? 1024 : 4096;
                k.prepare(sr, maxFrames, 1 + cycle);
                std::vector<float> oL(4096), oR(4096);
                const int sizes[] = {1, 17, 64, 128, 333, 512, 1024, maxFrames};
                size_t p = 0; int c = 0;
                gAllocs = 0; gCount = true;
                while (p < L.size()) {
                    const int n = (int)std::min<size_t>(L.size() - p, sizes[c++ % 8]);
                    k.process(&L[p], &R[p], oL.data(), oR.data(), n, 30 + c % 200, (double)p / sr * 2);
                    for (int i = 0; i < n; i++) { if (!std::isfinite(oL[i]) || !std::isfinite(oR[i])) finite = false; peak = std::max(peak, (double)std::fabs(oL[i])); }
                    p += n;
                }
                gCount = false; allocs += gAllocs;
            }
            const bool ok = finite && peak <= 1.0001 && allocs == 0;
            if (!ok) bad++;
            printf("%s %6.0f Hz extreme settings, odd blocks 1..4096, 3 re-prepares: peak %.3f, allocations in render %ld %s\n",
                   ok ? " ok " : "FAIL", sr, peak, allocs, finite ? "" : "NaN!");
        }
        printf("RATES failures: %d\n", bad);
        return bad ? 1 : 0;
    }

    if (mode == "bypass" && argc >= 3) {
        const double sr = atof(argv[2]);
        std::vector<float> L(size_t(sr * 8)), R; for (size_t i = 0; i < L.size(); i++) L[i] = (float)(0.3 * std::sin(2 * M_PI * 110 * i / sr)); R = L;
        InterstellarKernel k; k.setParameter(kParamMix, 1); k.prepare(sr, 256, 1);
        std::vector<float> oL(256), oR(256); double prev = 0, prev2 = 0, worstSwitch = 0, worstNormal = 0; int sinceSwitch = 1 << 30;
        for (size_t p = 0, b = 0; p + 256 <= L.size(); p += 256, b++) {
            if (b > 200 && b % 120 == 0) { k.setBypass(((b / 120) % 2) == 1); sinceSwitch = 0; }
            k.process(&L[p], &R[p], oL.data(), oR.data(), 256, 120);
            for (int i = 0; i < 256; i++, sinceSwitch++) {
                const double d2 = std::fabs(oL[i] - 2 * prev + prev2);
                if (b > 200) { if (sinceSwitch < 4) worstSwitch = std::max(worstSwitch, d2); else worstNormal = std::max(worstNormal, d2); }
                prev2 = prev; prev = oL[i];
            }
        }
        printf("BYPASS sr %.0f: worst 2nd-difference at a bypass switch %.4f, elsewhere %.4f (x%.1f)\n", sr, worstSwitch, worstNormal, worstSwitch / std::max(1e-9, worstNormal));
        return 0;
    }

    fprintf(stderr, "bad arguments\n");
    return 2;
}
