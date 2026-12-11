#!/usr/bin/env python3
"""Builds WebDemo/vektur-interstellar-demo.html: the panel + WebGL port of the Metal visuals + the original
Vektur Vortex Interstellar AudioWorklet. Run from the project root: python3 WebDemo/build.py"""
import json, os, sys
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
import gen_params as G
spec = [dict(id=p[0], name=p[1], short=p[2], section=p[3], kind=p[4], min=p[6], max=p[7], def_=p[8], disp=p[9], strings=p[10]) for p in G.P]
for s in spec: s['def'] = s.pop('def_')
raw = open(os.path.join(ROOT, 'tools', 'web_presets.js.txt')).read()
web = json.loads(raw[raw.index('['):raw.rindex(']') + 1])
presets = [dict(name=w['name'], category=w['category'], values=G.web_to_values(w['params'], w['name'])) for w in web]
proc = open(os.path.join(ROOT, 'Tests', 'web_interstellar_processor.js')).read()
t = open(os.path.join(ROOT, 'WebDemo', 'template.html')).read()
import base64
lfo = dict(screens=G.SCREENS, dests=G.LFO_DESTS, divBeats=[d[1] for d in G.LFO_DIVS])
bd = os.path.join(ROOT, 'WebDemo', 'backdrop.jpg')
if not os.path.exists(bd):
    from PIL import Image
    im = Image.open(os.path.join(ROOT, 'Extension', 'Resources', 'CosmicBackdrop.jpg')); im.thumbnail((1000, 1000)); im.save(bd, quality=70, optimize=True)
uri = 'data:image/jpeg;base64,' + base64.b64encode(open(bd, 'rb').read()).decode()
t = t.replace('/*__LFO__*/', json.dumps(lfo)).replace('/*__BACKDROP__*/', uri)
t = t.replace('/*__PROC__*/', proc).replace('/*__SPEC__*/', json.dumps(spec)).replace('/*__PRESETS__*/', json.dumps(presets))
open(os.path.join(ROOT, 'WebDemo', 'vektur-interstellar-demo.html'), 'w').write(t)
print('built', len(t), 'bytes')
