# SPDX-FileCopyrightText: 2026 Michael Goerz
# SPDX-License-Identifier: MIT
#
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "scipy"]
# ///
"""Finds the grid lines and the sheet's edges in the raw pages of a grid scan.

Usage: uv run extract.py SESSION_FOLDER OUTPUT_FOLDER

For every raw page (sheet-NNN-front.ppm, sheet-NNN-back.ppm) it writes
OUTPUT_FOLDER/sheet-NNN-SIDE.npz with
  X[b, i]  column of the i-th line along the feed (i = 0..190 from the left)
           in the band of rows centered at yb[b]
  Y[c, j]  row of the j-th line across the feed (j = 0..250 from the top)
           in the band of columns centered at xc[c]
  left[b], right[b]   the sheet's side edges in the bands of rows
  top[c], bottom[c]   the sheet's leading and trailing edges in the bands of columns
Positions are in pixels of the raw page, pixel centers at integers; NaN where
nothing was found.
"""
import sys, glob, os, numpy as np
from scipy.ndimage import maximum_filter1d, uniform_filter1d

BAND = 16          # rows (or columns) per band; the median over a band removes the other line family
PITCH = 300 / 25.4  # nominal pixels per millimeter


def load(path):
    with open(path, "rb") as f:
        assert f.readline().strip() == b"P6"
        w, h = map(int, f.readline().split()); f.readline()
        a = np.frombuffer(f.read(), np.uint8).reshape(h, w, 3)
    return a.astype(np.float32).mean(axis=2)


def darkness(P):
    paper = maximum_filter1d(uniform_filter1d(P, 3, mode="nearest"), 15, mode="nearest")
    return np.clip(paper - P, 0, None)


def measure(d, pred, hw=4, rounds=3):
    """Centroid of the dark dip near each predicted position, and the dip's area."""
    n = len(d); offs = np.arange(-hw, hw + 1); pos = np.asarray(pred, float).copy()
    for _ in range(rounds):
        c = np.clip(np.rint(pos).astype(int), hw, n - hw - 1)
        ii = c[:, None] + offs[None, :]
        w = d[ii]; peak = w.max(axis=1)
        w2 = np.clip(w - 0.25 * peak[:, None], 0, None); s = w2.sum(axis=1)
        pos = np.where(s > 0, (w2 * ii).sum(axis=1) / np.where(s > 0, s, 1), pos)
    return pos, w.sum(axis=1)


def find_lattice(P, nlines):
    """Index 0..nlines-1 of the grid's lines in one profile: (positions, areas).

    The pitch is followed from line to line, because along the feed it changes
    by a few percent within a sheet.
    """
    d = darkness(P); ds = uniform_filter1d(d, 3, mode="nearest")
    thr = 0.3 * np.percentile(ds, 98)
    pk = np.where((ds[1:-1] >= ds[:-2]) & (ds[1:-1] > ds[2:]) & (ds[1:-1] > thr))[0] + 1
    pos, area = measure(d, pk); pos, first = np.unique(np.round(pos, 3), return_index=True); area = area[first]
    step = np.diff(pos); pitch0 = np.median(step[(step > 0.8 * PITCH) & (step < 1.2 * PITCH)])
    start = int(np.argmin(np.abs(pos - len(P) / 2))); chain = [start]
    for direction in (1, -1):
        cur = start; recent = [pitch0] * 5
        while True:
            want = pos[cur] + direction * np.median(recent)
            nxt = int(np.argmin(np.abs(pos - want)))
            if nxt == cur or abs(pos[nxt] - want) > 0.25 * pitch0: break
            recent = recent[1:] + [abs(pos[nxt] - pos[cur])]; cur = nxt
            chain.append(cur)
    chain = np.array(sorted(chain)); cpos, carea = pos[chain], area[chain]; k = np.arange(len(chain))
    heavy = max(range(10), key=lambda h: np.median(carea[k % 10 == h]))
    hk = k[k % 10 == heavy]; ha = carea[hk]
    present = ha > 0.6 * np.median(ha)
    mid = len(hk) // 2; lo = mid
    while lo > 0 and present[lo - 1]: lo -= 1
    hi = mid
    while hi < len(hk) - 1 and present[hi + 1]: hi += 1
    want = (nlines - 1) // 10 + 1
    if hi - lo + 1 != want:
        raise RuntimeError(f"found {hi - lo + 1} heavy lines, expected {want}")
    sel = slice(hk[lo], hk[hi] + 1)
    assert hk[hi] - hk[lo] + 1 == nlines
    return cpos[sel], carea[sel]


def track(g, nlines):
    """Line positions in every band of rows of g, for the lines that run down the rows."""
    h, w = g.shape; nb = h // BAND
    centers = np.arange(nb) * BAND + (BAND - 1) / 2
    out = np.full((nb, nlines), np.nan)
    start = nb // 2
    prof = lambda b: np.median(g[b * BAND:(b + 1) * BAND], axis=0)
    pos0, ref = find_lattice(prof(start), nlines)
    out[start] = pos0
    for direction in (1, -1):
        last = pos0.copy(); b = start + direction; misses = 0
        while 0 <= b < nb and misses < 4:
            pos, area = measure(darkness(prof(b)), last)
            ok = (area > 0.4 * ref) & (np.abs(pos - last) < 2.5)
            if ok.sum() > 0.7 * nlines:
                out[b, ok] = pos[ok]; last = np.where(ok, pos, last + np.median((pos - last)[ok])); misses = 0
            else:
                misses += 1
            b += direction
    return centers, out


def edge(P, lo, hi, rising):
    """Where the profile P steps between backing and paper inside [lo, hi): the half-height crossing."""
    seg = uniform_filter1d(P[lo:hi], 3, mode="nearest")
    dd = np.diff(seg); k = int(np.argmax(dd) if rising else np.argmin(dd))
    a, b = max(0, k - 6), min(len(seg), k + 8)
    inner = seg[k + 3:b] if rising else seg[a:max(a + 1, k - 2)]
    outer = seg[a:max(a + 1, k - 1)] if rising else seg[k + 3:b]
    if len(inner) == 0 or len(outer) == 0: return np.nan
    paper = np.max(inner); back = np.min(outer); t = 0.5 * (paper + back)
    if paper - back < 20: return np.nan
    raw = P[lo:hi]
    for j in range(max(1, k - 3), min(len(raw) - 1, k + 4)):
        u, v = raw[j], raw[j + 1]
        if (u - t) * (v - t) <= 0 and u != v and ((v > u) == rising):
            return lo + j + (t - u) / (v - u)
    return np.nan


def edges(g, X, yb, Y, xc):
    nb, nc = len(yb), len(xc)
    left = np.full(nb, np.nan); right = np.full(nb, np.nan); top = np.full(nc, np.nan); bottom = np.full(nc, np.nan)
    h, w = g.shape
    for b in range(nb):
        if np.isnan(X[b, 0]) or np.isnan(X[b, -1]): continue
        P = np.median(g[b * BAND:(b + 1) * BAND], axis=0)
        left[b] = edge(P, 0, int(X[b, 0]) - 90, True)
        right[b] = edge(P, int(X[b, -1]) + 90, w, False)
    for c in range(nc):
        if np.isnan(Y[c, 0]) or np.isnan(Y[c, -1]): continue
        P = np.median(g[:, c * BAND:(c + 1) * BAND], axis=1)
        top[c] = edge(P, 0, int(Y[c, 0]) - 100, True)
        bottom[c] = edge(P, int(Y[c, -1]) + 100, h, False)
    return left, right, top, bottom


def main():
    src, out = sys.argv[1], sys.argv[2]; os.makedirs(out, exist_ok=True)
    for path in sorted(glob.glob(os.path.join(src, "sheet-*-*.ppm"))):
        name = os.path.basename(path)[:-4]; g = load(path)
        yb, X = track(g, 191)
        xc, Y = track(g.T, 251)
        left, right, top, bottom = edges(g, X, yb, Y, xc)
        # which way up: the square mark sits at the print's top left corner, 5 to 9 mm from both edges
        np.savez(os.path.join(out, name + ".npz"), X=X, yb=yb, Y=Y, xc=xc, left=left, right=right, top=top, bottom=bottom, shape=np.array(g.shape))
        vb = ~np.isnan(X).all(axis=1); vc = ~np.isnan(Y).all(axis=1)
        print(f"{name}: along {np.isfinite(X).sum()} points in {vb.sum()} bands, across {np.isfinite(Y).sum()} points in {vc.sum()} bands, "
              f"edges L {np.isfinite(left).sum()} R {np.isfinite(right).sum()} T {np.isfinite(top).sum()} B {np.isfinite(bottom).sum()}")


if __name__ == "__main__":
    main()
