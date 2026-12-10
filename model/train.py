#!/usr/bin/env python3
"""Train the LeNet-5-style network in the chip and export integer weights.

  14x14x1b  --C1/S2: 4x4 conv, stride 2 (3x3 conv + 2x2 subsampling merged)-->  6x6x12x1b
            --C3:    3x3 conv, partial (grouped) connections as in LeNet-5-->   4x4x24x2b
            --S4:    2x2 sum pooling-->                                         2x2x24
            --OUT:   fully connected (C5/F6/OUT merged)-->                      10 scores

All weights are ternary {-1,0,+1}.  The network is split in G=4 independent
groups; the chip evaluates one group per pass over the image.
Thresholds are converted exactly to integers after training, then fine-tuned.
"""
import argparse, gzip, json, math, os, time
import numpy as np, torch, torch.nn as nn, torch.nn.functional as F

G, N1, N2 = map(int, os.environ.get('CFG', '4,3,6').split(','))
PIX_T = 0.35                      # a 14x14 cell is ink when its 2x2 mean > PIX_T

def load(d, p):
    x = np.frombuffer(gzip.open(f"{d}/{p}-images-idx3-ubyte.gz").read(), np.uint8, offset=16).reshape(-1, 1, 28, 28)
    y = np.frombuffer(gzip.open(f"{d}/{p}-labels-idx1-ubyte.gz").read(), np.uint8, offset=8)
    return torch.from_numpy(x.copy()).float() / 255, torch.from_numpy(y.copy()).long()

def to_bits(x): return (F.avg_pool2d(x, 2) > PIX_T).float() * 2 - 1

def augment(x, k):
    n = x.shape[0]; u = lambda r: (torch.rand(n) - .5) * 2 * r * k
    a, sx, sy, sh = u(math.radians(10)), 1 + u(.1), 1 + u(.1), u(.12)
    c, s = torch.cos(a), torch.sin(a)
    th = torch.stack([torch.stack([c * sx, -s * sy + sh, u(1.4 / 14)], 1), torch.stack([s * sx, c * sy, u(1.4 / 14)], 1)], 1)
    x = F.grid_sample(x, F.affine_grid(th, x.shape, align_corners=False), align_corners=False)
    return (x * (1 + u(.3)).view(-1, 1, 1, 1)).clamp(0, 1)

class Sign(torch.autograd.Function):
    @staticmethod
    def forward(c, x): c.save_for_backward(x); return torch.where(x >= 0, 1., -1.)
    @staticmethod
    def backward(c, g): x, = c.saved_tensors; return g * (x.abs() < 1.5).float() * (1.2 - x.abs() * .6).clamp(0)
class Act2(torch.autograd.Function):                          # 2-bit clipped ReLU: 0..3
    @staticmethod
    def forward(c, x): c.save_for_backward(x); return torch.floor(x).clamp(0, 3)
    @staticmethod
    def backward(c, g): x, = c.saved_tensors; return g * ((x > -.5) & (x < 4.5)).float()

def tern(w): return torch.round(w.clamp(-1, 1))
def q(w, pr):                                                # real -> ternary blend
    h = tern(w)
    return w + (h - w).detach() if pr >= 1 else w + ((h - w) * pr).detach()

class Net(nn.Module):
    def __init__(s):
        super().__init__(); mk = lambda *sh: nn.Parameter(torch.rand(*sh) * 2 - 1)
        s.w1, s.w3, s.wo = mk(G * N1, 1, 4, 4), mk(G * N2, N1, 3, 3), mk(10, G * N2, 2, 2)
        s.t1, s.t3, s.bo = nn.Parameter(torch.zeros(G * N1)), nn.Parameter(torch.full((G * N2,), 1.2)), nn.Parameter(torch.zeros(10)); s.g1 = nn.Parameter(torch.ones(G * N1))
        for n, k in (("m1", G * N1), ("v1", G * N1), ("m3", G * N2)): s.register_buffer(n, torch.ones(k))
        s.T = None                                           # integer thresholds once frozen
    def forward(s, x, pr=1.):
        w1, w3, wo = q(s.w1, pr), q(s.w3, pr), q(s.wo, pr); V = lambda t: t.view(1, -1, 1, 1)
        a = F.conv2d(x, w1, stride=2)
        if s.T is None:
            if s.training:
                m, v = a.mean((0, 2, 3)), a.var((0, 2, 3))
                with torch.no_grad(): s.m1.lerp_(m, .1); s.v1.lerp_(v, .1)
            else: m, v = s.m1, s.v1
            a = Sign.apply(((a - V(m)) / V(v + 1e-5).sqrt() + V(s.t1)) * V(s.g1.clamp(.2, 5)))
        else:
            nz = tern(s.w1).abs().sum((1, 2, 3)).detach()    # sum = 2*matches - nz
            a = Sign.apply((a + V(nz) - 2 * V(s.T[0]) + .5) / V(s.v1 + 1e-5).sqrt())
        b = F.conv2d(a, w3, groups=G)
        if s.T is None:
            if s.training:
                m = b.mean((0, 2, 3))
                with torch.no_grad(): s.m3.lerp_(m, .1)
            else: m = s.m3
            b = Act2.apply((b - V(m)) / 2 + V(s.t3))
        else:
            nz = tern(s.w3).abs().sum((1, 2, 3)).detach()
            b = Act2.apply((b + V(nz)) / 2 - V(s.T[1]) + .01)
        bo = s.bo + (s.bo.round() - s.bo).detach() if s.T is not None else s.bo
        return F.conv2d(F.avg_pool2d(b, 2) * 4, wo).flatten(1) + bo
    def freeze(s):
        n1, n3 = tern(s.w1).abs().sum((1, 2, 3)), tern(s.w3).abs().sum((1, 2, 3))
        T1 = torch.ceil((s.m1 - s.t1 * (s.v1 + 1e-5).sqrt() + n1) / 2 - 1e-4).clamp(0, 17)
        T3 = torch.ceil((s.m3 + n3) / 2 - s.t3 - 1e-4).clamp(0, 28)
        s.T = (T1.detach(), T3.detach())

def teacher(X, Y, path, aug):
    """Small float CNN on the same 1-bit images; its soft outputs guide the ternary network."""
    t = nn.Sequential(nn.Conv2d(1, 24, 3), nn.BatchNorm2d(24), nn.ReLU(), nn.MaxPool2d(2), nn.Conv2d(24, 48, 3), nn.BatchNorm2d(48),
                      nn.ReLU(), nn.MaxPool2d(2), nn.Flatten(), nn.Linear(192, 96), nn.BatchNorm1d(96), nn.ReLU(), nn.Linear(96, 10))
    if os.path.exists(path): t.load_state_dict(torch.load(path)); return t.eval()
    opt = torch.optim.Adam(t.parameters(), 3e-3); E = 10; st = 0
    for ep in range(E):
        for idx in torch.randperm(len(X))[:len(X) // 256 * 256].view(-1, 256):
            for g in opt.param_groups: g["lr"] = 3e-3 * (1 - st / (E * (len(X) // 256))) + 1e-5
            loss = F.cross_entropy(t(to_bits(augment(X[idx], aug))), Y[idx]); opt.zero_grad(); loss.backward(); opt.step(); st += 1
    torch.save(t.state_dict(), path); return t.eval()

def evaluate(m, xb, y):
    m.eval()
    with torch.no_grad(): return (torch.cat([m(b) for b in xb.split(2000)]).argmax(1) == y).float().mean().item()

def tune(m, xb, y, rounds):
    """Coordinate descent on the integer thresholds and output biases (loss on training data)."""
    m.eval()
    with torch.no_grad():
        for r in range(rounds):
            k = torch.randperm(len(xb))[:12000]; xs, ys = xb[k], y[k]
            L = lambda: F.cross_entropy(m(xs) * .15, ys).item()
            cur = L(); moved = 0
            for t in (m.T[0], m.T[1], m.bo.data):
                for i in range(len(t)):
                    for d in (1., -1.):
                        t[i] += d; l = L()
                        if l < cur - 1e-5: cur = l; moved += 1; break
                        t[i] -= d
            if not moved: break

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--data", default="mnist"); p.add_argument("--out", default="weights.json")
    p.add_argument("--epochs", type=int, default=80); p.add_argument("--seed", type=int, default=1)
    p.add_argument("--lr", type=float, default=1e-2); p.add_argument("--aug", type=float, default=.5)
    p.add_argument("--scale", type=float, default=.12); p.add_argument("--l1", type=float, default=0.); p.add_argument("--kd", type=float, default=0.); p.add_argument("--teacher", default="/tmp/teacher.pt")
    p.add_argument("--tune", type=int, default=2)
    a = p.parse_args(); torch.manual_seed(a.seed); torch.set_num_threads(1)
    X, Y = load(a.data, "train"); Xt, Yt = load(a.data, "t10k"); Xt = to_bits(Xt)
    # the last 5000 training images choose the epoch and seed; the test set is only reported
    Xva = X[55000:]; Xv, Yv, X, Y = to_bits(X[55000:]), Y[55000:], X[:55000], Y[:55000]
    m = Net(); opt = torch.optim.Adam(m.parameters(), lr=a.lr); B = 256
    n = len(X) // B; tot = a.epochs * n; st = 0; t0 = time.time()
    T = teacher(X, Y, a.teacher, a.aug) if a.kd else None
    if T: print('teacher', evaluate(T, Xv, Yv), flush=True)
    for ep in range(a.epochs):
        m.train()
        for idx in torch.randperm(len(X))[:n * B].view(-1, B):
            for g in opt.param_groups: g["lr"] = a.lr * .5 * (1 + math.cos(math.pi * st / tot)) + 1e-5
            x = to_bits(augment(X[idx], a.aug) if a.aug else X[idx])
            o = m(x, min(1, 2 * st / tot)) * a.scale; loss = F.cross_entropy(o, Y[idx])
            if T:
                with torch.no_grad(): soft = F.softmax(T(x) / 2, 1)
                loss = (1 - a.kd) * loss + a.kd * 4 * F.kl_div(F.log_softmax(o / 2, 1), soft, reduction="batchmean")
            if a.l1: loss = loss + a.l1 * sum(w.abs().sum() for w in (m.w1, m.w3, m.wo)) / 1800
            opt.zero_grad(); loss.backward(); opt.step(); st += 1
            with torch.no_grad():
                for w in (m.w1, m.w3, m.wo): w.clamp_(-1, 1)
    # exact statistics -> integer thresholds (lossless), then tune the integers on training data
    xa = torch.cat([to_bits(augment(X[k:k + 5000], a.aug) if a.aug else X[k:k + 5000]) for k in range(0, 55000, 5000)])
    with torch.no_grad():
        o = F.conv2d(xa, tern(m.w1), stride=2); m.m1.copy_(o.mean((0, 2, 3))); m.v1.copy_(o.var((0, 2, 3)))
        s1 = Sign.apply((o - m.m1.view(1, -1, 1, 1)) / (m.v1 + 1e-5).sqrt().view(1, -1, 1, 1) + m.t1.view(1, -1, 1, 1))
        m.m3.copy_(F.conv2d(s1, tern(m.w3), groups=G).mean((0, 2, 3)))
    v0 = evaluate(m, Xv, Yv); m.freeze(); m.bo.data.round_(); v1 = evaluate(m, Xv, Yv)
    tune(m, xa, Y, a.tune)
    torch.manual_seed(0); va = evaluate(m, to_bits(augment(Xva, .7)), Yv)   # distorted validation images
    val = evaluate(m, Xv, Yv); te = evaluate(m, Xt, Yt); I = lambda t: t.round().int().tolist()
    nz = sum(int(tern(w).abs().sum()) for w in (m.w1, m.w3, m.wo)); nw = sum(w.numel() for w in (m.w1, m.w3, m.wo))
    print(f"{G},{N1},{N2} nz={nz}/{nw} l1={a.l1} seed={a.seed} aug={a.aug} lr={a.lr} sc={a.scale} real_thr={v0:.4f} int={v1:.4f} val={val:.4f} val_distorted={va:.4f} test={te:.4f} {time.time()-t0:.0f}s", flush=True)
    json.dump(dict(G=G, N1=N1, N2=N2, pix_t=PIX_T, val=val, val_distorted=va, test=te, w1=I(tern(m.w1)), w3=I(tern(m.w3)), wo=I(tern(m.wo)),
                   t1=I(m.T[0]), t3=I(m.T[1]), bo=I(m.bo)), open(a.out, "w"))
if __name__ == "__main__": main()
