    // INTERSTELLAR - spectral particle ambient FX (port of Core/include/vv/interstellar.hpp, sample for sample).
    // Rolling / captured source buffer -> segments (clocked) -> FFT frame -> tonal extraction + 6 bands -> pitched particles
    // (key-snapped up / down) -> random-phase overlap-add (decorrelated L/R) -> tuned resonators -> FDN reverb with shimmer.
    // The per-hop frame work is split into small stages spread across the hop, exactly like the native engine.
    // ======================================================================================================
    class InterstellarProcessor extends AudioWorkletProcessor {
      constructor(options){
        super();
        const po = (options && options.processorOptions) || {};
        this.sr = sampleRate; this.rngS = ((po.seed >>> 0) || 1) >>> 0;
        this.maxN = this.sr >= 88000 ? 16384 : 8192; this.kB = 6; this.kMaxP = 36; this.kMaxR = 16;
        this.bufLen = Math.ceil(20*this.sr) + 8; this.buf = new Float32Array(this.bufLen);
        const M = this.maxN, H2 = M/2 + 3;
        this.cs = new Float64Array(M/2); this.sn = new Float64Array(M/2); this.rev_ = new Int32Array(M);
        for (let i=0;i<M/2;i++){ this.cs[i] = Math.cos(2*Math.PI*i/M); this.sn[i] = -Math.sin(2*Math.PI*i/M); }
        this.re = new Float64Array(M); this.im = new Float64Array(M);
        this.mag = new Float64Array(H2); this.S = new Float64Array(H2); this.sm = new Float64Array(H2); this.S2 = new Float64Array(H2); this.pref = new Float64Array(H2+1);
        this.accL = new Float64Array(H2); this.accR = new Float64Array(H2); this.winA = new Float64Array(M); this.winS = new Float64Array(M); this.lf = new Float64Array(H2);
        this.W = []; for (let b=0;b<6;b++) this.W.push(new Float64Array(H2));
        this.olaL = new Float32Array(M + M/8 + 8); this.olaR = new Float32Array(M + M/8 + 8);
        this.kLo = new Int32Array(6); this.kHi = new Int32Array(6); this.bandE = new Float64Array(6); this.bg = new Float64Array(6);
        this.walk = new Float64Array(12); this.chroma = new Float64Array(12);
        this.pt = []; for (let i=0;i<36;i++) this.pt.push({alive:false, band:0, ratio:1, gain:1, pan:0, age:0, life:1, cents:0, centsT:0});
        const R = 16;
        this.rc = new Float64Array(R); this.rs = new Float64Array(R); this.rf = new Float64Array(R).fill(220); this.rt = new Float64Array(R).fill(220); this.rg = new Float64Array(R);
        this.rgT = new Float64Array(R); this.rr = new Float64Array(R); this.rcos = new Float64Array(R); this.rsin = new Float64Array(R); this.rnorm = new Float64Array(R);
        this.P = InterstellarProcessor.defaults(); this.quality = 1;
        this.detRoot = 0; this.detMinor = false; this.hasKey = false; this.keyScore = 0; this.keyCtr = 0;
        this.resGain = 0; this.resAgc = 0; this.eP = 0; this.eR = 0; this.resOn = false; this.mixS = 1; this.levelS = 1; this.spaceS = 0.5;
        this.rvPrepare();
        this.configureQuality(1);
        this.reset();
        this.port.onmessage = (e) => { const m = e.data; if (m && m.p) this.setParams(InterstellarProcessor.parse(m.p, m.bpm || 120)); };
      }
      static defaults(){ return InterstellarProcessor.parse({}, 120); }
      static parse(j, bpm){
        const n = (k,d) => (typeof j[k]==='number' && isFinite(j[k])) ? j[k] : d;
        const f = (k,d) => { const v=j[k]; if (v===undefined||v===null) return d; if (v===true) return true; if (v===false) return false; if (typeof v==='number') return v!==0; return d; };
        const s = (k,d) => (typeof j[k]==='string') ? j[k] : d;
        const lr = (x) => Math.trunc(x < 0 ? x - 0.5 : x + 0.5);
        const p = {};
        p.source = s('source','live')==='capture' ? 1 : 0; p.freeze = f('freeze',false); p.capture = lr(n('capture',0)); p.captureLen = n('captureLen',4); p.span = n('span',8);
        p.tonal = n('tonal',0.5); p.band = []; for (let b=0;b<6;b++) p.band.push(n('band'+(b+1),0));
        p.segments = lr(n('segments',4)); p.segSync = f('segSync',false); p.segDiv = s('segDiv','1/1'); p.segTime = n('segTime',4);
        const ord = s('segOrder','forward'); p.segOrder = ord==='reverse'?1: ord==='random'?2: ord==='walk'?3: ord==='pingpong'?4:0;
        p.stretch = n('stretch',8); p.bloom = n('bloom',0.5);
        p.density = n('density',0.5); p.life = n('life',6); p.pitchUp = n('pitchUp',12); p.upProb = n('upProb',0.4); p.pitchDown = n('pitchDown',12); p.downProb = n('downProb',0.3);
        p.body = n('body',0.7); p.particles = n('particles',0.8); p.spread = n('spread',0.8);
        const sn = s('snap','key'); p.snap = sn==='fifths'?1: sn==='free'?2:0;
        const sc = s('scale','auto'); p.scale = sc==='major'?1: sc==='minor'?2: sc==='dorian'?3: sc==='lydian'?4: sc==='pentMajor'?5: sc==='pentMinor'?6: sc==='whole'?7:0;
        p.key = lr(n('key',-1));
        p.resonance = n('resonance',0.3); p.ring = n('ring',3); p.strum = n('strum',0.3);
        const rt = s('resTune','segment'); p.resTune = rt==='key'?1: rt==='fifths'?2:0;
        p.evolve = n('evolve',0.4); p.drift = n('drift',0.4);
        p.space = n('space',0.5); p.size = n('size',0.6); p.decay = n('decay',0.6); p.predelay = n('predelay',0.03); p.damp = n('damp',0.4);
        p.revMod = n('revMod',0.4); p.width = n('width',0.8); p.shimmer = n('shimmer',0.2); p.revFreeze = f('revFreeze',false);
        p.character = n('character',0); p.mix = n('mix',1); p.level = n('level',0); p.bpm = bpm;
        const q = s('quality','normal'); p.quality = q==='eco'?0: q==='lush'?2:1;
        return p;
      }
      setParams(p){ this.P = p; if (p.quality !== this.quality) this.configureQuality(p.quality); }
      // ---- small helpers
      static c01(v){ return v < 0 ? 0 : (v > 1 ? 1 : v); }
      static cl(v,lo,hi){ return v < lo ? lo : (v > hi ? hi : v); }
      static sm01(t){ t = InterstellarProcessor.c01(t); return t*t*(3-2*t); }
      rnd(){ this.rngS = (Math.imul(this.rngS, 1664525) + 1013904223) >>> 0; return this.rngS / 4294967296; }
      fftRun(inverse){
        const n = this.N, re = this.re, im = this.im, rev = this.rev_, cs = this.cs, sn = this.sn;
        for (let i=0;i<n;i++){ const j = rev[i]; if (i < j){ let t = re[i]; re[i] = re[j]; re[j] = t; t = im[i]; im[i] = im[j]; im[j] = t; } }
        for (let len=2; len<=n; len<<=1){
          const half = len>>1, step = this.maxN/len;
          for (let i=0;i<n;i+=len) for (let j=0;j<half;j++){
            const wr = cs[j*step], wi = inverse ? -sn[j*step] : sn[j*step];
            const a = i+j, b = a+half;
            const vr = re[b]*wr - im[b]*wi, vi = re[b]*wi + im[b]*wr;
            re[b] = re[a] - vr; im[b] = im[a] - vi; re[a] += vr; im[a] += vi;
          }
        }
      }
      // ---- reverb (8-line FDN + feed-forward octave-up shimmer)
      rvPrepare(){
        const sr = this.sr, L = 8; this.rvMaxLen = Math.ceil(0.16*sr) + 32;
        this.rvLine = []; this.rvWp = new Int32Array(L); this.rvLp = new Float64Array(L); this.rvPh = new Float64Array(L); this.rvBase = new Float64Array(L); this.rvRate = new Float64Array(L); this.rvG = new Float64Array(L);
        const ms = [29.7,37.1,41.1,43.7,53.3,61.3,67.9,73.1], rate = [0.11,0.17,0.23,0.29,0.13,0.19,0.31,0.37];
        for (let i=0;i<L;i++){ this.rvLine.push(new Float32Array(this.rvMaxLen)); this.rvPh[i] = (i*0.173) % 1.0; this.rvBase[i] = ms[i]*sr/1000.0; this.rvRate[i] = rate[i]/sr; }
        const ap = [5.1,7.7,11.3,16.9]; this.apLen = [[],[]]; this.apBuf = [[],[]]; this.apPos = [[0,0,0,0],[0,0,0,0]];
        for (let c=0;c<2;c++) for (let j=0;j<4;j++){ const len = Math.max(2, Math.floor(ap[j]*sr/1000.0*(c?1.07:1.0))); this.apLen[c].push(len); this.apBuf[c].push(new Float32Array(len+1)); }
        this.preMax = Math.ceil(0.4*sr) + 8; this.pre = [new Float32Array(this.preMax), new Float32Array(this.preMax)]; this.prePos = 0;
        this.shIn = this.ouNew(); this.shTail = this.ouNew();
        this.sizeS = 1; this.sizeT = 1.32; this.rvDecay = 0.6; this.preSamp = 0; this.rvDamp = 0.4; this.dampA = 0.5; this.rvMod = 3; this.rvWidth = 1; this.rvShim = 0; this.fbS = 0; this.inS = 1; this.rvFreeze = false; this.rvCtr = 0;
      }
      ouNew(){ const len = Math.ceil(0.1*this.sr); return {len:len, buf:new Float32Array(len+4), pos:0, ph:0, lp:0}; }
      ouReset(o){ o.buf.fill(0); o.pos = 0; o.ph = 0; o.lp = 0; }
      ouTap(o, d){ let r = o.pos - d; const n = o.len + 4; while (r < 0) r += n; const i0 = Math.trunc(r); const f = r - i0; const i1 = i0+1 >= n ? 0 : i0+1; return o.buf[i0]*(1-f) + o.buf[i1]*f; }
      ouTick(o, x){
        o.buf[o.pos] = x; const W = o.len - 2;
        o.ph -= 1.0/W; if (o.ph < 0) o.ph += 1.0; let p2 = o.ph + 0.5; if (p2 >= 1) p2 -= 1;
        const y = this.ouTap(o, o.ph*W) * Math.sin(Math.PI*o.ph) + this.ouTap(o, p2*W) * Math.sin(Math.PI*p2);
        if (++o.pos >= o.len + 4) o.pos = 0; o.lp += (y - o.lp)*0.45; return o.lp;
      }
      rvReset(){
        for (let i=0;i<8;i++){ this.rvLine[i].fill(0); this.rvLp[i] = 0; this.rvWp[i] = 0; }
        for (let c=0;c<2;c++){ this.pre[c].fill(0); for (let j=0;j<4;j++) this.apBuf[c][j].fill(0); }
        this.ouReset(this.shIn); this.ouReset(this.shTail); this.rvCtr = 0; this.fbS = 0; this.inS = 1;
      }
      rvSet(size, decay, predelay, damp, mod, width, shimmer, freeze){
        const C = InterstellarProcessor;
        this.sizeT = 0.6 + 1.2*C.c01(size); this.rvDecay = C.c01(decay); this.preSamp = C.cl(predelay,0,0.35)*this.sr; this.rvDamp = C.c01(damp);
        this.rvMod = C.c01(mod)*8.0; this.rvWidth = C.cl(width,0,1.5); this.rvShim = C.c01(shimmer); this.rvFreeze = freeze;
      }
      rvCoefs(){
        const rt60 = 0.5 + this.rvDecay*this.rvDecay*30.0;
        for (let i=0;i<8;i++){ const len = this.rvBase[i]*this.sizeS/this.sr; this.rvG[i] = this.rvFreeze ? 0.99995 : Math.pow(10.0, -3.0*len/rt60); }
        const fc = 16000.0*(1-this.rvDamp) + 700.0*this.rvDamp; this.dampA = 1.0 - Math.exp(-2*Math.PI*fc/this.sr);
      }
      rvAllpass(c, x){
        const f = Math.fround, m06 = f(-0.6), p06 = f(0.6);
        for (let j=0;j<4;j++){ const b = this.apBuf[c][j], len = this.apLen[c][j]; const p = this.apPos[c][j];
          const d = b[p]; const y = f(f(m06*x) + d); b[p] = f(x + f(p06*y)); this.apPos[c][j] = (p+1 >= len) ? 0 : p+1; x = y; }
        return x;
      }
      // returns [left, right] via this.rvOutL / this.rvOutR
      rvTick(xl, xr){
        const f = Math.fround, C = InterstellarProcessor, L = 8;
        if ((this.rvCtr++ & 31) === 0) this.rvCoefs();
        this.sizeS += (this.sizeT - this.sizeS)*0.0004; this.fbS += ((this.rvFreeze?1.0:0.0) - this.fbS)*0.0004; this.inS += ((this.rvFreeze?0.0:1.0) - this.inS)*0.0004;
        this.pre[0][this.prePos] = xl; this.pre[1][this.prePos] = xr;
        let rp = this.prePos - Math.trunc(this.preSamp); if (rp < 0) rp += this.preMax;
        let il = this.pre[0][rp], ir = this.pre[1][rp]; if (++this.prePos >= this.preMax) this.prePos = 0;
        il = f(il*this.inS); ir = f(ir*this.inS);
        { const sI = this.ouTick(this.shIn, 0.5*(il+ir)) * this.rvShim * 0.8 * this.inS; const fs = f(sI); il = f(il + fs); ir = f(ir + fs); }
        il = this.rvAllpass(0, il); ir = this.rvAllpass(1, ir);
        const v = this._v || (this._v = new Float64Array(8));
        for (let i=0;i<L;i++){
          this.rvPh[i] += this.rvRate[i]; if (this.rvPh[i] >= 1) this.rvPh[i] -= 1;
          const d = C.cl(this.rvBase[i]*this.sizeS + this.rvMod*Math.sin(2*Math.PI*this.rvPh[i]), 2.0, this.rvMaxLen - 4);
          let rpos = this.rvWp[i] - d; if (rpos < 0) rpos += this.rvMaxLen;
          const i0 = Math.trunc(rpos); const fr = rpos - i0; const i1 = i0+1 >= this.rvMaxLen ? 0 : i0+1;
          const s = this.rvLine[i][i0]*(1-fr) + this.rvLine[i][i1]*fr;
          this.rvLp[i] += (s - this.rvLp[i]) * (this.rvFreeze ? 1.0 : this.dampA);
          v[i] = this.rvLp[i]*this.rvG[i];
        }
        for (let s=1;s<L;s<<=1) for (let i=0;i<L;i+=s<<1) for (let j=i;j<i+s;j++){ const a = v[j], b = v[j+s]; v[j] = a+b; v[j+s] = a-b; }
        const nrm = 0.35355339059327373; let sl = 0, sr = 0;
        for (let i=0;i<L;i++){ v[i] *= nrm; if (i & 1) sr += v[i]; else sl += v[i]; }
        const shTail = this.ouTick(this.shTail, 0.5*(sl+sr)) * this.rvShim * 0.35;
        for (let i=0;i<L;i++){
          const inj = ((i & 1) ? ir : il) * 0.5;
          let w = v[i] + inj; if (!(w === w)) w = 0; if (w > 8) w = 8; if (w < -8) w = -8;
          this.rvLine[i][this.rvWp[i]] = w; if (++this.rvWp[i] >= this.rvMaxLen) this.rvWp[i] = 0;
        }
        const m = 0.5*(sl+sr) + shTail, sd = 0.5*(sl-sr);
        this.rvOutL = f((m + sd*this.rvWidth)*0.5); this.rvOutR = f((m - sd*this.rvWidth)*0.5);
      }
      // ---- quality / reset
      configureQuality(q){
        this.quality = q < 0 ? 0 : q > 2 ? 2 : q;
        this.N = (this.quality===0 ? 2048 : this.quality===1 ? 4096 : 8192) * (this.maxN===16384 ? 2 : 1); this.hop = this.N/4; this.Dl = this.hop/2; this.olaN = this.N + this.Dl;
        this.nPart = this.quality===0 ? 10 : this.quality===1 ? 20 : 36; this.nRes = this.quality===0 ? 6 : this.quality===1 ? 12 : 16;
        const N = this.N, H = N/2; let bits = 0; while ((1<<bits) < N) bits++;
        for (let i=0;i<N;i++){ let r = 0; for (let b=0;b<bits;b++) if (i & (1<<b)) r |= 1 << (bits-1-b); this.rev_[i] = r; }
        for (let n=0;n<N;n++){ this.winA[n] = 0.5 - 0.5*Math.cos(2*Math.PI*n/N); this.winS[n] = this.winA[n]; }
        for (let k=0;k<=H;k++) this.lf[k] = k > 0 ? Math.log2(k*this.sr/N/1000.0) : -10.0;
        const edges = [150,500,1500,3500,8000], C = InterstellarProcessor;
        for (let b=0;b<6;b++){ this.kLo[b] = H; this.kHi[b] = 0; }
        const w = new Float64Array(6);
        for (let k=0;k<=H;k++){
          const fq = Math.max(1.0, k*this.sr/N); let sum = 0;
          for (let b=0;b<6;b++){
            const lo = b===0 ? 0.0 : 1.0 - C.sm01((Math.log2(edges[b-1]) - Math.log2(fq))/0.7 + 0.5);
            const hi = b===5 ? 1.0 : C.sm01((Math.log2(edges[b]) - Math.log2(fq))/0.7 + 0.5);
            w[b] = (b===0 ? 1.0 : lo)*hi; sum += w[b];
          }
          for (let b=0;b<6;b++){ this.W[b][k] = sum > 0 ? w[b]/sum : 0; if (this.W[b][k] > 1e-4){ if (k < this.kLo[b]) this.kLo[b] = k; if (k > this.kHi[b]) this.kHi[b] = k; } }
        }
        this.fft_prepared = true;
        this.olaL.fill(0); this.olaR.fill(0); this.rd = 0; this.hopCtr = 0; this.sm.fill(0);
        this.initParticles = true; this.scheduleHop();
      }
      reset(){
        this.buf.fill(0); this.w = 0; this.written = 0; this.recLen = 0; this.capturing = false; this.lastCapture = 0; this.autoCaptured = false; this.capLenSamp = 0;
        this.olaL.fill(0); this.olaR.fill(0); this.rd = 0; this.hopCtr = 0; this.clockAcc = 0; this.segIdx = 0; this.segDir = 1; this.pos = 0;
        this.sm.fill(0); for (let i=0;i<36;i++) this.pt[i].alive = false;
        for (let i=0;i<16;i++){ this.rc[i] = 0; this.rs[i] = 0; }
        for (let b=0;b<6;b++) this.bandE[b] = 1e-6;
        this.rvReset(); this.mixS = this.P.mix; this.levelS = 1; this.initParticles = true; this.scheduleHop();
      }
      // ---- input / capture / region
      writeInput(x){
        const p = this.P; let write = true;
        if (p.source === 0){ if (p.freeze) write = false; } else write = this.capturing;
        if (!write) return;
        this.buf[this.w] = x; if (++this.w >= this.bufLen) this.w = 0; if (this.written < this.bufLen) this.written++;
        if (p.source === 1 && this.capturing){ this.recLen++; if (this.recLen >= this.capLenSamp) this.capturing = false; }
      }
      handleCapture(){
        const p = this.P;
        if (p.source !== 1){ this.autoCaptured = false; return; }
        if (p.capture !== this.lastCapture || (!this.autoCaptured && this.recLen === 0 && !this.capturing)){ this.lastCapture = p.capture; this.autoCaptured = true; this.startCapture(); }
      }
      startCapture(){ this.capLenSamp = Math.trunc(InterstellarProcessor.cl(this.P.captureLen*this.sr, 0.25*this.sr, 16.0*this.sr)); this.capturing = true; this.recLen = 0; this.w = 0; this.written = 0; this.buf.fill(0); this.pos = 0; }
      region(){
        const p = this.P;
        if (p.source === 1) return [0, Math.min(this.recLen, this.bufLen)];
        const len = Math.trunc(Math.min(InterstellarProcessor.cl(p.span,1,16)*this.sr, this.written)); let start = this.w - len; if (start < 0) start += this.bufLen;
        return [start, len];
      }
      syncSeconds(div, bpm){
        let q = 4; const t = {'2/1':8,'1/1':4,'1/2':2,'1/4':1,'1/8':0.5,'1/4.':1.5,'1/2.':3,'1/1.':6,'1/4t':2.0/3}; if (t[div] !== undefined) q = t[div];
        return (60.0/InterstellarProcessor.cl(bpm,20,400))*q;
      }
      segPeriodSamples(){ const p = this.P; const s = p.segSync ? this.syncSeconds(p.segDiv, p.bpm) : InterstellarProcessor.cl(p.segTime,0.25,16.0); return s*this.sr; }
      clockPhase(){ const period = Math.max(this.segPeriodSamples(), this.hop); return InterstellarProcessor.cl(this.clockAcc/period, 0, 1); }
      // ---- scales / intervals
      static scaleSet(type){
        switch (type){ case 2: return [0,2,3,5,7,8,10]; case 3: return [0,2,3,5,7,9,10]; case 4: return [0,2,4,6,7,9,11]; case 5: return [0,2,4,7,9]; case 6: return [0,3,5,7,10]; case 7: return [0,2,4,6,8,10]; default: return [0,2,4,5,7,9,11]; }
      }
      resolvedScale(){ return this.P.scale > 0 ? this.P.scale : (this.detMinor ? 2 : 1); }
      resolvedRoot(){ return this.P.key >= 0 ? this.P.key % 12 : this.detRoot; }
      overlap(type, n){
        const sc = InterstellarProcessor.scaleSet(type); const inn = new Array(12).fill(false); for (const v of sc) inn[v] = true;
        let o = 0; for (const v of sc){ const m = (((v + n) % 12) + 12) % 12; if (inn[m]) o++; } return o;
      }
      pickInterval(range){
        if (range <= 0.001) return 0;
        const p = this.P, maxN = Math.floor(range + 1e-9);
        if (p.snap === 2) return this.rnd()*range;
        if (maxN < 1) return 0;
        const w = [], nn = []; let c = 0, tot = 0;
        const type = this.resolvedScale(), cnt = InterstellarProcessor.scaleSet(type).length;
        for (let s=1; s<=maxN && c<48; s++){
          let wt;
          if (p.snap === 1){ const m = s % 12; wt = m===0 ? 1.5 : m===7 ? 1.0 : m===5 ? 0.6 : 0.0; }
          else { const ov = this.overlap(type, s)/cnt; wt = ov*ov*(s % 12 === 0 ? 1.8 : 1.0); if (s % 12 === 7) wt *= 1.3; }
          if (wt <= 0) continue; nn[c] = s; w[c] = wt; tot += wt; c++;
        }
        if (c === 0) return 0;
        let u = this.rnd()*tot; for (let i=0;i<c;i++){ u -= w[i]; if (u <= 0) return nn[i]; }
        return nn[c-1];
      }
      spawn(q, stagger){
        const p = this.P, C = InterstellarProcessor, g = (db) => Math.pow(10.0, db/20.0);
        const w = [], tot0 = 0; let tot = 0; for (let b=0;b<6;b++){ w[b] = g(C.cl(p.band[b],-48,12))*(Math.sqrt(this.bandE[b]) + 1e-7); tot += w[b]; }
        let band = 0; let u = this.rnd()*tot; for (let b=0;b<6;b++){ u -= w[b]; if (u <= 0){ band = b; break; } band = b; }
        q.band = band;
        let semis = 0; const r1 = this.rnd();
        if (r1 < C.c01(p.upProb)) semis = this.pickInterval(C.cl(p.pitchUp,0,24));
        else if (this.rnd() < C.c01(p.downProb)) semis = -this.pickInterval(C.cl(p.pitchDown,0,24));
        else this.rnd();
        q.ratio = Math.pow(2.0, semis/12.0);
        q.gain = 0.5 + 0.5*this.rnd();
        q.pan = (2*this.rnd() - 1)*C.c01(p.spread);
        const lifeS = C.cl(p.life,0.5,20.0)*(0.5 + this.rnd());
        q.life = Math.max(2.0, lifeS*this.sr/this.hop); q.age = stagger ? this.rnd()*q.life : 0; if (!stagger) this.rnd();
        q.cents = 0; q.centsT = 0; q.alive = true;
      }
      // ---- staged frame work
      stageCount(){ return 7 + this.nPart + 4; }
      scheduleHop(){ this.stage = 0; this.nStages = this.stageCount(); this.sp = Math.max(1, Math.trunc((this.hop/2 - 4)/this.nStages)); this.stageOff = 0; }
      runDueStages(){ while (this.stage < this.nStages && this.hopCtr >= this.stageOff){ this.runStage(this.stage); this.stage++; this.stageOff = this.stage*this.sp; } }
      static charOffsets(c){
        const T = [[0,0,0,0,0,0],[2.0,0,0.1,0.5,-0.2,0.0],[-3.0,0,0,0,0.35,0.0],[-0.5,1.0,0.15,0.1,0,-0.1],[1.0,0,0.5,0.2,-0.3,0.3]];
        c = InterstellarProcessor.c01(c)*4.0; let i = Math.floor(c); if (i > 3) i = 3; const f = InterstellarProcessor.sm01(c - i); const o = [];
        for (let j=0;j<6;j++) o.push(T[i][j]*(1-f) + T[i+1][j]*f);
        return o;
      }
      runStage(s){
        const N = this.N, H = N/2, p = this.P, C = InterstellarProcessor, re = this.re, im = this.im;
        if (s === 0){ this.stageBegin(); return; }
        const last = this.nStages - 1;
        if (s === last){ this.stageFinalise(); return; }
        if (!this.frameValid) return;
        if (s === 1){ this.fftRun(false); return; }
        if (s === 2){
          const mag = this.mag, pref = this.pref, S = this.S;
          for (let k=0;k<=H;k++) mag[k] = Math.sqrt(re[k]*re[k] + im[k]*im[k]);
          pref[0] = 0; for (let k=0;k<=H;k++) pref[k+1] = pref[k] + mag[k];
          const wb = Math.max(3, Math.trunc(N/1024) + 2), tonal = C.c01(p.tonal + this.tonAdd);
          for (let k=0;k<=H;k++){
            const a = Math.max(0,k-wb), b = Math.min(H,k+wb), E = (pref[b+1] - pref[a])/(b - a + 1);
            const t = C.c01((mag[k]/(E*1.15 + 1e-9) - 1.0)*1.5), ts = t*t*(3-2*t);
            S[k] = mag[k]*((1 - tonal) + tonal*ts);
          }
          return;
        }
        if (s === 3){
          const bl = C.c01(p.bloom), aT = bl*0.92, bb = bl*0.5, sm = this.sm, S = this.S, S2 = this.S2;
          for (let k=0;k<=H;k++) sm[k] = sm[k]*aT + S[k]*(1-aT);
          for (let k=0;k<=H;k++){ const l = sm[k > 0 ? k-1 : 0], r = sm[k < H ? k+1 : H]; S2[k] = (1-bb)*sm[k] + bb*0.25*(l + 2*sm[k] + r); }
          return;
        }
        if (s === 4){
          const vm = 0.5 + 0.5*this.walk[10], f1 = 800*(1-vm) + 450*vm, f2 = 1150*(1-vm) + 800*vm, f3 = 2900*(1-vm) + 2830*vm;
          const l1 = Math.log2(f1/1000.0), l2 = Math.log2(f2/1000.0), l3 = Math.log2(f3/1000.0), S2 = this.S2, lf = this.lf;
          for (let k=0;k<=H;k++){
            let g = Math.pow(2.0, lf[k]*this.tilt/6.0206);
            if (this.form > 0.001){ const x = lf[k]; const a = (x-l1)/0.22, b = (x-l2)/0.22, c = (x-l3)/0.25; g *= 1.0 + this.form*(2.2*Math.exp(-a*a) + 2.0*Math.exp(-b*b) + 1.2*Math.exp(-c*c)); }
            S2[k] *= g;
          }
          return;
        }
        if (s === 5){
          for (let b=0;b<6;b++) this.bg[b] = Math.pow(10.0, C.cl(p.band[b] + 8.0*this.evo*this.walk[b], -60, 14)/20.0);
          for (let b=0;b<6;b++){ let e = 0; for (let k=this.kLo[b]; k<=this.kHi[b]; k++){ const v = this.S2[k]*this.W[b][k]; e += v*v; } this.bandE[b] = this.bandE[b]*0.8 + 0.2*(e/(H+1)); }
          this.updateKey(H);
          return;
        }
        if (s === 6){
          const accL = this.accL, accR = this.accR, S2 = this.S2;
          for (let k=0;k<=H;k++){ accL[k] = 0; accR[k] = 0; }
          const bodyL = C.c01(p.body)*0.7071;
          if (bodyL > 0.0005) for (let k=0;k<=H;k++){ let sum = 0; for (let b=0;b<6;b++) sum += this.bg[b]*this.W[b][k]; const v = S2[k]*sum*bodyL; accL[k] = v*v; accR[k] = v*v; }
          this.active = Math.round(C.c01(p.density)*this.nPart*(1 + 0.4*this.evo*this.walk[8])); if (this.active > this.nPart) this.active = this.nPart; if (this.active < 0) this.active = 0;
          if (this.initParticles){ for (let i=0;i<36;i++) this.pt[i].alive = false; for (let i=0;i<this.active;i++) this.spawn(this.pt[i], true); this.initParticles = false; }
          this.pl = C.c01(p.particles)/Math.sqrt(Math.max(1.0, this.active*0.25));
          return;
        }
        if (s < 7 + this.nPart){ this.particleStage(s - 7); return; }
        const j = s - (7 + this.nPart);
        if (j === 0){ this.buildSpectrum(); return; }
        if (j === 1){ this.fftRun(true); return; }
        if (j === 2){
          const inv = 1.0/N, f = Math.fround;
          for (let n=0;n<N;n++){ let ix = this.wrBase + n; if (ix >= this.olaN) ix -= this.olaN; const w = this.winS[n]*inv; this.olaL[ix] = f(this.olaL[ix] + f(re[n]*w)); this.olaR[ix] = f(this.olaR[ix] + f(im[n]*w)); }
        }
      }
      stageBegin(){
        const p = this.P, C = InterstellarProcessor;
        this.evo = C.c01(p.evolve); this.drf = C.c01(p.drift);
        const o = C.charOffsets(p.character); this.tilt = o[0]; this.form = o[1]; this.tonAdd = o[2]; this.shAdd = o[3]; this.dampAdd = o[4]; this.resAdd = o[5];
        this.wrBase = this.rd + this.Dl; if (this.wrBase >= this.olaN) this.wrBase -= this.olaN;
        for (let i=0;i<12;i++) this.walk[i] = C.cl(this.walk[i]*0.995 + (this.rnd() - 0.5)*(0.06 + 0.25*this.drf), -1, 1);
        const rg = this.region(), rs = rg[0], rl = rg[1];
        this.frameValid = rl >= this.N;
        if (!this.frameValid) return;
        const period = Math.max(this.segPeriodSamples(), this.hop);
        this.clockAcc += this.hop;
        const K = Math.max(1, Math.min(16, p.segments));
        if (this.clockAcc >= period){
          this.clockAcc -= period; if (this.clockAcc > period) this.clockAcc = 0;
          let order = p.segOrder; if (this.evo > 0 && this.rnd() < this.evo*0.35) order = 2; else this.rnd();
          if (order === 0) this.segIdx = (this.segIdx + 1) % K;
          else if (order === 1) this.segIdx = (this.segIdx - 1 + K) % K;
          else if (order === 2) this.segIdx = Math.floor(this.rnd()*K) % K;
          else if (order === 3) this.segIdx = (this.segIdx + (this.rnd() < 0.5 ? -1 : 1) + K) % K;
          else { if (K > 1){ let nx = this.segIdx + this.segDir; if (nx >= K){ this.segDir = -1; nx = K - 2; } else if (nx < 0){ this.segDir = 1; nx = 1; } this.segIdx = nx; } }
          if (this.segIdx >= K) this.segIdx = 0;
          this.pos = 0;
        }
        if (this.segIdx >= K) this.segIdx = 0;
        const segLen = rl/K, segStart = rs + this.segIdx*segLen;
        const st = C.cl(p.stretch,1,50)*Math.pow(2.0, 0.6*this.evo*this.walk[6]);
        this.pos += this.hop/st; if (this.pos >= segLen) this.pos -= Math.floor(this.pos/segLen)*segLen;
        const base = Math.floor(segStart + this.pos) - this.N/2;
        const re = this.re, im = this.im, bl = this.bufLen;
        for (let n=0;n<this.N;n++){ let ix = (base + n) % bl; if (ix < 0) ix += bl; re[n] = this.buf[ix]*this.winA[n]; im[n] = 0; }
      }
      particleStage(i){
        const H = this.N/2, C = InterstellarProcessor, q = this.pt[i];
        if (i >= this.active){ q.alive = false; return; }
        if (!q.alive) this.spawn(q, false);
        q.age += 1; if (q.age >= q.life) this.spawn(q, false);
        if (this.rnd() < 0.05) q.centsT = (this.rnd()*2 - 1)*30.0*this.drf; else this.rnd();
        q.cents += (q.centsT - q.cents)*0.1;
        const ph = q.age/q.life, env = Math.sin(Math.PI*ph), e2 = env*env*q.gain*this.pl;
        if (e2 < 1e-5) return;
        const r = q.ratio*Math.pow(2.0, q.cents/1200.0), b = q.band, th = (q.pan + 1)*Math.PI*0.25, gl = Math.cos(th)*e2*this.bg[b], gr = Math.sin(th)*e2*this.bg[b];
        let k0 = Math.ceil(this.kLo[b]*r), k1 = Math.floor(this.kHi[b]*r); if (k0 < 1) k0 = 1; if (k1 > H - 1) k1 = H - 1;
        const S2 = this.S2, Wb = this.W[b], accL = this.accL, accR = this.accR;
        for (let k=k0;k<=k1;k++){
          const x = k/r, i0 = Math.trunc(x), f = x - i0; if (i0 + 1 > H) break;
          const a0 = S2[i0]*Wb[i0], a1 = S2[i0+1]*Wb[i0+1], v = a0*(1-f) + a1*f;
          const vl = v*gl, vr = v*gr; accL[k] += vl*vl; accR[k] += vr*vr;
        }
      }
      buildSpectrum(){
        const N = this.N, H = N/2, wid = InterstellarProcessor.cl(this.P.width,0,1), norm = 1.3333333333333333, re = this.re, im = this.im;
        for (let k=0;k<=H;k++){
          const aL = Math.sqrt(this.accL[k])*norm, aR = Math.sqrt(this.accR[k])*norm;
          const u1 = this.rnd(), u2 = this.rnd();
          if (k === 0 || k === H){ re[k] = aL; im[k] = aR; continue; }
          const pL = 2*Math.PI*u1, pR = pL + wid*2*Math.PI*(u2 - u1);
          const a = aL*Math.cos(pL), b = aL*Math.sin(pL), c = aR*Math.cos(pR), d = aR*Math.sin(pR);
          re[k] = a - d; im[k] = b + c; re[N-k] = a + d; im[N-k] = -b + c;
        }
      }
      stageFinalise(){
        const p = this.P, C = InterstellarProcessor;
        if (this.frameValid) this.updateResonators();
        this.rvSet(p.size, p.decay, p.predelay, C.c01(p.damp + this.dampAdd), p.revMod, p.width, C.c01(p.shimmer + this.shAdd), p.revFreeze);
        this.resGain = C.c01(p.resonance + this.resAdd)*1.2; this.resOn = this.resGain > 0.001;
      }
      updateKey(H){
        const N = this.N, sr = this.sr, S2 = this.S2, ch = this.chroma; const c = new Float64Array(12); let tot = 0;
        const k0 = Math.max(1, Math.ceil(55.0*N/sr)), k1 = Math.min(H, Math.floor(1760.0*N/sr));
        const lr = (x) => Math.trunc(x < 0 ? x - 0.5 : x + 0.5);
        for (let k=k0;k<=k1;k++){ const f = k*sr/N, m = 69 + 12*Math.log2(f/440.0); let pc = lr(m) % 12; if (pc < 0) pc += 12; const v = S2[k]*S2[k]; c[pc] += v; tot += v; }
        if (tot > 1e-12) for (let i=0;i<12;i++) ch[i] = ch[i]*0.9 + 0.1*(c[i]/tot);
        if (++this.keyCtr % 8 !== 1) return;
        const maj = [6.35,2.23,3.48,2.33,4.38,4.09,2.52,5.19,2.39,3.66,2.29,2.88], mnr = [6.33,2.68,3.52,5.38,2.60,3.53,2.54,4.75,3.98,2.69,3.34,3.17];
        let mc = 0; for (let i=0;i<12;i++) mc += ch[i]; mc /= 12; let vc = 0; for (let i=0;i<12;i++) vc += (ch[i]-mc)*(ch[i]-mc);
        if (vc < 1e-10) return;
        let best = -2, br = 0, bm = false;
        for (let mode=0; mode<2; mode++){
          const pr = mode ? mnr : maj; let pm = 0; for (let i=0;i<12;i++) pm += pr[i]; pm /= 12; let pv = 0; for (let i=0;i<12;i++) pv += (pr[i]-pm)*(pr[i]-pm);
          for (let r=0;r<12;r++){ let cov = 0; for (let i=0;i<12;i++) cov += (ch[(i+r)%12]-mc)*(pr[i]-pm); const corr = cov/Math.sqrt(vc*pv); if (corr > best){ best = corr; br = r; bm = mode === 1; } }
        }
        if (!this.hasKey){ this.detRoot = br; this.detMinor = bm; this.hasKey = true; this.keyScore = best; }
        else if (best > this.keyScore + 0.04 || (br === this.detRoot && bm === this.detMinor)){ this.detRoot = br; this.detMinor = bm; this.keyScore = best; }
        else this.keyScore *= 0.98;
      }
      updateResonators(){
        const p = this.P, C = InterstellarProcessor, evo = C.c01(p.evolve), ch = this.chroma, sr = this.sr;
        const notes = []; let cnt = 0;
        const root = this.resolvedRoot(), type = this.resolvedScale(), set = C.scaleSet(type), sc = set.length;
        if (p.resTune === 0){
          const idx = []; for (let i=0;i<12;i++) idx.push(i);
          for (let i=0;i<12;i++) for (let j=i+1;j<12;j++) if (ch[idx[j]] > ch[idx[i]]){ const t = idx[i]; idx[i] = idx[j]; idx[j] = t; }
          const pcs = []; let np = 0; const thr = ch[idx[0]]*0.55; for (let i=0; i<5 && ch[idx[i]] >= thr && ch[idx[i]] > 0; i++) pcs[np++] = idx[i];
          if (np === 0){ pcs[0] = root; pcs[1] = (root + 7) % 12; np = 2; }
          for (let oct=3; oct<=6 && cnt<this.nRes; oct++) for (let i=0; i<np && cnt<this.nRes; i++) notes[cnt++] = 12*(oct+1) + pcs[i];
        } else if (p.resTune === 1){
          const deg = [0,2,4,6];
          for (let oct=3; oct<=6 && cnt<this.nRes; oct++) for (let i=0; i<4 && cnt<this.nRes; i++){ const d = deg[i]; const o = Math.trunc(d/sc), r = d % sc; notes[cnt++] = 12*(oct+1) + root + set[r] + 12*o; }
        } else {
          for (let i=0; cnt<this.nRes; i++){ const m = 36 + root + Math.trunc(i/2)*12 + ((i%2) ? 7 : 0); if (m > 100) break; notes[cnt++] = m; }
        }
        const ring = C.cl(p.ring,0.2,12.0), phase = this.clockPhase();
        for (let r=0;r<this.nRes;r++){
          const have = r < cnt, f = have ? 440.0*Math.pow(2.0, (notes[r] - 69)/12.0) : this.rf[r];
          if (have) this.rt[r] = f; this.rf[r] += (this.rt[r] - this.rf[r])*0.35;
          const w = 2*Math.PI*C.cl(this.rf[r], 20, sr*0.45)/sr; this.rcos[r] = Math.cos(w); this.rsin[r] = Math.sin(w);
          this.rr[r] = Math.pow(10.0, -3.0/(ring*sr)); this.rnorm[r] = (1.0 - this.rr[r])*2.0/Math.sqrt(Math.max(1, Math.min(cnt, this.nRes)));
          const d = r/this.nRes*C.c01(p.strum); let g = 0.5 + 0.5*Math.cos(2*Math.PI*(phase - d)); g = g*g;
          this.rgT[r] = have ? (C.c01(p.strum) < 0.001 ? 1.0 : (1 - C.c01(p.strum)) + C.c01(p.strum)*g) : 0.0;
          this.rgT[r] *= 1.0 + 0.3*evo*this.walk[r % 4];
        }
      }
      static limit(x){ if (!(x === x)) return 0; const a = Math.abs(x); if (a <= 0.8) return x; const y = 0.8 + 0.2*Math.tanh((a - 0.8)/0.2); return x < 0 ? -y : y; }
      process(inputs, outputs){
        const inp = inputs[0], out = outputs[0]; if (!out || !out[0]) return true;
        const inL = inp && inp[0] ? inp[0] : null, inR = inp && inp[1] ? inp[1] : inL;
        const outL = out[0], outR = out[1] || out[0], n = outL.length, f = Math.fround, C = InterstellarProcessor, p = this.P;
        this.handleCapture();
        const mixT = C.c01(p.mix), levT = Math.pow(10.0, C.cl(p.level,-36,12)/20.0), spT = C.c01(p.space);
        for (let i=0;i<n;i++){
          const xl = inL ? inL[i] : 0, xr = inR ? inR[i] : 0; const mono = f(xl + xr)*0.5;
          this.writeInput(mono);
          this.runDueStages();
          if (++this.hopCtr >= this.hop){ this.hopCtr = 0; this.scheduleHop(); }
          const pl = this.olaL[this.rd], pr = this.olaR[this.rd]; this.olaL[this.rd] = 0; this.olaR[this.rd] = 0; if (++this.rd >= this.olaN) this.rd = 0;
          let resL = 0, resR = 0; const xin = 0.5*(pl + pr);
          if (this.resOn) for (let r=0;r<this.nRes;r++){
            this.rg[r] += (this.rgT[r] - this.rg[r])*0.002;
            const c = this.rc[r], s = this.rs[r]; const nc = this.rr[r]*(c*this.rcos[r] - s*this.rsin[r]) + xin*this.rg[r], ns = this.rr[r]*(c*this.rsin[r] + s*this.rcos[r]);
            this.rc[r] = nc; this.rs[r] = ns; const y = ns*this.rnorm[r]; if (r & 1) resR += y; else resL += y;
          }
          this.eP += (xin*xin - this.eP)*0.0005; this.eR += (0.5*(resL*resL + resR*resR) - this.eR)*0.0005;
          const want = Math.sqrt(this.eP/(this.eR + 1e-14)); this.resAgc += (Math.min(want, 400.0) - this.resAgc)*0.0008;
          const resG = this.resGain*this.resAgc;
          const padL = pl + resG*resL, padR = pr + resG*resR;
          this.mixS += (mixT - this.mixS)*0.002; this.levelS += (levT - this.levelS)*0.002; this.spaceS += (spT - this.spaceS)*0.002;
          this.rvTick(f(padL), f(padR));
          const sp = this.spaceS;
          let wl = padL*(1 - 0.5*sp) + this.rvOutL*sp*0.8, wr = padR*(1 - 0.5*sp) + this.rvOutR*sp*0.8;
          wl *= this.levelS; wr *= this.levelS;
          const ol = xl*(1 - this.mixS) + wl*this.mixS, orr = xr*(1 - this.mixS) + wr*this.mixS;
          outL[i] = C.limit(ol); outR[i] = C.limit(orr);
        }
        if ((this.stTick = ((this.stTick|0) + 1)) % 12 === 0){ try{ if (this.port && this.port.postMessage) this.port.postMessage({ st:1, has:this.hasKey, root:this.detRoot, minor:this.detMinor, seg:this.segIdx, ph:this.clockPhase(), chroma:Array.prototype.slice.call(this.chroma) }); }catch(e){} }
        return true;
      }
    }
    try{ registerProcessor('interstellar-processor', InterstellarProcessor); }catch(e){ console.error('Failed to register interstellar-processor:', e); }
