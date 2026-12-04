# SPDX-FileCopyrightText: 2026 Michael Goerz
# SPDX-License-Identifier: MIT
#
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy"]
# ///
"""Derives the scanner's geometry from the line positions that extract.py wrote.

Usage: uv run analyze.py LINES_FOLDER FEEDS [--fixture FILE]

FEEDS describes the feeds in order, as SIDE:EDGE separated by commas: the side
of the sheet that the back head saw (the side facing the person feeding) and
the print's edge that went in first, for example
    A:top,A:top,A:bottom,B:top,B:bottom
The front head saw the other side. All lengths are in millimeters of the print,
which is not a length standard: measure the print with a ruler to turn them
into true lengths.

Angles follow the tool's convention (PageGeometry.swift): the shear of a head
is the angle of the lines across the page minus the angle of the lines along
it, both turned the same way, so a rotated sheet gives zero.
"""
import sys, json, numpy as np

NOMINAL = 300 / 25.4


def frame(path):
    z = np.load(path); X, yb, Y, xc = z["X"], z["yb"], z["Y"], z["xc"]
    f = dict(X=X, yb=yb, Y=Y, xc=xc, left=z["left"], right=z["right"], top=z["top"], bottom=z["bottom"])
    bi, ii = np.nonzero(np.isfinite(X)); px = np.linalg.lstsq(np.c_[np.ones(len(bi)), ii, yb[bi]], X[bi, ii], rcond=None)[0]
    ci, jj = np.nonzero(np.isfinite(Y)); py = np.linalg.lstsq(np.c_[np.ones(len(ci)), jj, xc[ci]], Y[ci, jj], rcond=None)[0]
    bx, by = px[1], py[1]
    f["across"] = bx; f["along_all"] = by
    f["ang_cross"] = lambda s: np.degrees(np.arctan(s * bx / by)); f["ang_along"] = lambda s: np.degrees(np.arctan(s * by / bx))
    f["shear"] = f["ang_along"](px[2]) + f["ang_cross"](py[2])
    cs = np.isfinite(Y).sum(axis=1) > 240; y = np.nanmean(Y[cs][20:-20], axis=0); j = np.arange(251.0)
    p = np.polyfit(j[20:201], y[20:201], 1); r = y - np.polyval(p, j)
    f["along_mid"] = p[0]; f["end_loss"] = -r[250]; f["y"] = y
    best = (0.0, 0.0)
    for per in np.arange(15, 60, 0.1):
        A = np.c_[np.cos(2 * np.pi * j[20:201] / per), np.sin(2 * np.pi * j[20:201] / per)]
        amp = np.hypot(*np.linalg.lstsq(A, r[20:201], rcond=None)[0])
        if amp > best[1]: best = (per, amp)
    f["period"], f["ripple"] = best
    k = 250
    while k > 150 and r[k] < -2 * best[1] - 0.3: k -= 1
    f["loss_from_mm"] = (np.nanmedian(f["bottom"][40:100]) - y[k]) / p[0]
    f["lead_row"] = np.nanmedian(f["top"][40:100])
    vb = np.isfinite(X).sum(axis=1) > 180; D = np.nanmean(X[vb] - np.nanmean(X[vb], axis=0), axis=1)
    f["wander"] = (D - np.polyval(np.polyfit(yb[vb], D, 1), yb[vb])).std()
    ang = np.array([f["ang_cross"](np.polyfit(xc[cs], Y[cs, q], 1)[0]) for q in range(5, 246)])
    f["turn"] = ang.max() - ang.min()
    bow = np.nanmean(Y[cs] - np.nanmean(Y[cs], axis=0), axis=1); f["bow"] = bow - np.polyval(np.polyfit(xc[cs], bow, 1), xc[cs]); f["bow_x"] = xc[cs]
    # the sheet's edges against the nearest grid lines
    def slope(x, v):
        ok = np.isfinite(x) & np.isfinite(v); return np.polyfit(x[ok], v[ok], 1)[0]
    cols = (xc > np.nanmin(X) + 60) & (xc < np.nanmax(X) - 60); rows = (yb > np.nanmin(Y) + 250) & (yb < np.nanmax(Y) - 250)
    ends = [f["ang_cross"](slope(xc[cols], e[cols])) - f["ang_cross"](slope(xc[cols], Y[cols, q])) for e, q in ((f["top"], 0), (f["bottom"], -1))]
    sides = [f["ang_along"](slope(yb[rows], e[rows])) - f["ang_along"](slope(yb[rows], X[rows, q])) for e, q in ((f["left"], 0), (f["right"], -1))]
    f["outline"] = float(np.mean(ends) + np.mean(sides))    # the outline's squareness minus the print's
    return f


def main():
    lines, feeds = sys.argv[1], [s.split(":") for s in sys.argv[2].split(",")]
    frames = {}
    for n, (side, edge) in enumerate(feeds, 1):
        for head in ("front", "back"):
            f = frame(f"{lines}/sheet-{n:03d}-{head}.npz")
            f["side"] = side if head == "back" else ("B" if side == "A" else "A"); f["edge"] = edge
            frames[(n, head)] = f
    print("feed head  side first | px/mm across  rows/mm mid-sheet | shear+print deg | ripple: period mm, px | rows lost at the end, from mm before the edge | wander px  turn deg | first row of the sheet")
    for (n, head), f in frames.items():
        print(f"{n}    {head:5s} {f['side']}    {f['edge']:6s}| {f['across']:8.4f}      {f['along_mid']:8.4f}         | {f['shear']:+.4f}         | {f['period']:5.1f}  {f['ripple']:.2f}           | "
              f"{f['end_loss']:5.1f}   {f['loss_from_mm']:5.1f}                              | {f['wander']:.2f}       {f['turn']:.3f}   | {f['lead_row']:6.1f}")
    mean = lambda head, side, key: float(np.mean([f[key] for (n, h), f in frames.items() if h == head and f["side"] == side]))
    m = {(h, s): mean(h, s, "shear") for h in ("front", "back") for s in "AB"}
    q = {s: float(np.mean([f["outline"] for f in frames.values() if f["side"] == s])) for s in "AB"}
    heads = 0.5 * ((m["front", "A"] - m["back", "A"]) + (m["front", "B"] - m["back", "B"]))
    prints = 0.5 * ((m["front", "B"] - m["front", "A"]) + (m["back", "B"] - m["back", "A"]))
    # Turned over, the sheet's outline is its own mirror image: its squareness changes sign.
    total = -(q["A"] + q["B"]); eA = 0.5 * (total - prints); eB = 0.5 * (total + prints)
    sf = 0.5 * ((m["front", "A"] - eA) + (m["front", "B"] - eB)); sb = 0.5 * ((m["back", "A"] - eA) + (m["back", "B"] - eB))
    print()
    print(f"shear plus print, per head and side: " + ", ".join(f"{h} {s} {v:+.4f}" for (h, s), v in m.items()))
    print(f"front minus back: {heads:+.4f} deg (by side A {m['front','A'] - m['back','A']:+.4f}, by side B {m['front','B'] - m['back','B']:+.4f})")
    print(f"print B minus print A: {prints:+.4f} deg (by the front {m['front','B'] - m['front','A']:+.4f}, by the back {m['back','B'] - m['back','A']:+.4f})")
    print(f"squareness of the prints from the sheet's outline seen from both faces: A {eA:+.3f}, B {eB:+.3f} deg (good to about 0.03)")
    print(f"shear_front_deg = {sf:.2f}\nshear_back_deg = {sb:.2f}")
    ax = {(h, s): mean(h, s, "across") for h in ("front", "back") for s in "AB"}
    print(f"scale across, front over back: {0.5 * (ax['front','A'] / ax['back','A'] + ax['front','B'] / ax['back','B']):.5f}; print A over print B: {0.5 * (ax['front','A'] / ax['front','B'] + ax['back','A'] / ax['back','B']):.5f}")
    print(f"px per printed mm across, over nominal: side A {0.5 * (ax['front','A'] + ax['back','A']) / NOMINAL:.5f}, side B {0.5 * (ax['front','B'] + ax['back','B']) / NOMINAL:.5f}")
    al = np.array([f["along_mid"] for f in frames.values()])
    print(f"rows per printed mm in mid-sheet, over nominal: {al.mean() / NOMINAL:.5f} (feeds differ by {np.ptp([np.mean(al[i:i + 2]) for i in range(0, len(al), 2)]) / NOMINAL:.5f})")
    for head in ("front", "back"):
        bows = [np.interp(np.linspace(150, 2440, 12), f["bow_x"], f["bow"]) for (n, h), f in frames.items() if h == head]
        print(f"bow of the {head} head's line, px, left to right:", np.round(np.mean(bows, axis=0), 2), f"(feeds agree within {np.max(np.std(bows, axis=0)):.2f})")
    if "--fixture" in sys.argv:
        out = {}
        for (n, head), f in frames.items():
            r = lambda a: [None if not np.isfinite(v) else round(float(v), 2) for v in a]
            out[f"sheet-{n:03d}-{head}"] = dict(side=f["side"], first=f["edge"], rows=r(f["yb"][::2]), columns=r(f["xc"][::2]),
                along={str(i): r(f["X"][::2, i]) for i in range(0, 191, 10)}, across={str(j): r(f["Y"][::2, j]) for j in range(0, 251, 10)},
                left=r(f["left"][::2]), right=r(f["right"][::2]), top=r(f["top"][::2]), bottom=r(f["bottom"][::2]))
        json.dump(dict(about="Grid lines every 10 mm and the sheet's edges in the raw pages of a grid scan at 300 dpi: pixel positions, pixel centers at integers. "
                             "along[i]: column of the line i mm from the print's left... in image order, at each of rows; across[j]: row of line j at each of columns.",
                       frames=out), open(sys.argv[sys.argv.index("--fixture") + 1], "w"), separators=(",", ":"))


if __name__ == "__main__":
    main()
