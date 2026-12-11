// Vektur Interstellar - spectral particle ambient FX engine.
// Native C++ port of the Vektur Vortex "Interstellar" FX stage (web AudioWorklet), sample for sample.
//
// Signal flow:
//   rolling / captured source buffer -> clocked segments (chop / loop / stretch) -> FFT frame
//   -> tonal extraction + 6 analysis bands -> pitched particles (key-snapped up / down)
//   -> random-phase overlap-add (decorrelated L/R) -> tuned resonators -> 8-line FDN reverb with shimmer.
// The per-hop frame work is split into small jobs spread across the hop so no single audio callback carries a large
// chunk of it (FFT levels, bin ranges). Job order and arithmetic are those of the original stages, and the
// time-sensitive final stage keeps its original sample position, so the output is unchanged.
//
// Real-time rules: prepare() allocates everything (including the tables for all three Quality settings, so
// switching Quality while playing costs nothing). process() never allocates, locks or does I/O.
#pragma once
#include <cstdint>
#include <cmath>
#include <vector>
#include <array>
#include <atomic>

namespace vi {

struct Params {
    int    source = 0;          // 0 live, 1 capture
    bool   freeze = false;
    int    capture = 0;         // counter: every change starts a new capture
    double captureLen = 4, span = 8, tonal = 0.5;
    double band[6] = {0, 0, 0, 0, 0, 0};
    int    segments = 4;
    bool   segSync = false;
    double segDivBeats = 4;     // beats per segment when synced
    double segTime = 4;
    int    segOrder = 0;        // forward, reverse, random, walk, pingpong
    double stretch = 8, bloom = 0.5;
    double density = 0.5, life = 6, pitchUp = 12, upProb = 0.4, pitchDown = 12, downProb = 0.3;
    double body = 0.7, particles = 0.8, spread = 0.8;
    int    snap = 0;            // key, fifths, free
    int    scale = 0;           // auto, major, minor, dorian, lydian, pentMajor, pentMinor, whole
    int    key = -1;            // -1 auto, 0..11
    double resonance = 0.3, ring = 3, strum = 0.3;
    int    resTune = 0;         // segment, key, fifths
    double evolve = 0.4, drift = 0.4;
    double space = 0.5, size = 0.6, decay = 0.6, predelay = 0.03, damp = 0.4;
    double revMod = 0.4, width = 0.8, shimmer = 0.2;
    bool   revFreeze = false;
    double character = 0, mix = 1, level = 0, bpm = 120;
    int    quality = 1;         // eco, normal, lush
};

/// Lock-free snapshot the UI / visuals read while audio runs. Torn reads are harmless (visual only).
struct Telemetry {
    static constexpr int kMaxParticles = 36;
    std::atomic<float> inLevel{0}, outLevel{0}, wetLevel{0};
    std::atomic<float> chroma[12];
    std::atomic<int>   hasKey{0}, root{0}, minor{0}, segIndex{0}, segments{4}, active{0};
    std::atomic<float> phase{0}, bpm{120};
    std::atomic<float> pPhase[kMaxParticles], pGain[kMaxParticles], pSemis[kMaxParticles], pPan[kMaxParticles];
    std::atomic<int>   pBand[kMaxParticles], pAlive[kMaxParticles];
    std::atomic<uint32_t> counter{0};
    std::atomic<uint32_t> recoveries{0};   // times the engine reset itself after non-finite internal state
    // written by the kernel: LFO state and the modulated ("effective") value of every main parameter
    static constexpr int kMaxLfos = 12, kMaxEffective = 64;
    std::atomic<float> lfoPhase[kMaxLfos], lfoValue[kMaxLfos], effective[kMaxEffective];
    Telemetry() {
        for (auto& c : chroma) c.store(0);
        for (int i = 0; i < kMaxLfos; ++i) { lfoPhase[i] = 0; lfoValue[i] = 0; }
        for (auto& e : effective) e.store(0);
        for (int i = 0; i < kMaxParticles; ++i) { pPhase[i] = 0; pGain[i] = 0; pSemis[i] = 0; pPan[i] = 0; pBand[i] = 0; pAlive[i] = 0; }
    }
};

class InterstellarEngine {
public:
    void prepare(double sampleRate, uint32_t seed = 1);
    bool isPrepared() const { return prepared_; }
    void reset();
    void setParams(const Params& p);
    const Params& params() const { return P; }
    /// inR may equal inL (mono). outL/outR may alias inL/inR (in-place safe).
    void process(const float* inL, const float* inR, float* outL, float* outR, int n);
    /// Render thread only: copy current state into the lock-free telemetry block.
    void publish(Telemetry& t);

private:
    struct Particle { bool alive = false; int band = 0; double ratio = 1, gain = 1, pan = 0, age = 0, life = 1, cents = 0, centsT = 0; };
    struct Shifter { int len = 0; std::vector<float> buf; int pos = 0; double ph = 0, lp = 0; };

    // helpers
    static double c01(double v) { return v < 0 ? 0 : (v > 1 ? 1 : v); }
    static double cl(double v, double lo, double hi) { return v < lo ? lo : (v > hi ? hi : v); }
    static double sm01(double t) { t = c01(t); return t * t * (3 - 2 * t); }
    static double limit(double x);
    double rnd() { rngS = rngS * 1664525u + 1013904223u; return rngS / 4294967296.0; }
    void fftBitrev();
    void fftLevel(int len, bool inverse);

    // reverb
    void rvPrepare();
    void ouNew(Shifter& o);
    void ouReset(Shifter& o);
    double ouTap(const Shifter& o, double d) const;
    double ouTick(Shifter& o, double x);
    void rvReset();
    void rvSet(double size, double decay, double predelay, double damp, double mod, double width, double shimmer, bool freeze);
    void rvCoefs();
    float rvAllpass(int c, float x);
    void rvTick(float xl, float xr);

    // framework
    void configureQuality(int q);
    void writeInput(float x);
    void handleCapture();
    void startCapture();
    void region(int& start, int& len) const;
    double segPeriodSamples() const;
    double clockPhase() const;
    static const int* scaleSet(int type, int& count);
    int resolvedScale() const { return P.scale > 0 ? P.scale : (detMinor ? 2 : 1); }
    int resolvedRoot() const { return P.key >= 0 ? P.key % 12 : detRoot; }
    int overlap(int type, int n) const;
    double pickInterval(double range);
    void spawn(Particle& q, bool stagger);
    int stageCount() const { return 7 + nPart + 4; }
    void buildJobs();
    void scheduleHop();
    void runDueStages();
    static void charOffsets(double c, double o[6]);
    void runJob(int jn);
    void stageBegin();
    void particleStage(int i);
    void buildSpectrum(int k0, int k1);
    void stageFinalise();
    void recover();
    void updateKey(int H);
    void updateResonators();

    bool prepared_ = false;
    double sr = 48000;
    uint32_t rngS = 1;
    int maxN = 8192;
    static constexpr int kB = 6, kMaxP = 36, kMaxR = 16;

    std::vector<float> buf; int bufLen = 0;
    std::vector<double> twr, twi, twiInv;          // FFT twiddles laid out per level: [half + j]
    std::vector<double> re, im, mag, S, sm, S2, pref, accL, accR;
    // Per-Quality tables, built once in prepare(). configureQuality() only points at them.
    struct QTables {
        int N = 0;
        std::vector<int32_t> rev;
        std::vector<double> win, lf;
        std::array<std::vector<double>, 6> W;
        int kLo[6]{}, kHi[6]{};
    };
    QTables qt[3];
    const int32_t* rev_ = nullptr;
    const double* winA = nullptr;
    const double* winS = nullptr;
    const double* lf = nullptr;
    const double* W[6] = {};
    std::vector<float> olaL, olaR;
    int kLo[6]{}, kHi[6]{}; double bandE[6]{}, bg[6]{};
    double walk[12]{}, chroma[12]{};
    Particle pt[kMaxP];
    double rc[kMaxR]{}, rs[kMaxR]{}, rf[kMaxR]{}, rt[kMaxR]{}, rg[kMaxR]{}, rgT[kMaxR]{}, rr[kMaxR]{}, rcos[kMaxR]{}, rsin[kMaxR]{}, rnorm[kMaxR]{};
    Params P;
    int quality = 1;
    int detRoot = 0; bool detMinor = false, hasKey = false; double keyScore = 0; int keyCtr = 0;
    double resGain = 0, resAgc = 0, eP = 0, eR = 0; bool resOn = false;
    double mixS = 1, levelS = 1, spaceS = 0.5;
    // De-zippering of values that are only updated once per hop (~10 ms one-pole). They snap to their targets on
    // the first hop after a reset, so static settings behave exactly as before; only changes are smoothed.
    double smA = 0.002, smA32 = 0.062, smDecay32 = 0.013;
    double resGainS = 0, rvShimS = 0, rvWidthS = 1, rvModS = 3, rvDecayS = 0.6, rvDampS = 0.4;
    bool smoothInit = false;
    int preCur = 0, preNext = 0, preFade = 0, preFadeLen = 480;   // predelay changes crossfade between two taps
    uint32_t recoveries = 0;

    // reverb state
    int rvMaxLen = 0;
    std::array<std::vector<float>, 8> rvLine; int rvWp[8]{}; double rvLp[8]{}, rvPh[8]{}, rvBase[8]{}, rvRate[8]{}, rvG[8]{};
    int apLen[2][4]{}; std::array<std::array<std::vector<float>, 4>, 2> apBuf; int apPos[2][4]{};
    int preMax = 0; std::array<std::vector<float>, 2> pre; int prePos = 0;
    Shifter shIn, shTail;
    double sizeS = 1, sizeT = 1.32, rvDecay = 0.6, preSamp = 0, rvDamp = 0.4, dampA = 0.5, rvMod = 3, rvWidth = 1, rvShim = 0, fbS = 0, inS = 1;
    bool rvFreeze = false; uint32_t rvCtr = 0;
    float rvOutL = 0, rvOutR = 0;

    // frame state
    int N = 4096, hop = 1024, Dl = 512, olaN = 4608, nPart = 20, nRes = 12;
    int w = 0, written = 0, recLen = 0; bool capturing = false; int lastCapture = 0; bool autoCaptured = false; int capLenSamp = 0;
    int rd = 0, hopCtr = 0; double clockAcc = 0; int segIdx = 0, segDir = 1; double pos = 0;
    bool initParticles = true;
    // job schedule (see buildJobs)
    enum JobKind : uint8_t { kJBegin, kJBitrev, kJLevel, kJTonal, kJBloom, kJTilt, kJBandKey, kJBody, kJBodyEnd,
                             kJParticle, kJBuild, kJOla, kJFinal };
    struct Job { JobKind kind; bool inverse; int a, b; };
    static constexpr int kMaxJobs = 320;
    Job jobs[kMaxJobs]; int jobOff[kMaxJobs]{}; int nJobs = 0, job = 0;
    bool frameValid = false;
    double evo = 0, drf = 0, tilt = 0, form = 0, tonAdd = 0, shAdd = 0, dampAdd = 0, resAdd = 0;
    int wrBase = 0, active = 0; double pl = 0;

    // telemetry accumulators (render thread only)
    double inAcc = 0, outAcc = 0, wetAcc = 0; int accN = 0;
    float lastIn = 0, lastOut = 0, lastWet = 0;
};

} // namespace vi
