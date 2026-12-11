#!/usr/bin/env python3
"""
Single source of truth for Vektur Interstellar's parameters and factory presets.

Generates:
  Core/InterstellarParamIDs.hpp            (C++ addresses, ranges, defaults - used by the DSP kernel)
  Extension/Parameters/ParameterSpecs.swift (Swift AUParameter specs - used by the AU + UI)
  Extension/Parameters/FactoryPresets.swift (the 24 Interstellar presets from Vektur Vortex)

Run from the project root:  python3 tools/gen_params.py
Never hand-edit the generated files; edit the tables below and re-run.
"""
import json, os, re

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

NOTES = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B']
# Tempo-sync divisions. Beats per segment (quarter note = 1 beat).
DIVS = [('1/32', 0.125), ('1/16', 0.25), ('1/8', 0.5), ('1/4t', 2.0/3.0), ('1/4', 1.0), ('1/4.', 1.5),
        ('1/2', 2.0), ('1/2.', 3.0), ('1/1', 4.0), ('1/1.', 6.0), ('2/1', 8.0), ('4/1', 16.0)]

# kind: cont (continuous), int (stepped integer), enum (indexed with strings), bool, trig (momentary)
# unit: generic | seconds | decibels | semitones | ratio | boolean | indexed
# disp: how the panel formats the value: pct, sec, db, st, x, int, enum, bool, ms
P = [
    # id,          name,                 short,     section,    kind,  unit,       min,   max,  default, disp, strings
    ('source',     'Source',             'SOURCE',  'source',   'enum', 'indexed',   0,     1,    0,   'enum', ['Live', 'Capture']),
    ('freeze',     'Freeze',             'FREEZE',  'source',   'bool', 'boolean',   0,     1,    0,   'bool', None),
    ('capture',    'Capture',            'CAPTURE', 'source',   'trig', 'boolean',   0,     1,    0,   'bool', None),
    ('captureLen', 'Capture Length',     'CAP LEN', 'source',   'cont', 'seconds',   0.25,  16,   4,   'sec',  None),
    ('span',       'Live Span',          'SPAN',    'source',   'cont', 'seconds',   1,     16,   8,   'sec',  None),
    ('tonal',      'Tonal Focus',        'TONAL',   'bands',    'cont', 'generic',   0,     1,    0.5, 'pct',  None),
    ('band1',      'Band 1 Sub',         'SUB',     'bands',    'cont', 'decibels', -48,    12,   0,   'db',   None),
    ('band2',      'Band 2 Low',         'LOW',     'bands',    'cont', 'decibels', -48,    12,   0,   'db',   None),
    ('band3',      'Band 3 Low-Mid',     'LO-MID',  'bands',    'cont', 'decibels', -48,    12,   0,   'db',   None),
    ('band4',      'Band 4 High-Mid',    'HI-MID',  'bands',    'cont', 'decibels', -48,    12,   0,   'db',   None),
    ('band5',      'Band 5 High',        'HIGH',    'bands',    'cont', 'decibels', -48,    12,   0,   'db',   None),
    ('band6',      'Band 6 Air',         'AIR',     'bands',    'cont', 'decibels', -48,    12,   0,   'db',   None),
    ('segments',   'Segments',           'SEGMENTS','chop',     'int',  'indexed',   1,     16,   4,   'int',  None),
    ('segSync',    'Tempo Sync',         'SYNC',    'chop',     'bool', 'boolean',   0,     1,    0,   'bool', None),
    ('segDiv',     'Sync Division',      'DIVISION','chop',     'enum', 'indexed',   0,     len(DIVS) - 1, 8, 'enum', [d[0] for d in DIVS]),
    ('segTime',    'Segment Time',       'TIME',    'chop',     'cont', 'seconds',   0.25,  16,   4,   'sec',  None),
    ('segOrder',   'Segment Order',      'ORDER',   'chop',     'enum', 'indexed',   0,     4,    0,   'enum', ['Forward', 'Reverse', 'Random', 'Walk', 'Ping-Pong']),
    ('stretch',    'Stretch',            'STRETCH', 'chop',     'cont', 'ratio',     1,     50,   8,   'x',    None),
    ('bloom',      'Bloom',              'BLOOM',   'chop',     'cont', 'generic',   0,     1,    0.5, 'pct',  None),
    ('density',    'Density',            'DENSITY', 'particle', 'cont', 'generic',   0,     1,    0.5, 'pct',  None),
    ('life',       'Particle Life',      'LIFE',    'particle', 'cont', 'seconds',   0.5,   20,   6,   'sec',  None),
    ('pitchUp',    'Pitch Up Range',     'UP ST',   'particle', 'int',  'semitones', 0,     24,   12,  'st',   None),
    ('upProb',     'Pitch Up Chance',    'UP %',    'particle', 'cont', 'generic',   0,     1,    0.4, 'pct',  None),
    ('pitchDown',  'Pitch Down Range',   'DOWN ST', 'particle', 'int',  'semitones', 0,     24,   12,  'st',   None),
    ('downProb',   'Pitch Down Chance',  'DOWN %',  'particle', 'cont', 'generic',   0,     1,    0.3, 'pct',  None),
    ('body',       'Body',               'BODY',    'particle', 'cont', 'generic',   0,     1,    0.7, 'pct',  None),
    ('particles',  'Particles',          'PARTICLE','particle', 'cont', 'generic',   0,     1,    0.8, 'pct',  None),
    ('spread',     'Particle Spread',    'SPREAD',  'particle', 'cont', 'generic',   0,     1,    0.8, 'pct',  None),
    ('snap',       'Pitch Snap',         'SNAP',    'harmony',  'enum', 'indexed',   0,     2,    0,   'enum', ['Key', 'Fifths', 'Free']),
    ('scale',      'Scale',              'SCALE',   'harmony',  'enum', 'indexed',   0,     7,    0,   'enum', ['Auto', 'Major', 'Minor', 'Dorian', 'Lydian', 'Pent Maj', 'Pent Min', 'Whole Tone']),
    ('key',        'Key',                'KEY',     'harmony',  'enum', 'indexed',   0,     12,   0,   'enum', ['Auto'] + NOTES),
    ('resonance',  'Resonance',          'RESONATE','harmony',  'cont', 'generic',   0,     1,    0.3, 'pct',  None),
    ('ring',       'Ring Time',          'RING',    'harmony',  'cont', 'seconds',   0.2,   12,   3,   'sec',  None),
    ('strum',      'Strum',              'STRUM',   'harmony',  'cont', 'generic',   0,     1,    0.3, 'pct',  None),
    ('resTune',    'Resonators Tuned From','TUNED', 'harmony',  'enum', 'indexed',   0,     2,    0,   'enum', ['Segment', 'Key', 'Fifths']),
    ('evolve',     'Evolve',             'EVOLVE',  'chop',     'cont', 'generic',   0,     1,    0.4, 'pct',  None),
    ('drift',      'Drift',              'DRIFT',   'chop',     'cont', 'generic',   0,     1,    0.4, 'pct',  None),
    ('space',      'Space',              'SPACE',   'space',    'cont', 'generic',   0,     1,    0.5, 'pct',  None),
    ('size',       'Reverb Size',        'SIZE',    'space',    'cont', 'generic',   0,     1,    0.6, 'pct',  None),
    ('decay',      'Reverb Decay',       'DECAY',   'space',    'cont', 'generic',   0,     1,    0.6, 'pct',  None),
    ('predelay',   'Predelay',           'PRE-DLY', 'space',    'cont', 'seconds',   0,     0.35, 0.03,'ms',   None),
    ('damp',       'Damping',            'DAMP',    'space',    'cont', 'generic',   0,     1,    0.4, 'pct',  None),
    ('revMod',     'Reverb Modulation',  'MOD',     'space',    'cont', 'generic',   0,     1,    0.4, 'pct',  None),
    ('width',      'Width',              'WIDTH',   'space',    'cont', 'generic',   0,     1,    0.8, 'pct',  None),
    ('shimmer',    'Shimmer',            'SHIMMER', 'space',    'cont', 'generic',   0,     1,    0.2, 'pct',  None),
    ('revFreeze',  'Reverb Freeze',      'INFINITE','space',    'bool', 'boolean',   0,     1,    0,   'bool', None),
    ('character',  'Character',          'CHARACTER','master',  'cont', 'generic',   0,     1,    0,   'pct',  None),
    ('mix',        'Mix',                'MIX',     'master',   'cont', 'generic',   0,     1,    1,   'pct',  None),
    ('level',      'Level',              'LEVEL',   'master',   'cont', 'decibels', -36,    12,   0,   'db',   None),
    ('quality',    'Quality',            'QUALITY', 'master',   'enum', 'indexed',   0,     2,    1,   'enum', ['Eco', 'Normal', 'Lush']),
]
NUM_BASE = len(P)

# ------------------------------------------------------------------ LFOs: two per screen, each modulating that screen's dials
SCREENS = ['source', 'bands', 'chop', 'particle', 'harmony', 'space']
# modulation destinations per screen (continuous / integer dials only), in panel order
LFO_DESTS = {
    'source':   ['captureLen', 'span'],
    'bands':    ['tonal', 'band1', 'band2', 'band3', 'band4', 'band5', 'band6'],
    'chop':     ['segments', 'segTime', 'stretch', 'bloom', 'evolve', 'drift'],
    'particle': ['density', 'life', 'body', 'pitchUp', 'upProb', 'particles', 'pitchDown', 'downProb', 'spread'],
    'harmony':  ['resonance', 'ring', 'strum'],
    'space':    ['space', 'size', 'decay', 'predelay', 'damp', 'revMod', 'width', 'shimmer'],
}
LFO_DIVS = [('1/4', 1), ('1/2', 2), ('1 Bar', 4), ('2 Bars', 8), ('4 Bars', 16), ('8 Bars', 32), ('16 Bars', 64), ('32 Bars', 128), ('64 Bars', 256)]
LFO_SHAPES = ['Sine', 'Triangle', 'Ramp Up', 'Ramp Down', 'Square', 'Random', 'Drift']
LFO_FIELDS = ['Rate', 'Sync', 'Div', 'Shape', 'Depth', 'Dest']
SHORT_OF = {p[0]: p[2] for p in P}
for si, sec in enumerate(SCREENS):
    for n in (1, 2):
        b = f'{sec}Lfo{n}'; nm = f'{sec.capitalize()} LFO {n}'
        P.append((b + 'Rate',  nm + ' Rate',  'RATE',  sec, 'cont', 'hertz',    0.005, 10, 0.08, 'hz', None))
        P.append((b + 'Sync',  nm + ' Sync',  'SYNC',  sec, 'bool', 'boolean',  0, 1, 1, 'bool', None))
        P.append((b + 'Div',   nm + ' Length','LENGTH',sec, 'enum', 'indexed',  0, len(LFO_DIVS) - 1, 4, 'enum', [d[0] for d in LFO_DIVS]))
        P.append((b + 'Shape', nm + ' Shape', 'SHAPE', sec, 'enum', 'indexed',  0, len(LFO_SHAPES) - 1, 0, 'enum', LFO_SHAPES))
        P.append((b + 'Depth', nm + ' Depth', 'DEPTH', sec, 'cont', 'generic', -1, 1, 0.5, 'bipct', None))
        P.append((b + 'Dest',  nm + ' Destination', 'DEST', sec, 'enum', 'indexed', 0, len(LFO_DESTS[sec]),
                  0, 'enum', ['None'] + [SHORT_OF[d] for d in LFO_DESTS[sec]]))

# A few factory presets show the LFOs off (values are AU-space: dest index, shape index, etc.)
def _lfo(sec, n, dest, shape='Sine', depth=0.4, rate=0.08, sync=None, div='4 Bars'):
    b = f'{sec}Lfo{n}'
    return {b + 'Dest': LFO_DESTS[sec].index(dest) + 1, b + 'Shape': LFO_SHAPES.index(shape), b + 'Depth': depth,
            b + 'Rate': rate, b + 'Sync': 1 if sync else 0, b + 'Div': [d[0] for d in LFO_DIVS].index(div)}
LFO_PRESETS = {
    'First Light':     {**_lfo('particle', 1, 'density', depth=0.35, sync=True, div='4 Bars'), **_lfo('space', 1, 'shimmer', 'Drift', 0.4, 0.04)},
    'Aurora Choir':    _lfo('particle', 2, 'spread', depth=0.4, rate=0.07),
    'Glass Cathedral': {**_lfo('space', 1, 'size', depth=0.25, sync=True, div='16 Bars'), **_lfo('space', 2, 'width', 'Drift', 0.5, 0.02)},
    'Nebula Bloom':    {**_lfo('chop', 1, 'bloom', 'Triangle', 0.4, 0.03), **_lfo('bands', 1, 'band6', 'Drift', 0.5, 0.05)},
    'Orbit Loop':      {**_lfo('chop', 1, 'stretch', 'Ramp Up', 0.3, sync=True, div='8 Bars'), **_lfo('harmony', 1, 'strum', depth=0.5, rate=0.06)},
    'Event Horizon':   _lfo('space', 1, 'decay', 'Drift', 0.3, 0.015),
}

def camel_upper(s):
    return s[0].upper() + s[1:]

def fnum(x):
    v = float(x)
    s = repr(v)
    return s

# ------------------------------------------------------------------ C++
def gen_cpp():
    lines = ['// GENERATED by tools/gen_params.py - do not edit by hand.',
             '#pragma once', '#include <cstdint>', '', 'namespace vi {', '',
             'enum ParamAddress : uint32_t {']
    for i, p in enumerate(P):
        lines.append(f'    kParam{camel_upper(p[0])} = {i},')
    lines.append(f'    kNumParams = {len(P)}')
    lines.append('};')
    lines.append('')
    lines.append('struct ParamRange { float min, max, def; };')
    lines.append('static constexpr ParamRange kParamRanges[kNumParams] = {')
    for p in P:
        lines.append(f'    {{ {float(p[6])}f, {float(p[7])}f, {float(p[8])}f }}, // {p[0]}')
    lines.append('};')
    lines.append('')
    lines.append('// Beats per segment for each Sync Division index.')
    lines.append(f'static constexpr double kDivisionBeats[{len(DIVS)}] = {{ ' + ', '.join(repr(d[1]) for d in DIVS) + ' };')
    lines.append(f'static constexpr int kNumDivisions = {len(DIVS)};')
    lines.append('')
    lines.append('// ---- LFOs: 2 per screen, 6 consecutive parameters each (Rate, Sync, Div, Shape, Depth, Dest)')
    lines.append(f'static constexpr int kNumBaseParams = {NUM_BASE};')
    lines.append(f'static constexpr int kNumLfos = {len(SCREENS) * 2};')
    lines.append('static constexpr int kLfoFieldCount = 6;')
    lines.append('enum LfoField { kLfoRate = 0, kLfoSync, kLfoDiv, kLfoShape, kLfoDepth, kLfoDest };')
    lines.append(f'static constexpr double kLfoDivBeats[{len(LFO_DIVS)}] = {{ ' + ', '.join(str(float(d[1])) for d in LFO_DIVS) + ' };')
    lines.append(f'static constexpr int kNumLfoDivs = {len(LFO_DIVS)};')
    mx = max(len(v) for v in LFO_DESTS.values())
    lines.append(f'static constexpr int kLfoMaxDests = {mx};')
    lines.append('// destination index 1..n of screen s -> parameter address (index 0 = none)')
    lines.append(f'static constexpr int kLfoDestCount[{len(SCREENS)}] = {{ ' + ', '.join(str(len(LFO_DESTS[sc])) for sc in SCREENS) + ' };')
    lines.append(f'static constexpr uint32_t kLfoDestTable[{len(SCREENS)}][{mx}] = {{')
    for sc in SCREENS:
        ids = [f'kParam{camel_upper(d)}' for d in LFO_DESTS[sc]] + ['0'] * (mx - len(LFO_DESTS[sc]))
        lines.append('    { ' + ', '.join(ids) + ' },')
    lines.append('};')
    lines.append('')
    lines.append('} // namespace vi')
    open(os.path.join(ROOT, 'Core', 'InterstellarParamIDs.hpp'), 'w').write('\n'.join(lines) + '\n')

# ------------------------------------------------------------------ Swift
UNIT = {'hertz': '.hertz', 'generic': '.generic', 'seconds': '.seconds', 'decibels': '.decibels', 'semitones': '.relativeSemiTones',
        'ratio': '.ratio', 'boolean': '.boolean', 'indexed': '.indexed'}
KIND = {'cont': '.continuous', 'int': '.integer', 'enum': '.choice', 'bool': '.toggle', 'trig': '.momentary'}
DISP = {'pct': '.percent', 'sec': '.seconds', 'db': '.decibels', 'st': '.semitones', 'x': '.multiplier',
        'int': '.integer', 'enum': '.choice', 'bool': '.onOff', 'ms': '.milliseconds', 'hz': '.hertz', 'bipct': '.bipolarPercent'}

def swift_str(s):
    return '"' + s.replace('"', '\\"') + '"'

def gen_swift():
    L = ['// GENERATED by tools/gen_params.py - do not edit by hand.',
         'import AudioToolbox', '',
         '/// Parameter addresses. Must match Core/InterstellarParamIDs.hpp (both are generated from the same table).',
         'public enum ISParam: AUParameterAddress, CaseIterable {']
    for i, p in enumerate(P):
        L.append(f'    case {p[0]} = {i}')
    L.append('}')
    L.append('')
    L.append('public extension ISParamSpec {')
    L.append('    static let all: [ISParamSpec] = [')
    for i, p in enumerate(P):
        strings = 'nil' if p[10] is None else '[' + ', '.join(swift_str(s) for s in p[10]) + ']'
        L.append(f'        ISParamSpec(param: .{p[0]}, identifier: {swift_str(p[0])}, name: {swift_str(p[1])}, '
                 f'short: {swift_str(p[2])}, section: .{p[3]}, kind: {KIND[p[4]]}, unit: {UNIT[p[5]]}, '
                 f'min: {fnum(p[6])}, max: {fnum(p[7])}, defaultValue: {fnum(p[8])}, display: {DISP[p[9]]}, valueStrings: {strings}),')
    L.append('    ]')
    L.append('}')
    L.append('')
    L.append('public enum ISLfoTable {')
    L.append(f'    public static let screens: [ISSection] = [' + ', '.join('.' + sc for sc in SCREENS) + ']')
    L.append('    /// Destinations per screen, in the order of the LFO destination menu (after "None").')
    L.append('    public static let destinations: [ISSection: [ISParam]] = [')
    for sc in SCREENS:
        L.append(f'        .{sc}: [' + ', '.join('.' + d for d in LFO_DESTS[sc]) + '],')
    L.append('    ]')
    L.append(f'    public static let divisionBeats: [Double] = [' + ', '.join(str(float(d[1])) for d in LFO_DIVS) + ']')
    L.append(f'    public static let firstAddress: AUParameterAddress = {NUM_BASE}')
    L.append('}')
    open(os.path.join(ROOT, 'Extension', 'Parameters', 'ParameterSpecs.swift'), 'w').write('\n'.join(L) + '\n')

# ------------------------------------------------------------------ Presets
def web_to_values(params, name=None):
    """Convert one Vektur Vortex web preset (string enums, key -1..11) to AU parameter values."""
    out = {}
    for p in P:
        pid, kind, strings = p[0], p[4], p[10]
        if pid == 'capture':
            continue
        if pid not in params:
            v = p[8]
        else:
            raw = params[pid]
            if pid == 'key':
                v = 0 if raw < 0 else (int(raw) % 12) + 1
            elif pid == 'segDiv':
                v = [d[0] for d in DIVS].index(raw)
            elif pid in ('source', 'segOrder', 'snap', 'scale', 'resTune', 'quality'):
                web = {
                    'source': ['live', 'capture'],
                    'segOrder': ['forward', 'reverse', 'random', 'walk', 'pingpong'],
                    'snap': ['key', 'fifths', 'free'],
                    'scale': ['auto', 'major', 'minor', 'dorian', 'lydian', 'pentMajor', 'pentMinor', 'whole'],
                    'resTune': ['segment', 'key', 'fifths'],
                    'quality': ['eco', 'normal', 'lush'],
                }[pid]
                v = web.index(raw)
            elif isinstance(raw, bool):
                v = 1 if raw else 0
            else:
                v = raw
        v = max(p[6], min(p[7], v))
        out[pid] = v
    if name in LFO_PRESETS:
        out.update(LFO_PRESETS[name])
    return out

def gen_presets():
    s = open(os.path.join(ROOT, 'tools', 'web_presets.js.txt')).read()
    data = json.loads(s[s.index('['):s.rindex(']') + 1])
    L = ['// GENERATED by tools/gen_params.py from the Vektur Vortex Interstellar presets - do not edit by hand.',
         'import AudioToolbox', '',
         'public struct ISFactoryPreset {',
         '    public let name: String',
         '    public let category: String',
         '    public let values: [ISParam: AUValue]',
         '}', '',
         'public enum ISFactoryPresets {',
         '    public static let all: [ISFactoryPreset] = [']
    for pr in data:
        vals = web_to_values(pr['params'], pr['name'])
        body = ', '.join(f'.{k}: {fnum(v)}' for k, v in vals.items())
        L.append(f'        ISFactoryPreset(name: {swift_str(pr["name"])}, category: {swift_str(pr["category"])}, values: [{body}]),')
    L.append('    ]')
    L.append('}')
    open(os.path.join(ROOT, 'Extension', 'Parameters', 'FactoryPresets.swift'), 'w').write('\n'.join(L) + '\n')
    # Also emit JSON for the Linux tests
    json.dump([{'name': pr['name'], 'web': pr['params'], 'au': web_to_values(pr['params'], pr['name'])} for pr in data],
              open(os.path.join(ROOT, 'Tests', 'presets_au.json'), 'w'), indent=1)
    return len(data)

if __name__ == '__main__':
    gen_cpp(); gen_swift(); n = gen_presets()
    print(f'{len(P)} parameters, {n} presets generated')
