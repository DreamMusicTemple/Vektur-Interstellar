#!/usr/bin/env bash
# Builds the performance / reliability harness the way Xcode builds Release (-Os, no FP contraction) and runs it.
#   Tests/run_bench.sh [out-dir]      writes one log per test into out-dir (default Tests/build/bench)
set -euo pipefail
cd "$(dirname "$0")"
OUT=${1:-build/bench}; mkdir -p "$OUT"
CXX=${CXX:-clang++}
$CXX -std=c++20 -Os -ffp-contract=off -o "$OUT/bench" bench.cpp ../Core/InterstellarEngine.cpp
python3 - "$OUT" <<'PY'
import json, sys
d = json.load(open('presets_au.json'))
with open(sys.argv[1] + '/presets.txt', 'w') as f:
    for p in d:
        f.write('# ' + p['name'] + '\n')
        for k, v in p['au'].items(): f.write(f'{k} {v}\n')
PY
B="$OUT/bench"; P="$OUT/presets.txt"
for cfg in "44100 256" "48000 64" "48000 256" "48000 1024" "96000 128" "96000 512"; do
  set -- $cfg; "$B" perf "$P" $1 $2 12 > "$OUT/perf_$1_$2.txt"; tail -1 "$OUT/perf_$1_$2.txt"
done
for cfg in "48000 64" "48000 256" "96000 64" "96000 256"; do set -- $cfg; "$B" maxload $1 $2 | tee "$OUT/maxload_$1_$2.txt"; done
for cfg in "48000 128" "96000 64"; do set -- $cfg; "$B" quality $1 $2 | tee "$OUT/quality_$1_$2.txt"; done
"$B" nan "$P" > "$OUT/nan.txt" || true; tail -1 "$OUT/nan.txt"
"$B" clicks 48000 | tee "$OUT/clicks.txt"
"$B" bypass 48000 | tee "$OUT/bypass.txt"
"$B" rates | tee "$OUT/rates.txt" | tail -1
