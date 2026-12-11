// Vektur Interstellar - spectral particle ambient FX engine (see InterstellarEngine.hpp).
#include "InterstellarEngine.hpp"
#include <algorithm>
#include <cstring>

namespace vi {

static constexpr double kPi = 3.14159265358979323846;

// ------------------------------------------------------------------ setup
void InterstellarEngine::prepare(double sampleRate, uint32_t seed) {
    sr = sampleRate;
    rngS = seed ? seed : 1;
    maxN = sr >= 88000 ? 16384 : 8192;
    bufLen = (int)std::ceil(20 * sr) + 8;
    buf.assign(bufLen, 0.f);
    const int M = maxN, H2 = M / 2 + 3;
    // Twiddles stored contiguously per FFT level ([half + j]); values are exactly the original cs/sn table entries.
    twr.assign(M, 0); twi.assign(M, 0); twiInv.assign(M, 0);
    for (int len = 2; len <= M; len <<= 1) {
        const int half = len >> 1, step = M / len;
        for (int j = 0; j < half; j++) {
            const int i = j * step;
            twr[half + j] = std::cos(2 * kPi * i / M);
            twi[half + j] = -std::sin(2 * kPi * i / M);
            twiInv[half + j] = -twi[half + j];
        }
    }
    re.assign(M, 0); im.assign(M, 0);
    mag.assign(H2, 0); S.assign(H2, 0); sm.assign(H2, 0); S2.assign(H2, 0); pref.assign(H2 + 1, 0);
    accL.assign(H2, 0); accR.assign(H2, 0);
    // Quality tables for Eco / Normal / Lush, so a Quality change on the render thread is just a pointer switch.
    for (int q = 0; q < 3; q++) {
        QTables& T = qt[q];
        const int Nq = (q == 0 ? 2048 : q == 1 ? 4096 : 8192) * (maxN == 16384 ? 2 : 1), H = Nq / 2;
        T.N = Nq;
        T.rev.assign(Nq, 0); T.win.assign(Nq, 0); T.lf.assign(H2, 0);
        for (auto& v : T.W) v.assign(H2, 0);
        int bits = 0; while ((1 << bits) < Nq) bits++;
        for (int i = 0; i < Nq; i++) { int r = 0; for (int b = 0; b < bits; b++) if (i & (1 << b)) r |= 1 << (bits - 1 - b); T.rev[i] = r; }
        for (int n = 0; n < Nq; n++) T.win[n] = 0.5 - 0.5 * std::cos(2 * kPi * n / Nq);
        for (int k = 0; k <= H; k++) T.lf[k] = k > 0 ? std::log2(k * sr / Nq / 1000.0) : -10.0;
        const double edges[5] = {150, 500, 1500, 3500, 8000};
        for (int b = 0; b < 6; b++) { T.kLo[b] = H; T.kHi[b] = 0; }
        double wv[6];
        for (int k = 0; k <= H; k++) {
            const double fq = std::max(1.0, k * sr / Nq); double sum = 0;
            for (int b = 0; b < 6; b++) {
                const double lo = b == 0 ? 0.0 : 1.0 - sm01((std::log2(edges[b - 1]) - std::log2(fq)) / 0.7 + 0.5);
                const double hi = b == 5 ? 1.0 : sm01((std::log2(edges[b]) - std::log2(fq)) / 0.7 + 0.5);
                wv[b] = (b == 0 ? 1.0 : lo) * hi; sum += wv[b];
            }
            for (int b = 0; b < 6; b++) {
                T.W[b][k] = sum > 0 ? wv[b] / sum : 0;
                if (T.W[b][k] > 1e-4) { if (k < T.kLo[b]) T.kLo[b] = k; if (k > T.kHi[b]) T.kHi[b] = k; }
            }
        }
    }
    olaL.assign(M + M / 8 + 8, 0.f); olaR.assign(M + M / 8 + 8, 0.f);
    smA = 1.0 - std::exp(-1.0 / (0.010 * sr));          // ~10 ms de-zipper
    smA32 = 1.0 - std::pow(1.0 - smA, 32.0);             // same time constant, applied every 32 samples
    smDecay32 = 1.0 - std::exp(-32.0 / (0.050 * sr));    // reverb decay glides slower (50 ms): its loop gain steps every 32 samples
    preFadeLen = std::max(16, (int)std::lround(0.010 * sr));
    resGainS = 0; recoveries = 0;
    for (auto& q : pt) q = Particle{};
    for (int i = 0; i < kMaxR; i++) { rc[i] = rs[i] = rg[i] = rgT[i] = rr[i] = rcos[i] = rsin[i] = rnorm[i] = 0; rf[i] = 220; rt[i] = 220; }
    for (int i = 0; i < 12; i++) { walk[i] = 0; chroma[i] = 0; }
    P = Params{}; quality = 1;
    detRoot = 0; detMinor = false; hasKey = false; keyScore = 0; keyCtr = 0;
    resGain = 0; resAgc = 0; eP = 0; eR = 0; resOn = false; mixS = 1; levelS = 1; spaceS = 0.5;
    active = 0; pl = 0;
    rvPrepare();
    configureQuality(1);
    reset();
    prepared_ = true;
}

void InterstellarEngine::setParams(const Params& p) {
    P = p;
    if (p.quality != quality) configureQuality(p.quality);
}

double InterstellarEngine::limit(double x) {
    if (!(x == x)) return 0;
    const double a = std::fabs(x);
    if (a <= 0.8) return x;
    const double y = 0.8 + 0.2 * std::tanh((a - 0.8) / 0.2);
    return x < 0 ? -y : y;
}

// Radix-2 FFT, run as separate jobs: one bit-reversal pass, then one job per butterfly level.
void InterstellarEngine::fftBitrev() {
    const int n = N;
    double* R = re.data(); double* I = im.data();
    for (int i = 0; i < n; i++) { const int j = rev_[i]; if (i < j) { std::swap(R[i], R[j]); std::swap(I[i], I[j]); } }
}

void InterstellarEngine::fftLevel(int len, bool inverse) {
    const int n = N, half = len >> 1;
    double* R = re.data(); double* I = im.data();
    const double* WR = twr.data() + half;
    const double* WI = (inverse ? twiInv : twi).data() + half;
    for (int i = 0; i < n; i += len)
        for (int j = 0; j < half; j++) {
            const double wr = WR[j], wi = WI[j];
            const int a = i + j, b = a + half;
            const double vr = R[b] * wr - I[b] * wi, vi = R[b] * wi + I[b] * wr;
            R[b] = R[a] - vr; I[b] = I[a] - vi; R[a] += vr; I[a] += vi;
        }
}

// ------------------------------------------------------------------ reverb (8-line FDN + octave-up shimmer)
void InterstellarEngine::rvPrepare() {
    const int L = 8;
    rvMaxLen = (int)std::ceil(0.16 * sr) + 32;
    const double ms[8] = {29.7, 37.1, 41.1, 43.7, 53.3, 61.3, 67.9, 73.1};
    const double rate[8] = {0.11, 0.17, 0.23, 0.29, 0.13, 0.19, 0.31, 0.37};
    for (int i = 0; i < L; i++) {
        rvLine[i].assign(rvMaxLen, 0.f); rvWp[i] = 0; rvLp[i] = 0; rvG[i] = 0;
        rvPh[i] = std::fmod(i * 0.173, 1.0); rvBase[i] = ms[i] * sr / 1000.0; rvRate[i] = rate[i] / sr;
    }
    const double ap[4] = {5.1, 7.7, 11.3, 16.9};
    for (int c = 0; c < 2; c++)
        for (int j = 0; j < 4; j++) {
            const int len = std::max(2, (int)std::floor(ap[j] * sr / 1000.0 * (c ? 1.07 : 1.0)));
            apLen[c][j] = len; apBuf[c][j].assign(len + 1, 0.f); apPos[c][j] = 0;
        }
    preMax = (int)std::ceil(0.4 * sr) + 8;
    pre[0].assign(preMax, 0.f); pre[1].assign(preMax, 0.f); prePos = 0;
    ouNew(shIn); ouNew(shTail);
    sizeS = 1; sizeT = 1.32; rvDecay = 0.6; preSamp = 0; rvDamp = 0.4; dampA = 0.5; rvMod = 3; rvWidth = 1; rvShim = 0;
    fbS = 0; inS = 1; rvFreeze = false; rvCtr = 0;
    rvDecayS = rvDecay; rvDampS = rvDamp; rvModS = rvMod; rvWidthS = rvWidth; rvShimS = rvShim;
    preCur = 0; preNext = 0; preFade = 0;
}

void InterstellarEngine::ouNew(Shifter& o) {
    o.len = (int)std::ceil(0.1 * sr); o.buf.assign(o.len + 4, 0.f); o.pos = 0; o.ph = 0; o.lp = 0;
}
void InterstellarEngine::ouReset(Shifter& o) { std::fill(o.buf.begin(), o.buf.end(), 0.f); o.pos = 0; o.ph = 0; o.lp = 0; }

double InterstellarEngine::ouTap(const Shifter& o, double d) const {
    double r = o.pos - d; const int n = o.len + 4;
    while (r < 0) r += n;
    const int i0 = (int)r; const double f = r - i0; const int i1 = i0 + 1 >= n ? 0 : i0 + 1;
    return o.buf[i0] * (1 - f) + o.buf[i1] * f;
}

double InterstellarEngine::ouTick(Shifter& o, double x) {
    o.buf[o.pos] = (float)x; const double Wd = o.len - 2;
    o.ph -= 1.0 / Wd; if (o.ph < 0) o.ph += 1.0;
    double p2 = o.ph + 0.5; if (p2 >= 1) p2 -= 1;
    const double y = ouTap(o, o.ph * Wd) * std::sin(kPi * o.ph) + ouTap(o, p2 * Wd) * std::sin(kPi * p2);
    if (++o.pos >= o.len + 4) o.pos = 0;
    o.lp += (y - o.lp) * 0.45;
    return o.lp;
}

void InterstellarEngine::rvReset() {
    for (int i = 0; i < 8; i++) { std::fill(rvLine[i].begin(), rvLine[i].end(), 0.f); rvLp[i] = 0; rvWp[i] = 0; }
    for (int c = 0; c < 2; c++) { std::fill(pre[c].begin(), pre[c].end(), 0.f); for (int j = 0; j < 4; j++) std::fill(apBuf[c][j].begin(), apBuf[c][j].end(), 0.f); }
    ouReset(shIn); ouReset(shTail); rvCtr = 0; fbS = 0; inS = 1; preFade = 0;
}

void InterstellarEngine::rvSet(double size, double decay, double predelay, double damp, double mod, double width, double shimmer, bool freeze) {
    sizeT = 0.6 + 1.2 * c01(size); rvDecay = c01(decay); preSamp = cl(predelay, 0, 0.35) * sr; rvDamp = c01(damp);
    rvMod = c01(mod) * 8.0; rvWidth = cl(width, 0, 1.5); rvShim = c01(shimmer); rvFreeze = freeze;
}

void InterstellarEngine::rvCoefs() {
    rvDecayS += (rvDecay - rvDecayS) * smDecay32;
    rvDampS += (rvDamp - rvDampS) * smA32;
    const double rt60 = 0.5 + rvDecayS * rvDecayS * 30.0;
    for (int i = 0; i < 8; i++) { const double len = rvBase[i] * sizeS / sr; rvG[i] = rvFreeze ? 0.99995 : std::pow(10.0, -3.0 * len / rt60); }
    const double fc = 16000.0 * (1 - rvDampS) + 700.0 * rvDampS;
    dampA = 1.0 - std::exp(-2 * kPi * fc / sr);
}

float InterstellarEngine::rvAllpass(int c, float x) {
    for (int j = 0; j < 4; j++) {
        float* b = apBuf[c][j].data(); const int len = apLen[c][j]; const int p = apPos[c][j];
        const float d = b[p];
        const float y = (-0.6f * x) + d;
        b[p] = x + (0.6f * y);
        apPos[c][j] = (p + 1 >= len) ? 0 : p + 1;
        x = y;
    }
    return x;
}

void InterstellarEngine::rvTick(float xl, float xr) {
    const int L = 8;
    if ((rvCtr++ & 31) == 0) rvCoefs();
    rvShimS += (rvShim - rvShimS) * smA;
    rvWidthS += (rvWidth - rvWidthS) * smA;
    rvModS += (rvMod - rvModS) * smA;
    sizeS += (sizeT - sizeS) * 0.0004;
    fbS += ((rvFreeze ? 1.0 : 0.0) - fbS) * 0.0004;
    inS += ((rvFreeze ? 0.0 : 1.0) - inS) * 0.0004;
    pre[0][prePos] = xl; pre[1][prePos] = xr;
    // Predelay: a changed delay crossfades from the old tap to the new one instead of jumping (no click).
    const int preTgt = (int)preSamp;
    if (preFade == 0 && preTgt != preCur) { preNext = preTgt; preFade = 1; }
    int rp = prePos - preCur; if (rp < 0) rp += preMax;
    float il = pre[0][rp], ir = pre[1][rp];
    if (preFade > 0) {
        int rp2 = prePos - preNext; if (rp2 < 0) rp2 += preMax;
        const float g = (float)preFade / (float)preFadeLen;
        il = il + (pre[0][rp2] - il) * g; ir = ir + (pre[1][rp2] - ir) * g;
        if (++preFade > preFadeLen) { preCur = preNext; preFade = 0; }
    }
    if (++prePos >= preMax) prePos = 0;
    il = (float)(il * inS); ir = (float)(ir * inS);
    {
        const double sI = ouTick(shIn, 0.5 * ((double)il + (double)ir)) * rvShimS * 0.8 * inS;
        const float fs = (float)sI; il = il + fs; ir = ir + fs;
    }
    il = rvAllpass(0, il); ir = rvAllpass(1, ir);
    double v[8];
    for (int i = 0; i < L; i++) {
        rvPh[i] += rvRate[i]; if (rvPh[i] >= 1) rvPh[i] -= 1;
        const double d = cl(rvBase[i] * sizeS + rvModS * std::sin(2 * kPi * rvPh[i]), 2.0, rvMaxLen - 4);
        double rpos = rvWp[i] - d; if (rpos < 0) rpos += rvMaxLen;
        const int i0 = (int)rpos; const double fr = rpos - i0; const int i1 = i0 + 1 >= rvMaxLen ? 0 : i0 + 1;
        const double s = rvLine[i][i0] * (1 - fr) + rvLine[i][i1] * fr;
        rvLp[i] += (s - rvLp[i]) * (rvFreeze ? 1.0 : dampA);
        v[i] = rvLp[i] * rvG[i];
    }
    for (int s = 1; s < L; s <<= 1)
        for (int i = 0; i < L; i += s << 1)
            for (int j = i; j < i + s; j++) { const double a = v[j], b = v[j + s]; v[j] = a + b; v[j + s] = a - b; }
    const double nrm = 0.35355339059327373; double sl = 0, srr = 0;
    for (int i = 0; i < L; i++) { v[i] *= nrm; if (i & 1) srr += v[i]; else sl += v[i]; }
    const double tail = ouTick(shTail, 0.5 * (sl + srr)) * rvShimS * 0.35;
    for (int i = 0; i < L; i++) {
        const double inj = ((i & 1) ? (double)ir : (double)il) * 0.5;
        double wv = v[i] + inj; if (!(wv == wv)) wv = 0; if (wv > 8) wv = 8; if (wv < -8) wv = -8;
        rvLine[i][rvWp[i]] = (float)wv; if (++rvWp[i] >= rvMaxLen) rvWp[i] = 0;
    }
    const double m = 0.5 * (sl + srr) + tail, sd = 0.5 * (sl - srr);
    rvOutL = (float)((m + sd * rvWidthS) * 0.5); rvOutR = (float)((m - sd * rvWidthS) * 0.5);
}

// ------------------------------------------------------------------ quality / reset
void InterstellarEngine::configureQuality(int q) {
    quality = q < 0 ? 0 : (q > 2 ? 2 : q);
    const QTables& T = qt[quality];
    N = T.N;
    hop = N / 4; Dl = hop / 2; olaN = N + Dl;
    nPart = quality == 0 ? 10 : quality == 1 ? 20 : 36;
    nRes = quality == 0 ? 6 : quality == 1 ? 12 : 16;
    rev_ = T.rev.data(); winA = T.win.data(); winS = T.win.data(); lf = T.lf.data();
    for (int b = 0; b < 6; b++) { W[b] = T.W[b].data(); kLo[b] = T.kLo[b]; kHi[b] = T.kHi[b]; }
    std::fill(olaL.begin(), olaL.end(), 0.f); std::fill(olaR.begin(), olaR.end(), 0.f);
    rd = 0; hopCtr = 0; std::fill(sm.begin(), sm.end(), 0.0);
    initParticles = true; buildJobs(); scheduleHop();
}

void InterstellarEngine::reset() {
    std::fill(buf.begin(), buf.end(), 0.f); w = 0; written = 0; recLen = 0; capturing = false; lastCapture = 0; autoCaptured = false; capLenSamp = 0;
    std::fill(olaL.begin(), olaL.end(), 0.f); std::fill(olaR.begin(), olaR.end(), 0.f);
    rd = 0; hopCtr = 0; clockAcc = 0; segIdx = 0; segDir = 1; pos = 0;
    std::fill(sm.begin(), sm.end(), 0.0); for (auto& q : pt) q.alive = false;
    for (int i = 0; i < kMaxR; i++) { rc[i] = 0; rs[i] = 0; }
    for (int b = 0; b < 6; b++) bandE[b] = 1e-6;
    rvReset(); mixS = P.mix; levelS = 1; initParticles = true; smoothInit = false; scheduleHop();
}

// Last-resort safety net: if internal state ever became non-finite, start clean instead of going silent for good.
// (Inputs are sanitised in process(), so this is not expected to trigger; Telemetry::recoveries counts it.)
void InterstellarEngine::recover() {
    reset();
    eP = eR = resAgc = 0; resGainS = 0;
    for (int i = 0; i < kMaxR; i++) rg[i] = 0;
    for (int i = 0; i < 12; i++) chroma[i] = 0;
    recoveries++;
}

// ------------------------------------------------------------------ input / capture / region
void InterstellarEngine::writeInput(float x) {
    bool write = true;
    if (P.source == 0) { if (P.freeze) write = false; } else write = capturing;
    if (!write) return;
    buf[w] = x; if (++w >= bufLen) w = 0; if (written < bufLen) written++;
    if (P.source == 1 && capturing) { recLen++; if (recLen >= capLenSamp) capturing = false; }
}

void InterstellarEngine::handleCapture() {
    if (P.source != 1) { autoCaptured = false; return; }
    if (P.capture != lastCapture || (!autoCaptured && recLen == 0 && !capturing)) { lastCapture = P.capture; autoCaptured = true; startCapture(); }
}

void InterstellarEngine::startCapture() {
    capLenSamp = (int)cl(P.captureLen * sr, 0.25 * sr, 16.0 * sr);
    capturing = true; recLen = 0; w = 0; written = 0; std::fill(buf.begin(), buf.end(), 0.f); pos = 0;
}

void InterstellarEngine::region(int& start, int& len) const {
    if (P.source == 1) { start = 0; len = std::min(recLen, bufLen); return; }
    len = (int)std::min(cl(P.span, 1, 16) * sr, (double)written);
    start = w - len; if (start < 0) start += bufLen;
}

double InterstellarEngine::segPeriodSamples() const {
    const double s = P.segSync ? (60.0 / cl(P.bpm, 20, 400)) * P.segDivBeats : cl(P.segTime, 0.25, 16.0);
    return s * sr;
}
double InterstellarEngine::clockPhase() const {
    const double period = std::max(segPeriodSamples(), (double)hop);
    return cl(clockAcc / period, 0, 1);
}

// ------------------------------------------------------------------ scales / intervals
const int* InterstellarEngine::scaleSet(int type, int& count) {
    static const int maj[] = {0, 2, 4, 5, 7, 9, 11}, mnr[] = {0, 2, 3, 5, 7, 8, 10}, dor[] = {0, 2, 3, 5, 7, 9, 10},
                     lyd[] = {0, 2, 4, 6, 7, 9, 11}, pmj[] = {0, 2, 4, 7, 9}, pmn[] = {0, 3, 5, 7, 10}, whl[] = {0, 2, 4, 6, 8, 10};
    switch (type) {
        case 2: count = 7; return mnr;
        case 3: count = 7; return dor;
        case 4: count = 7; return lyd;
        case 5: count = 5; return pmj;
        case 6: count = 5; return pmn;
        case 7: count = 6; return whl;
        default: count = 7; return maj;
    }
}

int InterstellarEngine::overlap(int type, int n) const {
    int cnt; const int* sc = scaleSet(type, cnt);
    bool inn[12] = {}; for (int i = 0; i < cnt; i++) inn[sc[i]] = true;
    int o = 0; for (int i = 0; i < cnt; i++) { const int m = (((sc[i] + n) % 12) + 12) % 12; if (inn[m]) o++; }
    return o;
}

double InterstellarEngine::pickInterval(double range) {
    if (range <= 0.001) return 0;
    const int maxNn = (int)std::floor(range + 1e-9);
    if (P.snap == 2) return rnd() * range;
    if (maxNn < 1) return 0;
    double wts[48]; int nn[48]; int c = 0; double tot = 0;
    const int type = resolvedScale(); int cnt; scaleSet(type, cnt);
    for (int s = 1; s <= maxNn && c < 48; s++) {
        double wt;
        if (P.snap == 1) { const int m = s % 12; wt = m == 0 ? 1.5 : m == 7 ? 1.0 : m == 5 ? 0.6 : 0.0; }
        else { const double ov = (double)overlap(type, s) / cnt; wt = ov * ov * (s % 12 == 0 ? 1.8 : 1.0); if (s % 12 == 7) wt *= 1.3; }
        if (wt <= 0) continue;
        nn[c] = s; wts[c] = wt; tot += wt; c++;
    }
    if (c == 0) return 0;
    double u = rnd() * tot;
    for (int i = 0; i < c; i++) { u -= wts[i]; if (u <= 0) return nn[i]; }
    return nn[c - 1];
}

void InterstellarEngine::spawn(Particle& q, bool stagger) {
    double wv[6]; double tot = 0;
    for (int b = 0; b < 6; b++) { wv[b] = std::pow(10.0, cl(P.band[b], -48, 12) / 20.0) * (std::sqrt(bandE[b]) + 1e-7); tot += wv[b]; }
    int band = 0; double u = rnd() * tot;
    for (int b = 0; b < 6; b++) { u -= wv[b]; if (u <= 0) { band = b; break; } band = b; }
    q.band = band;
    double semis = 0; const double r1 = rnd();
    if (r1 < c01(P.upProb)) semis = pickInterval(cl(P.pitchUp, 0, 24));
    else if (rnd() < c01(P.downProb)) semis = -pickInterval(cl(P.pitchDown, 0, 24));
    else rnd();
    q.ratio = std::pow(2.0, semis / 12.0);
    q.gain = 0.5 + 0.5 * rnd();
    q.pan = (2 * rnd() - 1) * c01(P.spread);
    const double lifeS = cl(P.life, 0.5, 20.0) * (0.5 + rnd());
    q.life = std::max(2.0, lifeS * sr / hop);
    q.age = stagger ? rnd() * q.life : 0; if (!stagger) rnd();
    q.cents = 0; q.centsT = 0; q.alive = true;
}

// ------------------------------------------------------------------ staged frame work
// The work of one analysis hop, as a list of small jobs in the original stage order:
//   begin | FFT (bit-reverse + one job per level) | tonal | bloom | tilt (bin chunks) | bands/key | body (bin chunks)
//   | particles | build spectrum (bin chunks) | inverse FFT | overlap-add (chunks) | finalise
// Jobs are placed across the hop in proportion to their cost so each audio callback gets a similar share. Finalise
// keeps the exact sample position the original stage list gave it (it is the only time-sensitive stage), and
// everything else completes before it, so results are unchanged.
void InterstellarEngine::buildJobs() {
    const int H = N / 2;
    int n = 0; double cost[kMaxJobs];
    auto add = [&](JobKind k, bool inv, int a, int b, double c) {
        if (n >= kMaxJobs - 1) return;            // cannot happen with the sizes used (max ~130 jobs)
        jobs[n] = Job{k, inv, a, b}; cost[n] = c; n++;
    };
    auto fft = [&](bool inv) { add(kJBitrev, inv, 0, 0, N * 1.0); for (int len = 2; len <= N; len <<= 1) add(kJLevel, inv, len, 0, N * 3.0); };
    auto chunks = [&](JobKind k, int last, int size, double perItem) { for (int a = 0; a <= last; a += size) { const int b = std::min(last, a + size - 1); add(k, false, a, b, (b - a + 1) * perItem); } };
    // relative costs (ns per item, measured on the 96 kHz Lush setting)
    add(kJBegin, false, 0, 0, N * 8.0);
    fft(false);
    add(kJTonal, false, 0, 0, H * 17.0);
    add(kJBloom, false, 0, 0, H * 6.0);
    chunks(kJTilt, H, 512, 69.0);
    add(kJBandKey, false, 0, 0, H * 7.0);
    chunks(kJBody, H, 1024, 16.0);
    add(kJBodyEnd, false, 0, 0, 100.0);
    for (int i = 0; i < nPart; i++) add(kJParticle, false, i, 0, H * 2.3);
    chunks(kJBuild, H, 512, 97.0);
    fft(true);
    chunks(kJOla, N - 1, 2048, 6.0);
    jobs[n] = Job{kJFinal, false, 0, 0}; cost[n] = 0; n++;
    nJobs = n;
    const int ns = stageCount();
    const int spo = std::max(1, (int)((hop / 2 - 4) / ns));   // the original stage spacing
    const int finalOff = (ns - 1) * spo;                        // where the original finalise stage ran
    double total = 0; for (int i = 0; i < n - 1; i++) total += cost[i];
    double cum = 0;
    for (int i = 0; i < n - 1; i++) { jobOff[i] = (int)std::floor(finalOff * cum / total); cum += cost[i]; }
    jobOff[n - 1] = finalOff;
}

void InterstellarEngine::scheduleHop() { job = 0; }

void InterstellarEngine::runDueStages() {
    while (job < nJobs && hopCtr >= jobOff[job]) { runJob(job); job++; }
}

void InterstellarEngine::charOffsets(double c, double o[6]) {
    static const double T[5][6] = {{0, 0, 0, 0, 0, 0}, {2.0, 0, 0.1, 0.5, -0.2, 0.0}, {-3.0, 0, 0, 0, 0.35, 0.0},
                                   {-0.5, 1.0, 0.15, 0.1, 0, -0.1}, {1.0, 0, 0.5, 0.2, -0.3, 0.3}};
    c = c01(c) * 4.0; int i = (int)std::floor(c); if (i > 3) i = 3;
    const double f = sm01(c - i);
    for (int j = 0; j < 6; j++) o[j] = T[i][j] * (1 - f) + T[i + 1][j] * f;
}

void InterstellarEngine::runJob(int jn) {
    const Job& J = jobs[jn];
    const int H = N / 2;
    if (J.kind == kJBegin) { stageBegin(); return; }
    if (J.kind == kJFinal) { stageFinalise(); return; }
    if (!frameValid) return;
    switch (J.kind) {
    case kJBitrev: fftBitrev(); return;
    case kJLevel: fftLevel(J.a, J.inverse); return;
    case kJTonal: {
        for (int k = 0; k <= H; k++) mag[k] = std::sqrt(re[k] * re[k] + im[k] * im[k]);
        pref[0] = 0; for (int k = 0; k <= H; k++) pref[k + 1] = pref[k] + mag[k];
        const int wb = std::max(3, N / 1024 + 2);
        const double tonal = c01(P.tonal + tonAdd);
        for (int k = 0; k <= H; k++) {
            const int a = std::max(0, k - wb), b = std::min(H, k + wb);
            const double E = (pref[b + 1] - pref[a]) / (b - a + 1);
            const double t = c01((mag[k] / (E * 1.15 + 1e-9) - 1.0) * 1.5), ts = t * t * (3 - 2 * t);
            S[k] = mag[k] * ((1 - tonal) + tonal * ts);
        }
        return;
    }
    case kJBloom: {
        const double bl = c01(P.bloom), aT = bl * 0.92, bb = bl * 0.5;
        for (int k = 0; k <= H; k++) sm[k] = sm[k] * aT + S[k] * (1 - aT);
        for (int k = 0; k <= H; k++) {
            const double l = sm[k > 0 ? k - 1 : 0], r = sm[k < H ? k + 1 : H];
            S2[k] = (1 - bb) * sm[k] + bb * 0.25 * (l + 2 * sm[k] + r);
        }
        return;
    }
    case kJTilt: {
        if (tilt == 0.0 && form <= 0.001) return;     // Clean character: every gain is exactly 1
        const double vm = 0.5 + 0.5 * walk[10];
        const double f1 = 800 * (1 - vm) + 450 * vm, f2 = 1150 * (1 - vm) + 800 * vm, f3 = 2900 * (1 - vm) + 2830 * vm;
        const double l1 = std::log2(f1 / 1000.0), l2 = std::log2(f2 / 1000.0), l3 = std::log2(f3 / 1000.0);
        for (int k = J.a; k <= J.b; k++) {
            double g = std::pow(2.0, lf[k] * tilt / 6.0206);
            if (form > 0.001) {
                const double x = lf[k]; const double a = (x - l1) / 0.22, b = (x - l2) / 0.22, c = (x - l3) / 0.25;
                g *= 1.0 + form * (2.2 * std::exp(-a * a) + 2.0 * std::exp(-b * b) + 1.2 * std::exp(-c * c));
            }
            S2[k] *= g;
        }
        return;
    }
    case kJBandKey: {
        for (int b = 0; b < 6; b++) bg[b] = std::pow(10.0, cl(P.band[b] + 8.0 * evo * walk[b], -60, 14) / 20.0);
        for (int b = 0; b < 6; b++) {
            double e = 0;
            for (int k = kLo[b]; k <= kHi[b]; k++) { const double v = S2[k] * W[b][k]; e += v * v; }
            bandE[b] = bandE[b] * 0.8 + 0.2 * (e / (H + 1));
        }
        updateKey(H);
        return;
    }
    case kJBody: {
        const double bodyL = c01(P.body) * 0.7071;
        for (int k = J.a; k <= J.b; k++) { accL[k] = 0; accR[k] = 0; }
        if (bodyL > 0.0005)
            for (int k = J.a; k <= J.b; k++) {
                double sum = 0; for (int b = 0; b < 6; b++) sum += bg[b] * W[b][k];
                const double v = S2[k] * sum * bodyL; accL[k] = v * v; accR[k] = v * v;
            }
        return;
    }
    case kJBodyEnd: {
        active = (int)std::floor(c01(P.density) * nPart * (1 + 0.4 * evo * walk[8]) + 0.5);
        if (active > nPart) active = nPart; if (active < 0) active = 0;
        if (initParticles) {
            for (auto& q : pt) q.alive = false;
            for (int i = 0; i < active; i++) spawn(pt[i], true);
            initParticles = false;
        }
        pl = c01(P.particles) / std::sqrt(std::max(1.0, active * 0.25));
        return;
    }
    case kJParticle: particleStage(J.a); return;
    case kJBuild: buildSpectrum(J.a, J.b); return;
    case kJOla: {
        const double inv = 1.0 / N;
        for (int n = J.a; n <= J.b; n++) {
            int ix = wrBase + n; if (ix >= olaN) ix -= olaN;
            const double wn = winS[n] * inv;
            olaL[ix] = olaL[ix] + (float)(re[n] * wn);
            olaR[ix] = olaR[ix] + (float)(im[n] * wn);
        }
        return;
    }
    default: return;
    }
}

void InterstellarEngine::stageBegin() {
    evo = c01(P.evolve); drf = c01(P.drift);
    double o[6]; charOffsets(P.character, o);
    tilt = o[0]; form = o[1]; tonAdd = o[2]; shAdd = o[3]; dampAdd = o[4]; resAdd = o[5];
    wrBase = rd + Dl; if (wrBase >= olaN) wrBase -= olaN;
    for (int i = 0; i < 12; i++) walk[i] = cl(walk[i] * 0.995 + (rnd() - 0.5) * (0.06 + 0.25 * drf), -1, 1);
    int rs0, rl; region(rs0, rl);
    frameValid = rl >= N;
    if (!frameValid) return;
    const double period = std::max(segPeriodSamples(), (double)hop);
    clockAcc += hop;
    const int K = std::max(1, std::min(16, P.segments));
    if (clockAcc >= period) {
        clockAcc -= period; if (clockAcc > period) clockAcc = 0;
        int order = P.segOrder;
        if (evo > 0 && rnd() < evo * 0.35) order = 2; else rnd();
        if (order == 0) segIdx = (segIdx + 1) % K;
        else if (order == 1) segIdx = (segIdx - 1 + K) % K;
        else if (order == 2) segIdx = (int)std::floor(rnd() * K) % K;
        else if (order == 3) segIdx = (segIdx + (rnd() < 0.5 ? -1 : 1) + K) % K;
        else {
            if (K > 1) {
                int nx = segIdx + segDir;
                if (nx >= K) { segDir = -1; nx = K - 2; } else if (nx < 0) { segDir = 1; nx = 1; }
                segIdx = nx;
            }
        }
        if (segIdx >= K) segIdx = 0;
        pos = 0;
    }
    if (segIdx >= K) segIdx = 0;
    const double segLen = (double)rl / K, segStart = rs0 + segIdx * segLen;
    const double st = cl(P.stretch, 1, 50) * std::pow(2.0, 0.6 * evo * walk[6]);
    pos += hop / st; if (pos >= segLen) pos -= std::floor(pos / segLen) * segLen;
    const long base = (long)std::floor(segStart + pos) - N / 2;
    long ix = base % bufLen; if (ix < 0) ix += bufLen;
    for (int n = 0; n < N; n++) {
        re[n] = buf[ix] * winA[n]; im[n] = 0;
        if (++ix >= bufLen) ix = 0;
    }
}

void InterstellarEngine::particleStage(int i) {
    const int H = N / 2; Particle& q = pt[i];
    if (i >= active) { q.alive = false; return; }
    if (!q.alive) spawn(q, false);
    q.age += 1; if (q.age >= q.life) spawn(q, false);
    if (rnd() < 0.05) q.centsT = (rnd() * 2 - 1) * 30.0 * drf; else rnd();
    q.cents += (q.centsT - q.cents) * 0.1;
    const double ph = q.age / q.life, env = std::sin(kPi * ph), e2 = env * env * q.gain * pl;
    if (e2 < 1e-5) return;
    const double r = q.ratio * std::pow(2.0, q.cents / 1200.0);
    const int b = q.band;
    const double th = (q.pan + 1) * kPi * 0.25, gl = std::cos(th) * e2 * bg[b], gr = std::sin(th) * e2 * bg[b];
    int k0 = (int)std::ceil(kLo[b] * r), k1 = (int)std::floor(kHi[b] * r);
    if (k0 < 1) k0 = 1; if (k1 > H - 1) k1 = H - 1;
    const double* Wb = W[b];
    for (int k = k0; k <= k1; k++) {
        const double x = k / r; const int i0 = (int)x; const double f = x - i0;
        if (i0 + 1 > H) break;
        const double a0 = S2[i0] * Wb[i0], a1 = S2[i0 + 1] * Wb[i0 + 1], v = a0 * (1 - f) + a1 * f;
        const double vl = v * gl, vr = v * gr; accL[k] += vl * vl; accR[k] += vr * vr;
    }
}

void InterstellarEngine::buildSpectrum(int k0, int k1) {
    const int H = N / 2; const double wid = cl(P.width, 0, 1), norm = 1.3333333333333333;
    for (int k = k0; k <= k1; k++) {
        const double aL = std::sqrt(accL[k]) * norm, aR = std::sqrt(accR[k]) * norm;
        const double u1 = rnd(), u2 = rnd();
        if (k == 0 || k == H) { re[k] = aL; im[k] = aR; continue; }
        const double pL = 2 * kPi * u1, pR = pL + wid * 2 * kPi * (u2 - u1);
        const double a = aL * std::cos(pL), b = aL * std::sin(pL), c = aR * std::cos(pR), d = aR * std::sin(pR);
        re[k] = a - d; im[k] = b + c; re[N - k] = a + d; im[N - k] = -b + c;
    }
}

void InterstellarEngine::stageFinalise() {
    if (frameValid) updateResonators();
    rvSet(P.size, P.decay, P.predelay, c01(P.damp + dampAdd), P.revMod, P.width, c01(P.shimmer + shAdd), P.revFreeze);
    resGain = c01(P.resonance + resAdd) * 1.2; resOn = resGain > 0.001;
    if (!smoothInit) {     // first hop after a reset: start exactly at the targets (no fade-in)
        rvShimS = rvShim; rvWidthS = rvWidth; rvModS = rvMod; rvDecayS = rvDecay; rvDampS = rvDamp;
        resGainS = resGain; preCur = (int)preSamp; preFade = 0;
        smoothInit = true;
    }
}

void InterstellarEngine::updateKey(int H) {
    double c[12] = {}; double tot = 0;
    const int k0 = std::max(1, (int)std::ceil(55.0 * N / sr)), k1 = std::min(H, (int)std::floor(1760.0 * N / sr));
    for (int k = k0; k <= k1; k++) {
        const double f = k * sr / N, m = 69 + 12 * std::log2(f / 440.0);
        int pc = (int)(m < 0 ? m - 0.5 : m + 0.5) % 12; if (pc < 0) pc += 12;
        const double v = S2[k] * S2[k]; c[pc] += v; tot += v;
    }
    if (tot > 1e-12) for (int i = 0; i < 12; i++) chroma[i] = chroma[i] * 0.9 + 0.1 * (c[i] / tot);
    if (++keyCtr % 8 != 1) return;
    static const double maj[12] = {6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88};
    static const double mnr[12] = {6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17};
    double mc = 0; for (int i = 0; i < 12; i++) mc += chroma[i]; mc /= 12;
    double vc = 0; for (int i = 0; i < 12; i++) vc += (chroma[i] - mc) * (chroma[i] - mc);
    if (vc < 1e-10) return;
    double best = -2; int br = 0; bool bm = false;
    for (int mode = 0; mode < 2; mode++) {
        const double* pr = mode ? mnr : maj;
        double pm = 0; for (int i = 0; i < 12; i++) pm += pr[i]; pm /= 12;
        double pv = 0; for (int i = 0; i < 12; i++) pv += (pr[i] - pm) * (pr[i] - pm);
        for (int r = 0; r < 12; r++) {
            double cov = 0; for (int i = 0; i < 12; i++) cov += (chroma[(i + r) % 12] - mc) * (pr[i] - pm);
            const double corr = cov / std::sqrt(vc * pv);
            if (corr > best) { best = corr; br = r; bm = mode == 1; }
        }
    }
    if (!hasKey) { detRoot = br; detMinor = bm; hasKey = true; keyScore = best; }
    else if (best > keyScore + 0.04 || (br == detRoot && bm == detMinor)) { detRoot = br; detMinor = bm; keyScore = best; }
    else keyScore *= 0.98;
}

void InterstellarEngine::updateResonators() {
    const double ev = c01(P.evolve);
    int notes[kMaxR]; int cnt = 0;
    const int root = resolvedRoot(), type = resolvedScale(); int sc; const int* set = scaleSet(type, sc);
    if (P.resTune == 0) {
        int idx[12]; for (int i = 0; i < 12; i++) idx[i] = i;
        for (int i = 0; i < 12; i++) for (int j = i + 1; j < 12; j++) if (chroma[idx[j]] > chroma[idx[i]]) { const int t = idx[i]; idx[i] = idx[j]; idx[j] = t; }
        int pcs[5]; int np = 0; const double thr = chroma[idx[0]] * 0.55;
        for (int i = 0; i < 5 && chroma[idx[i]] >= thr && chroma[idx[i]] > 0; i++) pcs[np++] = idx[i];
        if (np == 0) { pcs[0] = root; pcs[1] = (root + 7) % 12; np = 2; }
        for (int oct = 3; oct <= 6 && cnt < nRes; oct++) for (int i = 0; i < np && cnt < nRes; i++) notes[cnt++] = 12 * (oct + 1) + pcs[i];
    } else if (P.resTune == 1) {
        static const int deg[4] = {0, 2, 4, 6};
        for (int oct = 3; oct <= 6 && cnt < nRes; oct++)
            for (int i = 0; i < 4 && cnt < nRes; i++) { const int d = deg[i]; const int o = d / sc, r = d % sc; notes[cnt++] = 12 * (oct + 1) + root + set[r] + 12 * o; }
    } else {
        for (int i = 0; cnt < nRes; i++) { const int m = 36 + root + (i / 2) * 12 + ((i % 2) ? 7 : 0); if (m > 100) break; notes[cnt++] = m; }
    }
    const double ring = cl(P.ring, 0.2, 12.0), phase = clockPhase(), strum = c01(P.strum);
    for (int r = 0; r < nRes; r++) {
        const bool have = r < cnt;
        const double f = have ? 440.0 * std::pow(2.0, (notes[r] - 69) / 12.0) : rf[r];
        if (have) rt[r] = f;
        rf[r] += (rt[r] - rf[r]) * 0.35;
        const double wv = 2 * kPi * cl(rf[r], 20, sr * 0.45) / sr; rcos[r] = std::cos(wv); rsin[r] = std::sin(wv);
        rr[r] = std::pow(10.0, -3.0 / (ring * sr));
        rnorm[r] = (1.0 - rr[r]) * 2.0 / std::sqrt((double)std::max(1, std::min(cnt, nRes)));
        const double d = (double)r / nRes * strum; double g = 0.5 + 0.5 * std::cos(2 * kPi * (phase - d)); g = g * g;
        rgT[r] = have ? (strum < 0.001 ? 1.0 : (1 - strum) + strum * g) : 0.0;
        rgT[r] *= 1.0 + 0.3 * ev * walk[r % 4];
    }
}

// ------------------------------------------------------------------ audio
void InterstellarEngine::process(const float* inL, const float* inR, float* outL, float* outR, int n) {
    if (!prepared_) { for (int i = 0; i < n; i++) { outL[i] = 0; outR[i] = 0; } return; }
    handleCapture();
    const double mixT = c01(P.mix), levT = std::pow(10.0, cl(P.level, -36, 12) / 20.0), spT = c01(P.space);
    for (int i = 0; i < n; i++) {
        float xl = inL ? inL[i] : 0.f; if (!std::isfinite(xl)) xl = 0.f;      // a NaN/Inf from the host must not
        float xr = inR ? inR[i] : xl;  if (!std::isfinite(xr)) xr = 0.f;      // poison the buffers and reverb
        const float mono = (xl + xr) * 0.5f;
        writeInput(mono);
        runDueStages();
        if (++hopCtr >= hop) { hopCtr = 0; scheduleHop(); }
        const double pL = olaL[rd], pR = olaR[rd]; olaL[rd] = 0; olaR[rd] = 0; if (++rd >= olaN) rd = 0;
        double resL = 0, resR = 0; const double xin = 0.5 * (pL + pR);
        // resonator level glides instead of stepping once per hop; resonators keep running until it has faded out
        const bool runRes = resOn || resGainS > 0.001;
        if (runRes) resGainS += (resGain - resGainS) * smA; else resGainS = resGain;
        if (runRes)
            for (int r = 0; r < nRes; r++) {
                rg[r] += (rgT[r] - rg[r]) * 0.002;
                const double c = rc[r], s = rs[r];
                const double nc = rr[r] * (c * rcos[r] - s * rsin[r]) + xin * rg[r], ns = rr[r] * (c * rsin[r] + s * rcos[r]);
                rc[r] = nc; rs[r] = ns; const double y = ns * rnorm[r];
                if (r & 1) resR += y; else resL += y;
            }
        eP += (xin * xin - eP) * 0.0005; eR += (0.5 * (resL * resL + resR * resR) - eR) * 0.0005;
        const double want = std::sqrt(eP / (eR + 1e-14)); resAgc += (std::min(want, 400.0) - resAgc) * 0.0008;
        const double resG = resGainS * resAgc;
        const double padL = pL + resG * resL, padR = pR + resG * resR;
        mixS += (mixT - mixS) * 0.002; levelS += (levT - levelS) * 0.002; spaceS += (spT - spaceS) * 0.002;
        rvTick((float)padL, (float)padR);
        const double spc = spaceS;
        double wl = padL * (1 - 0.5 * spc) + rvOutL * spc * 0.8, wr = padR * (1 - 0.5 * spc) + rvOutR * spc * 0.8;
        wl *= levelS; wr *= levelS;
        const double ol = xl * (1 - mixS) + wl * mixS, orr = xr * (1 - mixS) + wr * mixS;
        outL[i] = (float)limit(ol); outR[i] = (float)limit(orr);
        // telemetry accumulators (cheap)
        inAcc += (double)mono * mono; wetAcc += 0.5 * (wl * wl + wr * wr); outAcc += 0.5 * ((double)outL[i] * outL[i] + (double)outR[i] * outR[i]); accN++;
    }
    double h = eP + eR + resAgc + shIn.lp + shTail.lp;
    for (int i = 0; i < 8; i++) h += rvLp[i];
    for (int r = 0; r < nRes; r++) h += rc[r] + rs[r];
    if (!std::isfinite(h)) recover();
}

void InterstellarEngine::publish(Telemetry& t) {
    auto rms = [](double acc, int n) { return n > 0 ? (float)std::sqrt(acc / n) : 0.f; };
    if (accN > 0) {
        lastIn = rms(inAcc, accN); lastOut = rms(outAcc, accN); lastWet = rms(wetAcc, accN);
        inAcc = outAcc = wetAcc = 0; accN = 0;
    }
    t.inLevel.store(lastIn, std::memory_order_relaxed);
    t.outLevel.store(lastOut, std::memory_order_relaxed);
    t.wetLevel.store(lastWet, std::memory_order_relaxed);
    for (int i = 0; i < 12; i++) t.chroma[i].store((float)chroma[i], std::memory_order_relaxed);
    t.hasKey.store(hasKey ? 1 : 0, std::memory_order_relaxed);
    t.root.store(P.key >= 0 ? P.key % 12 : detRoot, std::memory_order_relaxed);
    t.minor.store(P.scale > 0 ? (P.scale == 2 || P.scale == 6 ? 1 : 0) : (detMinor ? 1 : 0), std::memory_order_relaxed);
    t.segIndex.store(segIdx, std::memory_order_relaxed);
    t.segments.store(std::max(1, std::min(16, P.segments)), std::memory_order_relaxed);
    t.phase.store((float)clockPhase(), std::memory_order_relaxed);
    t.bpm.store((float)P.bpm, std::memory_order_relaxed);
    t.active.store(active, std::memory_order_relaxed);
    for (int i = 0; i < Telemetry::kMaxParticles; i++) {
        const Particle& q = pt[i];
        const bool alive = q.alive && i < active && frameValid;
        t.pAlive[i].store(alive ? 1 : 0, std::memory_order_relaxed);
        t.pPhase[i].store((float)(q.life > 0 ? q.age / q.life : 0), std::memory_order_relaxed);
        t.pGain[i].store((float)(q.gain * pl), std::memory_order_relaxed);
        t.pSemis[i].store((float)(12.0 * std::log2(q.ratio > 0 ? q.ratio : 1.0)), std::memory_order_relaxed);
        t.pPan[i].store((float)q.pan, std::memory_order_relaxed);
        t.pBand[i].store(q.band, std::memory_order_relaxed);
    }
    t.recoveries.store(recoveries, std::memory_order_relaxed);
    t.counter.fetch_add(1, std::memory_order_relaxed);
}

} // namespace vi
