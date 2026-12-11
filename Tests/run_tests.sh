#!/usr/bin/env bash
# Builds and runs the off-device DSP tests. Works on macOS (clang) and Linux (g++/clang++).
#  1. Parity: renders the same input through the ORIGINAL Vektur Vortex web worklet (Node) and the native
#     C++ kernel, for several factory presets, and compares the outputs sample by sample.
#  2. Stress: every factory preset at 44.1 / 48 / 96 kHz with odd block sizes, capture presses,
#     quality switching, bypass and mono I/O - checks for NaN, clipping, silence and real-time speed.
set -euo pipefail
cd "$(dirname "$0")"
OUT=build; mkdir -p "$OUT"
CXX=${CXX:-c++}
$CXX -std=c++20 -O2 -ffp-contract=off -o "$OUT/dsp_test" dsp_test.cpp ../Core/InterstellarEngine.cpp

python3 - <<'EOF'
import json
d = json.load(open('presets_au.json'))
with open('build/presets.txt', 'w') as f:
    for p in d:
        f.write('# ' + p['name'] + '\n')
        for k, v in p['au'].items(): f.write(f'{k} {v}\n')
for i, p in enumerate(d):
    json.dump(p['web'], open(f'build/web_{i}.json', 'w'))
    with open(f'build/au_{i}.txt', 'w') as f:
        f.write('# ' + p['name'] + '\n')
        for k, v in p['au'].items(): f.write(f'{k} {v}\n')
EOF

if command -v node >/dev/null; then
  python3 make_input.py 48000 10 "$OUT/in.f32"
  for i in 0 1 2 3 6 13 14; do
    node parity_web.js 48000 "$OUT/in.f32" "$OUT/web_$i.f32" "$OUT/web_$i.json"
    "$OUT/dsp_test" parity 48000 "$OUT/in.f32" "$OUT/nat_$i.f32" "$OUT/au_$i.txt"
    python3 - "$OUT/web_$i.f32" "$OUT/nat_$i.f32" "$(head -1 $OUT/au_$i.txt | cut -c3-)" <<'EOF'
import sys, array, math
a = array.array('f'); a.frombytes(open(sys.argv[1], 'rb').read())
b = array.array('f'); b.frombytes(open(sys.argv[2], 'rb').read())
n = min(len(a), len(b)); err = 0.0; ref = 0.0; first = None
for i in range(n):
    d = a[i] - b[i]; err += d * d; ref += a[i] * a[i]
    if first is None and abs(d) > 1e-4: first = i // 2
snr = 10 * math.log10(ref / err) if err > 0 else float('inf')
status = 'ok ' if snr > 60 else 'DIFF'
print(f"{status} parity {sys.argv[3]:<18} web-vs-native SNR {snr:7.1f} dB  first >1e-4 deviation at frame {first}")
EOF
  done
else
  echo "node not found - skipping web parity"
fi

"$OUT/dsp_test" stress "$OUT/presets.txt"
