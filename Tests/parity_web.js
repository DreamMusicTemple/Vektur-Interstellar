// Runs the ORIGINAL Vektur Vortex web AudioWorklet (Interstellar) in Node and writes its output.
// usage: node parity_web.js <sr> <input.f32 interleaved stereo> <out.f32> <params.json>
const fs = require('fs');
const [sr, inPath, outPath, paramPath] = process.argv.slice(2);
globalThis.sampleRate = +sr;
globalThis.AudioWorkletProcessor = class { constructor(){ this.port = { postMessage(){}, onmessage:null }; } };
let Proc = null; globalThis.registerProcessor = (n, c) => { Proc = c; };
eval(fs.readFileSync(__dirname + '/web_interstellar_processor.js', 'utf8') + '\n;globalThis.__P = InterstellarProcessor;');
Proc = Proc || globalThis.__P;
const node = new Proc({ processorOptions: { seed: 1 } });
const params = JSON.parse(fs.readFileSync(paramPath, 'utf8'));
node.setParams(Proc.parse(params, params.bpm || 120));
const raw = fs.readFileSync(inPath); const inp = new Float32Array(raw.buffer, raw.byteOffset, raw.length / 4);
const frames = inp.length / 2, Q = 128, out = new Float32Array(frames * 2);
const L = new Float32Array(Q), R = new Float32Array(Q), oL = new Float32Array(Q), oR = new Float32Array(Q);
for (let s = 0; s + Q <= frames; s += Q) {
  for (let i = 0; i < Q; i++) { L[i] = inp[2*(s+i)]; R[i] = inp[2*(s+i)+1]; }
  node.process([[L, R]], [[oL, oR]]);
  for (let i = 0; i < Q; i++) { out[2*(s+i)] = oL[i]; out[2*(s+i)+1] = oR[i]; }
}
fs.writeFileSync(outPath, Buffer.from(out.buffer));
