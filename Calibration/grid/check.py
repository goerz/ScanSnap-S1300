# SPDX-FileCopyrightText: 2026 Michael Goerz
# SPDX-License-Identifier: MIT
#
# /// script
# requires-python = ">=3.11"
# dependencies = ["pymupdf", "numpy", "pillow"]
# ///
"""Checks a grid PDF: page size, and line positions measured in a 1200 dpi rendering.

Usage: uv run check.py GRID.pdf OUTPUT_FOLDER (previews go to OUTPUT_FOLDER).
"""
import sys, numpy as np, pymupdf
from PIL import Image
doc = pymupdf.open(sys.argv[1]); out = sys.argv[2]
dpi = 1200; mm = dpi / 25.4
for n, page in enumerate(doc):
    r = page.rect
    # The grid is 190 mm by 250 mm, centered on the page.
    ox = (r.width / 72 * 25.4 - 190) / 2; oy = (r.height / 72 * 25.4 - 250) / 2
    print(f"page {n + 1}: {r.width:.3f} x {r.height:.3f} pt = {r.width / 72 * 25.4:.2f} x {r.height / 72 * 25.4:.2f} mm, fonts {sorted({f[3] for f in page.get_fonts()})}")
    pix = page.get_pixmap(dpi=dpi, colorspace=pymupdf.csGRAY); a = np.frombuffer(pix.samples, np.uint8).reshape(pix.height, pix.width)
    # column profile through a band of rows inside the grid (between two horizontal lines), and the same for rows
    y0 = int((oy + 100.3) * mm); band = a[y0:y0 + int(0.4 * mm), :].mean(0)
    x0 = int((ox + 100.3) * mm); bandv = a[:, x0:x0 + int(0.4 * mm)].mean(1)
    def centers(p):
        dark = p < 128; idx = np.flatnonzero(dark); groups = np.split(idx, np.flatnonzero(np.diff(idx) > 1) + 1)
        return [(g.mean() + 0.5) / mm for g in groups if len(g)], [len(g) / mm for g in groups if len(g)]
    cx, wx = centers(band); cy, wy = centers(bandv)
    kx = [i for i, c in enumerate(cx) if ox - 0.5 <= c <= ox + 190.5]; cx = [cx[i] for i in kx]; wx = [wx[i] for i in kx]
    ky = [i for i, c in enumerate(cy) if oy - 0.5 <= c <= oy + 250.5]; cy = [cy[i] for i in ky]; wy = [wy[i] for i in ky]
    print(f"   lines along the sheet: {len(cx)}, first at {cx[0]:.3f} mm, last at {cx[-1]:.3f} mm, span {cx[-1] - cx[0]:.3f} mm, pitch error max {max(abs(np.diff(cx) - 1)):.4f} mm, widths {sorted(set(round(w, 2) for w in wx))}")
    print(f"   lines across the sheet: {len(cy)}, first at {cy[0]:.3f} mm, last at {cy[-1]:.3f} mm, span {cy[-1] - cy[0]:.3f} mm, pitch error max {max(abs(np.diff(cy) - 1)):.4f} mm, widths {sorted(set(round(w, 2) for w in wy))}")
    small = page.get_pixmap(dpi=110, colorspace=pymupdf.csGRAY); Image.frombytes("L", (small.width, small.height), small.samples).save(f"{out}/page{n + 1}.png")
    c = page.get_pixmap(dpi=400, colorspace=pymupdf.csGRAY, clip=pymupdf.Rect(0, 0, 72 * 2.6, 72 * 1.5)); Image.frombytes("L", (c.width, c.height), c.samples).save(f"{out}/corner{n + 1}.png")
