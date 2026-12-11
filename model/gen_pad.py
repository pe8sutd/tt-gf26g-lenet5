#!/usr/bin/env python3
"""Copy model/weights.json and pad/tt_bridge.py into pad/index.html."""
import json, os, re
here = os.path.dirname(os.path.abspath(__file__)); p = os.path.join(here, "..", "pad", "index.html")
w = json.load(open(os.path.join(here, "weights.json"))); s = open(p).read()
s = re.sub(r"(// WEIGHTS-BEGIN\n).*?(// WEIGHTS-END)", lambda m: m[1] + "const W = " + json.dumps(w, separators=(",", ":")) + ";\n" + m[2], s, flags=re.S)
b = open(os.path.join(here, "..", "pad", "tt_bridge.py")).read()
s = re.sub(r"(// BRIDGE-BEGIN\n).*?(// BRIDGE-END)", lambda m: m[1] + "const BRIDGE = " + json.dumps(b) + ";\n" + m[2], s, flags=re.S)
open(p, "w").write(s)
