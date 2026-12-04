<!--
SPDX-FileCopyrightText: 2026 Michael Goerz
SPDX-License-Identifier: MIT OR CC-BY-4.0
-->

# Color calibration charts

A color target for characterizing the S1300's two sensor heads, printed by a photo lab instead of bought as an IT8 target. The scanner sees each patch through its three narrow-band LEDs. Comparing what it reads with each patch's known color gives, per head, three tone curves and a 3×3 matrix from scanner RGB to color. `scansnap` does not use any of this yet: the analysis is to be written once prints of the charts are at hand.

## What is here

- `make_chart.py`: generates a chart set and predicts each patch's printed color.
- `colorsync.swift`: a small helper that does the ColorSync side of those predictions. `make_chart.py` compiles it into `Calibration/.build/` on first use.
- `profiles/`: the print lab's ICC profile, which is not in the repository (see below).
- `charts/nations-lustre/`: the chart set for Nations Photo Lab's Lustre prints.
  - `chart_A.png`, `chart_B.png`, `chart_C.png`: the files sent to the lab.
  - `patches.csv`: the predicted color of every patch.
  - `manifest.txt`: the profile's md5, summary statistics, and the md5 of each output file.
- `grid/`: a printable millimeter grid for measuring the scanner's geometry (shear, scale, and bend); see `grid/README.md`.

The predictions are valid only for the exact files the lab printed, so a chart set is never edited or regenerated in place. A set made from a different profile gets a new folder (for example `nations-lustre-2`), and each set's `manifest.txt` records the profile it was made for.

## The chart

Each print is 4 × 6 in (1200 × 1800 px at 300 ppi, sRGB IEC61966-2.1) with 216 patches of 6 mm on a 7 mm pitch, 18 rows by 12 columns. Black 4 mm squares mark the corners of the patch field. The title line marks the top edge, and a label line runs along the bottom.

The three prints share 36 patches: a 24-step neutral ramp evenly spaced in L*, and 12 core colors (primaries, secondaries, skin and sky tones). The other 180 patches on each print are unique, chosen to spread evenly over the printable colors. Patch positions are scrambled, so that unevenness across the scanner or the print does not line up with any color direction.

The size is 4 × 6 because of the feeder. The S1300 takes paper only up to 104.7 g/m², but cards up to 326 g/m² at most 100 × 148 mm, on AC power. Photo paper is card weight, and a 4 × 6 print is within a few millimeters of that size.

## How the colors are predicted

Nations Photo Lab's ICC setup guide says to soft-proof sRGB files with "Preserve RGB Numbers" off, the perceptual intent, and black point compensation. So the lab converts each submitted sRGB file to its printer. `make_chart.py` does the same through the lab's profile: sRGB goes to printer values through the perceptual table. The colorimetric table (A2B1), scaled by the profile's media white, then gives absolute CIELAB (D50) as the paper would measure.

The conversion runs in three engines: ColorSync, and LittleCMS with and without black point compensation. Their mean is the reference value. Columns in `patches.csv`:

| Column | Meaning |
|---|---|
| `print`, `patch`, `row`, `col` | Which print, and the patch's index and place in the 18 × 12 grid |
| `x_mm`, `y_mm` | Patch center, in mm from the image's top-left corner |
| `kind` | `ramp`, `core` (on all three prints), or `unique` |
| `R`, `G`, `B` | The sRGB values sent to the lab |
| `L`, `a`, `b` | Predicted printed color, absolute CIELAB, D50 |
| `engine_spread_dE00` | How far the three engines disagree (ΔE2000) |
| `intent_risk_dE00` | Difference from the relative colorimetric intent, a measure of how much the patch depends on the lab really printing as its guide says |
| `L_rel`, `a_rel`, `b_rel` | The prediction under relative colorimetric, for that comparison |

For `charts/nations-lustre`, the engines agree to a median of 0.27 ΔE2000 and a maximum of 1.1. The intent risk has a median of 2.5 and a 95th percentile of 4.7. The guide dates from 2015, so it is worth checking against the scans (see below). How accurate the predictions are depends on how well the lab's printer matched its profile on the day; the shared patches show how consistent the three prints are.

The predicted paper white is L 92.3, a 1.2, b −6.2. The negative b* comes from optical brighteners, measured under light that includes some UV. The scanner's LEDs excite brighteners less, so the scanner will likely see the paper as less blue than this. Leave the paper-white patch out of the fit, or give it little weight.

## Using the prints

When the prints arrive:

1. Feed one print by itself first, on AC power, as a test that photo paper survives the paper path. If it jams or scratches, stop.
2. Scan each print at 300 dpi with raw pages kept, always short edge first, once face down (front head) and once face up (back head). Feed it once with the top (title line) leading and once with the bottom leading. Repeat at two or three positions across the feeder (left, center, right), so that each head sees patches over most of its width.
3. Write down which session folder belongs to which print, head, leading edge, and position.

The two leading edges matter because the front head reads the first 8 to 10 mm of a paper sheet too dark, by up to 18 counts, likely because the leading edge does not yet lie flat. Fed short edge first, every patch is at least once far from the leading edge. Fed sideways, the first patch column (centers at 12.3 mm) would sit inside that band.

The analysis is not written yet. Planned steps:

1. Apply the per-column correction from a blank sheet to the raw pages first, so that the fit does not absorb column position.
2. Find the four corner squares, map the `x_mm`, `y_mm` centers into the scan, and average the central 3 to 4 mm of each patch.
3. Compare each patch between the top-leading and bottom-leading feeds. The difference near either short edge measures the leading-edge band on photo paper, for each head. Leave patches within 12 mm of the leading edge out of the fit unless that difference shows the band is absent.
4. Check the shared patches across the three prints and the positions, as a measure of print and scanner consistency.
5. Fit, per head, three tone curves from the neutral ramp and a 3×3 matrix to XYZ over all patches, weighting by `engine_spread_dE00` and leaving out paper white. The fit stays a matrix rather than a 3-D lookup table, because three narrow LEDs see different materials differently, and a table fitted to photo dyes would carry over badly to toner and inkjet.
6. Compare the residuals against `L`, `a`, `b` and against `L_rel`, `a_rel`, `b_rel`, to see which intent the lab actually used.

The result (curves and matrices per head, with a record of the scanner settings they were measured under) is meant for the calibration file of a later `scansnap --calibrate`.

## Making a new chart set

You need `uv` and the Command Line Tools (`swiftc`).

1. Download the lab's ICC profile for the paper you will order into `Calibration/profiles/`. For Nations Photo Lab Lustre prints, that is `NPL-FUJI-LUSTRE.icc` from their help article "How to Use Nations Photo Lab ICC Profiles for Soft Proofing" (nationsphotolab.zendesk.com). The profile behind `charts/nations-lustre` is dated 2026-07-27 and has md5 `3572b834f94e58472c92c3316357a5b5`; if Nations has replaced it since, a new set needs a new folder. The profiles are the lab's files, offered for soft proofing with no license to redistribute them, so they must not be committed; `.gitignore` keeps `Calibration/profiles/` out. The charts don't need the profile: `patches.csv` already holds the predicted colors.
2. From the repository root, run:

   ```sh
   uv run Calibration/make_chart.py Calibration/profiles/NPL-FUJI-LUSTRE.icc Calibration/charts/LAB-PAPER
   ```

   The same profile and script give the same files, byte for byte. With the profile above, the output matches `charts/nations-lustre/manifest.txt`.
3. If you use another lab or paper, check that lab's instructions for soft proofing (intent, black point compensation, "Preserve RGB Numbers"). Change `predict()` if they differ from the perceptual, black-point-compensated conversion described above. A lab that prints RGB values as received, without converting them, needs the file's values passed straight to `device-to-xyz`.

## Ordering

Nations Photo Lab, Photo Prints, 4×6, Lustre, quantity 1 per chart. In the product options, set Color Correction to None: it defaults to "CC Applied". Leave mounting, linen texture, coloration, and border at None. The images are exactly 2:3, so the crop covers the whole image; check that the previews show all four corner squares.
