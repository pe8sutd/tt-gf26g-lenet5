#!/usr/bin/env python3
"""Integer reference model of the chip (pure Python, no dependencies)."""
import json, os

class Golden:
    def __init__(s, path=None):
        here = os.path.dirname(os.path.abspath(__file__))
        s.w = json.load(open(path or os.path.join(here, "weights.json")))

    def scores(s, img):
        """img: 14 strings/lists of 14 pixels, 1 = ink.  Returns the ten class scores."""
        W, G, N1, N2 = s.w, s.w["G"], s.w["N1"], s.w["N2"]
        px = [[1 if int(v) else 0 for v in r] for r in img]
        out = list(W["bo"])
        hits = lambda ws, xs: sum(1 for w, x in zip(ws, xs) if w and (w > 0) == bool(x))
        for g in range(G):
            s2 = []
            for m in range(N1):
                k = sum(W["w1"][g * N1 + m][0], [])
                s2.append([[int(hits(k, [px[2*r+i][2*c+j] for i in range(4) for j in range(4)]) >= W["t1"][g * N1 + m])
                            for c in range(6)] for r in range(6)])
            for n in range(N2):
                f = g * N2 + n; k = W["w3"][f]
                for r in range(4):
                    for c in range(4):
                        p = sum(hits(sum(k[m], []), [s2[m][r+i][c+j] for i in range(3) for j in range(3)]) for m in range(N1))
                        act = max(0, min(3, p - W["t3"][f]))
                        for d in range(10):
                            out[d] += W["wo"][d][f][r // 2][c // 2] * act
        return out

    def classify(s, img):
        o = s.scores(img)
        return o.index(max(o))

def frame(img):
    """Bytes the writing pad sends for one image: 40 x (header + 28 pixel bytes)."""
    body = []
    for r in img:
        for half in (r[:7], r[7:]):
            body.append(sum((1 if int(v) else 0) << (i + 1) for i, v in enumerate(half)))
    return bytes(b for c in range(10) for g in range(4) for b in [c << 3 | g << 1 | 1] + body)
