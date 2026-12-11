// Vektur Interstellar - real-time kernel that sits between the AUv3 wrapper and the DSP engine.
// - Parameter values live in atomics: any thread may write them, the render thread reads them.
// - The render thread rebuilds the engine's Params only when something changed (or the host tempo moved).
// - "Capture" is a momentary parameter: every 0 -> 1 edge starts a new capture.
// - 12 LFOs (two per screen) modulate that screen's dials. They run at control rate (once per slice of at most
//   kLfoSlice frames), synced to the host's beat position or free-running in Hz.
// Platform independent C++ so it can be unit-tested on any machine.
#pragma once
#include "InterstellarEngine.hpp"
#include "InterstellarParamIDs.hpp"
#include <atomic>
#include <cmath>
#include <vector>
#include <algorithm>
#if defined(__x86_64__) || defined(_M_X64) || defined(__i386__)
#include <xmmintrin.h>
#endif

namespace vi {

/// Flushes denormal (subnormal) floats to zero for the duration of a render call and restores the caller's mode.
/// Decaying reverb and resonator tails otherwise end in denormals, which are slow to process on some CPUs and keep
/// the output at ~1e-45 forever instead of reaching true silence.
struct ScopedFlushDenormals {
#if defined(__aarch64__)
    uint64_t saved;
    ScopedFlushDenormals() { uint64_t f; __asm__ __volatile__("mrs %0, fpcr" : "=r"(f)); saved = f; f |= (1ull << 24); __asm__ __volatile__("msr fpcr, %0" : : "r"(f)); }
    ~ScopedFlushDenormals() { __asm__ __volatile__("msr fpcr, %0" : : "r"(saved)); }
#elif defined(__x86_64__) || defined(_M_X64) || defined(__i386__)
    unsigned saved;
    ScopedFlushDenormals() { saved = _mm_getcsr(); _mm_setcsr(saved | 0x8040); }   // FTZ | DAZ
    ~ScopedFlushDenormals() { _mm_setcsr(saved); }
#else
    ScopedFlushDenormals() {}
#endif
    ScopedFlushDenormals(const ScopedFlushDenormals&) = delete;
    ScopedFlushDenormals& operator=(const ScopedFlushDenormals&) = delete;
};

static_assert(kNumLfos <= Telemetry::kMaxLfos, "telemetry too small");
static_assert(kNumBaseParams <= Telemetry::kMaxEffective, "telemetry too small");

class InterstellarKernel {
public:
    static constexpr int kLfoSlice = 64;   // control-rate step for LFOs (frames)

    InterstellarKernel() {
        for (int i = 0; i < kNumParams; i++) values_[i].store(kParamRanges[i].def, std::memory_order_relaxed);
        for (int i = 0; i < kNumParams; i++) mod_[i] = 0.f;
        dirty_.store(true);
    }

    // ---- any thread
    void setParameter(uint32_t address, float value) {
        if (address >= kNumParams) return;
        const ParamRange& r = kParamRanges[address];
        if (!(value == value)) value = r.def;
        value = value < r.min ? r.min : (value > r.max ? r.max : value);
        values_[address].store(value, std::memory_order_relaxed);
        dirty_.store(true, std::memory_order_release);
    }
    float getParameter(uint32_t address) const {
        return address < kNumParams ? values_[address].load(std::memory_order_relaxed) : 0.f;
    }
    void setBypass(bool b) { bypass_.store(b, std::memory_order_relaxed); }
    Telemetry& telemetry() { return telemetry_; }

    // ---- non real-time (allocateRenderResources / deallocate)
    void prepare(double sampleRate, int maxFrames, uint32_t seed = 0x5EED1u) {
        engine_.prepare(sampleRate, seed);
        sr_ = sampleRate;
        scratchL_.assign((size_t)std::max(1, maxFrames), 0.f);
        scratchR_.assign((size_t)std::max(1, maxFrames), 0.f);
        maxFrames_ = std::max(1, maxFrames);
        bypassStep_ = (float)(1.0 / std::max(1.0, 0.010 * sampleRate));        // 10 ms bypass crossfade
        bypassMix_ = bypass_.load(std::memory_order_relaxed) ? 1.f : 0.f;
        for (int l = 0; l < kNumLfos; l++) { lfo_[l] = Lfo{}; lfo_[l].rng = 0x9E3779B9u * (uint32_t)(l + 1); }
        lastBpm_ = -1; dirty_.store(true);
        rebuild(120.0);
    }
    void release() { /* buffers are reused; nothing to free on the render path */ }
    bool isPrepared() const { return engine_.isPrepared(); }

    // ---- render thread
    /// Process one slice. Pointers may alias (in-place). inR/outR may be null for mono.
    /// hostBpm <= 0: unknown (last tempo or 120 is used). hostBeat: beat position at the first frame, or NaN if unknown.
    void process(const float* inL, const float* inR, float* outL, float* outR, int frames, double hostBpm,
                 double hostBeat = NAN) {
        if (!engine_.isPrepared()) return;
        ScopedFlushDenormals noDenormals;
        if (hostBpm > 0 && std::fabs(hostBpm - lastBpm_) > 1e-6) dirty_.store(true, std::memory_order_relaxed);
        const double bpm = hostBpm > 0 ? hostBpm : (lastBpm_ > 0 ? lastBpm_ : 120.0);

        // Bypass crossfades over 10 ms each way. Once fully bypassed the engine is not run at all.
        const bool wantBypass = bypass_.load(std::memory_order_relaxed);
        const float bypassTarget = wantBypass ? 1.f : 0.f;
        if (wantBypass && bypassMix_ >= 1.f) {
            if (dirty_.exchange(false, std::memory_order_acquire)) rebuild(bpm);
            for (int i = 0; i < frames; i++) { const float l = inL ? inL[i] : 0.f; const float r = inR ? inR[i] : l; outL[i] = l; if (outR) outR[i] = r; }
            return;
        }
        int done = 0;
        while (done < frames) {
            const int n = std::min({frames - done, maxFrames_, kLfoSlice});
            const double beat = std::isfinite(hostBeat) ? hostBeat + done * bpm / 60.0 / sr_ : NAN;
            if (advanceLfos(n, bpm, beat)) dirty_.store(true, std::memory_order_relaxed);
            if (dirty_.exchange(false, std::memory_order_acquire)) rebuild(bpm);
            const float* il = inL ? inL + done : nullptr;
            const float* ir = inR ? inR + done : il;
            float* ol = outL + done;
            float* orr = outR ? outR + done : scratchR_.data();
            const bool fading = bypassMix_ != bypassTarget;
            if (fading)   // keep the dry slice: outputs may alias the inputs
                for (int i = 0; i < n; i++) { dryL_[i] = il ? il[i] : 0.f; dryR_[i] = ir ? ir[i] : dryL_[i]; }
            engine_.process(il, ir, ol, orr, n);
            if (!outR) for (int i = 0; i < n; i++) ol[i] = 0.5f * (ol[i] + orr[i]); // mono out: fold the stereo pad down
            if (fading) {
                for (int i = 0; i < n; i++) {
                    bypassMix_ = bypassTarget > bypassMix_ ? std::min(1.f, bypassMix_ + bypassStep_) : std::max(0.f, bypassMix_ - bypassStep_);
                    ol[i] += (dryL_[i] - ol[i]) * bypassMix_;
                    if (outR) orr[i] += (dryR_[i] - orr[i]) * bypassMix_;
                }
            }
            done += n;
        }
        engine_.publish(telemetry_);
        for (int l = 0; l < kNumLfos; l++) {
            telemetry_.lfoPhase[l].store((float)lfo_[l].phase, std::memory_order_relaxed);
            telemetry_.lfoValue[l].store((float)lfo_[l].value, std::memory_order_relaxed);
        }
        for (int a = 0; a < kNumBaseParams && a < Telemetry::kMaxEffective; a++)
            telemetry_.effective[a].store(effective_[a], std::memory_order_relaxed);
    }

private:
    struct Lfo { double phase = 0, value = 0, a = 0, b = 0; uint32_t rng = 1; };

    static int iround(float v) { return (int)std::lround(v); }
    double lfoRand(Lfo& l) { l.rng = l.rng * 1664525u + 1013904223u; return (l.rng / 4294967296.0) * 2.0 - 1.0; }

    /// Advances all LFOs by n frames and recomputes the modulation offsets. Returns true if any LFO is routed.
    bool advanceLfos(int n, double bpm, double beat) {
        bool any = false;
        for (int i = 0; i < kNumBaseParams; i++) mod_[i] = 0.f;
        for (int l = 0; l < kNumLfos; l++) {
            const int base = kNumBaseParams + l * kLfoFieldCount;
            auto P = [&](int f) { return values_[base + f].load(std::memory_order_relaxed); };
            const bool sync = P(kLfoSync) >= 0.5f;
            int div = iround(P(kLfoDiv)); div = std::max(0, std::min(kNumLfoDivs - 1, div));
            const int shape = iround(P(kLfoShape));
            const double beats = kLfoDivBeats[div];
            Lfo& s = lfo_[l];
            double ph;
            if (sync && std::isfinite(beat)) {
                const double c = beat / beats;
                ph = c - std::floor(c);                                   // locked to the host's bar grid
            } else {
                const double hz = sync ? (bpm / 60.0) / beats : std::max(0.0001, (double)P(kLfoRate));
                ph = s.phase + n * hz / sr_;
            }
            if (ph >= 1.0 || ph < s.phase - 0.5) { s.a = s.b; s.b = lfoRand(s); }   // new cycle (also catches host jumps)
            ph -= std::floor(ph);
            s.phase = ph;
            constexpr double kTwoPi = 6.283185307179586;
            switch (shape) {
                case 0: s.value = std::sin(kTwoPi * ph); break;                         // sine
                case 1: s.value = 1.0 - 4.0 * std::fabs(ph - 0.5); break;               // triangle
                case 2: s.value = 2.0 * ph - 1.0; break;                                // ramp up
                case 3: s.value = 1.0 - 2.0 * ph; break;                                // ramp down
                case 4: s.value = ph < 0.5 ? 1.0 : -1.0; break;                          // square
                case 5: s.value = s.b; break;                                           // random (sample & hold)
                default: s.value = s.a + (s.b - s.a) * 0.5 * (1.0 - std::cos(3.141592653589793 * ph)); break; // drift
            }
            const int dest = iround(P(kLfoDest));
            const float depth = P(kLfoDepth);
            const int screen = l / 2;
            if (dest >= 1 && dest <= kLfoDestCount[screen] && depth != 0.f) {
                const uint32_t addr = kLfoDestTable[screen][dest - 1];
                mod_[addr] += (float)(s.value * depth * 0.5);   // full depth sweeps the whole range around the dial
                any = true;
            }
        }
        if (any || modWasActive_) { modWasActive_ = any; return true; }
        return false;
    }

    void rebuild(double bpm) {
        lastBpm_ = bpm;
        // AU parameters are 32-bit floats (0.03 arrives as 0.0299999993). Snap to 6 decimals so the engine sees the
        // intended value - keeps native output identical to the web engine (e.g. predelay sample counts).
        auto v = [this](uint32_t a) {
            double x = values_[a].load(std::memory_order_relaxed);
            if (a < (uint32_t)kNumBaseParams && mod_[a] != 0.f) {
                const ParamRange& r = kParamRanges[a];
                x = std::min((double)r.max, std::max((double)r.min, x + mod_[a] * (r.max - r.min)));
            }
            x = std::round(x * 1e6) / 1e6;
            if (a < (uint32_t)kNumBaseParams && a < (uint32_t)Telemetry::kMaxEffective) effective_[a] = (float)x;
            return x;
        };
        Params p;
        p.source = iround((float)v(kParamSource));
        p.freeze = v(kParamFreeze) >= 0.5;
        const bool cap = v(kParamCapture) >= 0.5;
        if (cap && !lastCaptureGate_) captureCount_++;
        lastCaptureGate_ = cap;
        p.capture = captureCount_;
        p.captureLen = v(kParamCaptureLen);
        p.span = v(kParamSpan);
        p.tonal = v(kParamTonal);
        p.band[0] = v(kParamBand1); p.band[1] = v(kParamBand2); p.band[2] = v(kParamBand3);
        p.band[3] = v(kParamBand4); p.band[4] = v(kParamBand5); p.band[5] = v(kParamBand6);
        p.segments = iround((float)v(kParamSegments));
        p.segSync = v(kParamSegSync) >= 0.5;
        int div = iround((float)v(kParamSegDiv)); div = div < 0 ? 0 : (div >= kNumDivisions ? kNumDivisions - 1 : div);
        p.segDivBeats = kDivisionBeats[div];
        p.segTime = v(kParamSegTime);
        p.segOrder = iround((float)v(kParamSegOrder));
        p.stretch = v(kParamStretch);
        p.bloom = v(kParamBloom);
        p.density = v(kParamDensity);
        p.life = v(kParamLife);
        p.pitchUp = std::round(v(kParamPitchUp));
        p.upProb = v(kParamUpProb);
        p.pitchDown = std::round(v(kParamPitchDown));
        p.downProb = v(kParamDownProb);
        p.body = v(kParamBody);
        p.particles = v(kParamParticles);
        p.spread = v(kParamSpread);
        p.snap = iround((float)v(kParamSnap));
        p.scale = iround((float)v(kParamScale));
        p.key = iround((float)v(kParamKey)) - 1;       // 0 = auto -> -1
        p.resonance = v(kParamResonance);
        p.ring = v(kParamRing);
        p.strum = v(kParamStrum);
        p.resTune = iround((float)v(kParamResTune));
        p.evolve = v(kParamEvolve);
        p.drift = v(kParamDrift);
        p.space = v(kParamSpace);
        p.size = v(kParamSize);
        p.decay = v(kParamDecay);
        p.predelay = v(kParamPredelay);
        p.damp = v(kParamDamp);
        p.revMod = v(kParamRevMod);
        p.width = v(kParamWidth);
        p.shimmer = v(kParamShimmer);
        p.revFreeze = v(kParamRevFreeze) >= 0.5;
        p.character = v(kParamCharacter);
        p.mix = v(kParamMix);
        p.level = v(kParamLevel);
        p.quality = iround((float)v(kParamQuality));
        p.bpm = bpm;
        engine_.setParams(p);
    }

    InterstellarEngine engine_;
    Telemetry telemetry_;
    std::atomic<float> values_[kNumParams];
    float mod_[kNumParams];
    float effective_[Telemetry::kMaxEffective] = {};
    Lfo lfo_[kNumLfos];
    bool modWasActive_ = false;
    float bypassMix_ = 0.f, bypassStep_ = 1.f / 480.f;        // 0 = processing, 1 = bypassed
    float dryL_[kLfoSlice] = {}, dryR_[kLfoSlice] = {};
    std::atomic<bool> dirty_{true}, bypass_{false};
    std::vector<float> scratchL_, scratchR_;
    int maxFrames_ = 4096;
    double sr_ = 48000;
    double lastBpm_ = -1;
    bool lastCaptureGate_ = false;
    int captureCount_ = 0;
};

} // namespace vi
