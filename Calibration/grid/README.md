<!--
SPDX-FileCopyrightText: 2026 Michael Goerz
SPDX-License-Identifier: MIT OR CC-BY-4.0
-->

# Geometry target: a millimeter grid

A printed millimeter grid for measuring how this scanner unit maps a sheet. Scanned on both heads and in several orientations, it gives the shear of each head (the angle between its scan lines and the feed), the scale across the feed (the sensor's pixel pitch), the scale along the feed (how far the rollers advance the paper per line), and how straight lines bend along the feed. The results go into `~/.config/scansnap/calibration/geometry.toml`, which `scansnap` reads when it straightens and sizes a page.

## What is here

- `grid.tex`: the source, for LuaLaTeX with TikZ. One file makes both paper sizes.
- `scansnap-grid-letter.pdf` and `scansnap-grid-a4.pdf`: the built targets, two pages each (side A and side B).
- `check.py`: renders a target at 1200 dpi and measures its lines, as a check of the PDF itself: `uv run check.py scansnap-grid-letter.pdf OUTPUT_FOLDER` prints the line count, span, and pitch error of each page, and writes previews to `OUTPUT_FOLDER`.
- `Makefile`: `make` rebuilds both PDFs from `grid.tex`.

The grid is 190 mm wide and 250 mm tall on both paper sizes, centered on the page, with a line every 1 mm (0.1 mm wide), heavier lines every 5 mm (0.2 mm), and the heaviest every 10 mm (0.35 mm), numbered every 10 mm on all four sides. The corners carry marks that tell the orientation in a scan: a square at the top left, a disk at the top right, a triangle at the bottom left, and nothing at the bottom right. One bar in the top margin marks side A, two bars side B. Side A also has two short marks at the height of the paper's width, for cutting the sheet to a square.

## Printing

Print at 100 percent on both sides of one sheet, flipping on the long edge. Print dialogs scale to fit by default, which shrinks the grid by a few percent, so print from the command line instead:

```sh
lp -o print-scaling=none -o sides=two-sided-long-edge scansnap-grid-letter.pdf
```

A laser print is not a length standard. Printers are often 0.5 to 1 percent off along their own feed, which is the size of the effect being measured. Measure the printed grid with a good ruler, 190 mm across and 250 mm along, and write the two lengths down with the scans. The scans then separate the printer's error from the scanner's: an error of the print turns with the sheet, and an error of the scanner stays in the scanner's frame.

## Scanning

Scan at 300 dpi with the raw pages kept (`output.keep_raw = "always"`), duplex, blank pages kept, without recognition. Feed the sheet short edge first in all four ways: side A up with the top edge leading, side A up with the bottom edge leading, and the same twice with side B up. Each feed is one press of the Scan button, and all four can go into one session. Write down which feed was which. The session folder's `log.txt` keeps every message of the scan, so there is no need to capture the terminal's output with `tee`.

Cut to a square (along the marks on side A), the sheet can also be fed turned by 90 degrees, so that the 190 mm lines run across the feed instead of along it. That measures each axis of the print once across the feed, where the scanner's pixel pitch is its own ruler.

## Analysis

Two scripts turn the raw pages of a grid session into the numbers for `geometry.toml`:

```sh
uv run extract.py ~/Library/Caches/scansnap/sessions/SESSION LINES
uv run analyze.py LINES A:top,A:top,A:bottom,B:top,B:bottom
```

`extract.py` finds the grid lines and the sheet's four edges in every raw page and writes one `.npz` file per page into `LINES`. `analyze.py` takes the feeds in order, each as the side that faced you (the side the back head saw) and the edge of the print that went in first. It prints a table per feed and head (scale across and along the feed, shear plus the print's own squareness, the ripple of the feed, the rows lost near the trailing edge, sideways wander, and turn) and then the constants: `shear_front_deg`, `shear_back_deg`, the scales, and the bow of each head's line. With `--fixture FILE`, it also writes the line positions every 10 mm and the edges of every page as JSON, for tests.

`analysis.txt` is the output for the first scan of this unit (2026-12-04, five feeds), and `geometry.toml` the file made from it, as an example of `~/.config/scansnap/calibration/geometry.toml`.

## The pivot of the feed

The dewarp's model of the feed comes from one more scan of the grid, pulled in crooked on purpose so that the sheet turned by about 1° during the feed and back. Against the lines across, the slope of the lines along the feed (the sheet's sideways path at a head) follows θ - l θ', with θ the sheet's angle, θ' its change per row, and l the distance from a pivot upstream of the head: 272 rows for the front head and 117 for the back, whose difference is the distance between the heads. So the sheet turns about one pivot, 9.8 mm upstream of the back head. Its column is where the spacing of the lines across does not change with the turn, 11 mm right of the sensor's middle as the front head sees it. These are the built-in `pivot_distance_mm`, `head_distance_mm`, and `pivot_offset_mm`. The line positions of both scans are in `Tests/Fixtures/grid`, where the dewarp is tested against them.
