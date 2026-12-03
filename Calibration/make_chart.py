# SPDX-FileCopyrightText: 2026 Michael Goerz
# SPDX-License-Identifier: MIT
#
# /// script
# requires-python = ">=3.11"
# dependencies = ["pillow>=10.3", "numpy", "colour-science"]
# ///
"""Make a lab-printed color chart for the ScanSnap and predict each patch's printed color.

The chart is three 4x6 in images (chart_A.png, chart_B.png, chart_C.png) in sRGB, to be
printed by Nations Photo Lab on Fuji Lustre without color correction. The expected color
of each patch is predicted from the lab's printer profile the way Nations' soft-proofing
guide says the lab prints: sRGB converted to the printer with the perceptual intent and
black point compensation, then the printer's colorimetric table (A2B1) gives CIELAB.
That conversion runs in three engines (ColorSync, and LittleCMS with and without black
point compensation); their spread is recorded per patch, as is the difference to the
relative colorimetric intent, which measures how much a patch depends on the lab's
choice of intent.

Usage: uv run Calibration/make_chart.py PRINTER_PROFILE.icc OUTPUT_DIR

The ColorSync helper (colorsync.swift) is compiled into Calibration/.build/ on first use.
OUTPUT_DIR receives the three PNGs, patches.csv, and manifest.txt. The output depends
only on the profile and the constants below, so the same inputs give the same files.
See Calibration/README.md.
"""

import csv
import hashlib
import subprocess
import sys
from pathlib import Path

import colour
import numpy as np
from PIL import Image, ImageCms, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
COLORSYNC_SRC = HERE / "colorsync.swift"
COLORSYNC = HERE / ".build" / "colorsync"
SRGB_ICC = Path("/System/Library/ColorSync/Profiles/sRGB Profile.icc")
D50_XYZ = np.array([0.9642, 1.0, 0.8249])
D50_XY = colour.XYZ_to_xy(D50_XYZ)

DPI = 300
WIDTH_IN, HEIGHT_IN = 4, 6
W, H = WIDTH_IN * DPI, HEIGHT_IN * DPI  # 1200 x 1800 px, portrait
MM = DPI / 25.4

# Patch field, in mm from the image's top-left corner.
PITCH = 7.0
PATCH = 6.0
COLS, ROWS = 12, 18
FIELD_X0 = (WIDTH_IN * 25.4 - COLS * PITCH) / 2 + (PITCH - PATCH) / 2
FIELD_Y0 = 16.0
FIDUCIAL = 4.0  # black corner squares, mm

PRINTS = ["A", "B", "C"]
SEED = 20261203

# Selection thresholds (ΔE2000).
MAX_ENGINE_SPREAD = 1.0  # the three perceptual engines must agree this well


def build_colorsync():
    """Compile the ColorSync helper if it is missing or older than its source."""
    if COLORSYNC.exists() and COLORSYNC.stat().st_mtime >= COLORSYNC_SRC.stat().st_mtime:
        return
    COLORSYNC.parent.mkdir(exist_ok=True)
    subprocess.run(["swiftc", "-O", "-o", str(COLORSYNC), str(COLORSYNC_SRC)], check=True)


def run_colorsync(mode, profile, values):
    """values: (N,3) floats in 0..1. Returns (N,3) floats."""
    text = "\n".join(f"{a:.6f} {b:.6f} {c:.6f}" for a, b, c in values) + "\n"
    out = subprocess.run([str(COLORSYNC), mode, str(profile)], input=text,
                         capture_output=True, text=True, check=True).stdout
    return np.array([[float(x) for x in line.split()] for line in out.strip().splitlines()])


def lcms_srgb_to_device(profile, rgb8, intent, bpc):
    """sRGB 8-bit (N,3) to printer device 8-bit (N,3) through LittleCMS."""
    flags = ImageCms.Flags.BLACKPOINTCOMPENSATION if bpc else ImageCms.Flags.NONE
    t = ImageCms.buildTransform(ImageCms.getOpenProfile(str(SRGB_ICC)),
                                ImageCms.getOpenProfile(str(profile)),
                                "RGB", "RGB", renderingIntent=intent, flags=flags)
    img = Image.fromarray(rgb8.reshape(-1, 1, 3).astype(np.uint8), "RGB")
    return np.asarray(ImageCms.applyTransform(img, t)).reshape(-1, 3)


def profile_date(profile):
    """The creation date in the profile header, as YYYY-MM-DD."""
    d = Path(profile).read_bytes()
    y, m, day = (int.from_bytes(d[24 + 2 * k: 26 + 2 * k], "big") for k in range(3))
    return f"{y:04d}-{m:02d}-{day:02d}"


def media_white(profile):
    """The profile's media white point (wtpt), D50-adapted XYZ."""
    d = Path(profile).read_bytes()
    n = int.from_bytes(d[128:132], "big")
    for i in range(n):
        e = d[132 + 12 * i: 144 + 12 * i]
        if e[:4] == b"wtpt":
            off = int.from_bytes(e[4:8], "big")
            return np.array([int.from_bytes(d[off + 8 + 4 * k: off + 12 + 4 * k], "big",
                                            signed=True) / 65536 for k in range(3)])
    raise ValueError("no wtpt tag")


def lab(xyz):
    return colour.XYZ_to_Lab(xyz, illuminant=D50_XY)


def de00(a, b):
    return colour.delta_E(a, b, method="CIE 2000")


def predict(profile, rgb8):
    """Predicted absolute CIELAB (D50) for sRGB 8-bit patches, per conversion variant."""
    wtpt = media_white(profile)

    def device_to_abs_lab(dev8):
        xyz_rel = run_colorsync("device-to-xyz", profile, dev8 / 255.0)
        return lab(xyz_rel * wtpt / D50_XYZ)  # ICC absolute colorimetric

    def cs(intent):
        dev = run_colorsync(f"srgb-to-device-{intent}", profile, rgb8 / 255.0)
        return np.clip(np.round(dev * 255), 0, 255)

    P, R = ImageCms.Intent.PERCEPTUAL, ImageCms.Intent.RELATIVE_COLORIMETRIC
    variants = {
        "cs_perc": cs("perceptual"),
        "lcms_perc": lcms_srgb_to_device(profile, rgb8, P, False),
        "lcms_perc_bpc": lcms_srgb_to_device(profile, rgb8, P, True),
        "cs_rel": cs("relative"),
        "lcms_rel_bpc": lcms_srgb_to_device(profile, rgb8, R, True),
    }
    return {k: device_to_abs_lab(v.astype(float)) for k, v in variants.items()}, wtpt


def candidates():
    """sRGB 8-bit candidate colors."""
    # Neutral ramp, 24 steps evenly spaced in L*.
    L = np.linspace(0, 100, 24)
    Y = colour.Lab_to_XYZ(np.stack([L, 0 * L, 0 * L], -1), illuminant=D50_XY)[:, 1]
    v = np.round(255 * colour.cctf_encoding(Y, function="sRGB")).astype(int)
    ramp = np.stack([v, v, v], -1)
    # Core colors shared by all prints.
    core = np.array([[255, 0, 0], [0, 255, 0], [0, 0, 255], [0, 255, 255], [255, 0, 255],
                     [255, 255, 0], [191, 64, 64], [64, 191, 64], [64, 64, 191],
                     [224, 172, 140], [140, 100, 70], [90, 120, 160]])
    # Cube and uniform random colors for the unique patches.
    lv = np.array([0, 51, 102, 153, 204, 255])
    cube = np.array([[r, g, b] for r in lv for g in lv for b in lv])
    rand = colour.algebra.random_triplet_generator(1200, random_state=np.random.RandomState(SEED))
    rand = np.round(np.asarray(rand) * 255).astype(int)
    pool = np.unique(np.vstack([cube, rand]), axis=0)
    return ramp, core, pool


def farthest_point(labs, k, rng):
    """Pick k well-spread points (indices) in Lab by greedy farthest-point sampling."""
    chosen = [int(rng.integers(len(labs)))]
    d = np.linalg.norm(labs - labs[chosen[0]], axis=1)
    for _ in range(k - 1):
        i = int(np.argmax(d))
        chosen.append(i)
        d = np.minimum(d, np.linalg.norm(labs - labs[i], axis=1))
    return np.array(chosen)


def summarize(pred):
    perc = np.stack([pred["cs_perc"], pred["lcms_perc"], pred["lcms_perc_bpc"]])
    mean = perc.mean(0)
    spread = np.max([de00(p, mean) for p in perc], axis=0)
    rel = (pred["cs_rel"] + pred["lcms_rel_bpc"]) / 2
    return mean, spread, de00(mean, rel), rel


def draw_print(name, colors, out_dir, profile_name):
    img = Image.new("RGB", (W, H), (255, 255, 255))
    d = ImageDraw.Draw(img)

    def box(x_mm, y_mm, w_mm, h_mm, fill):
        d.rectangle([round(x_mm * MM), round(y_mm * MM),
                     round((x_mm + w_mm) * MM) - 1, round((y_mm + h_mm) * MM) - 1], fill=fill)

    for idx, rgb in enumerate(colors):
        r, c = divmod(idx, COLS)
        box(FIELD_X0 + c * PITCH, FIELD_Y0 + r * PITCH, PATCH, PATCH, tuple(int(x) for x in rgb))
    # Corner fiducials just outside the patch field.
    fx0 = FIELD_X0 - 1.0 - FIDUCIAL
    fy0 = FIELD_Y0 - 1.0 - FIDUCIAL
    fx1 = FIELD_X0 + (COLS - 1) * PITCH + PATCH + 1.0
    fy1 = FIELD_Y0 + (ROWS - 1) * PITCH + PATCH + 1.0
    for x, y in [(fx0, fy0), (fx1, fy0), (fx0, fy1), (fx1, fy1)]:
        box(x, y, FIDUCIAL, FIDUCIAL, (0, 0, 0))
    font = ImageFont.load_default(size=round(3.2 * MM))
    small = ImageFont.load_default(size=round(2.0 * MM))
    d.text((round((fx0 + FIDUCIAL + 2) * MM), round((fy0 - 0.3) * MM)),
           f"ScanSnap color chart {name}", fill=(0, 0, 0), font=font)
    d.text((round((fx0 + FIDUCIAL + 2) * MM), round((fy1 + 0.5) * MM)),
           f"{name} | 4x6 Lustre, no color correction | {profile_name}",
           fill=(0, 0, 0), font=small)
    path = out_dir / f"chart_{name}.png"
    img.save(path, dpi=(DPI, DPI), icc_profile=SRGB_ICC.read_bytes())
    return path


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: uv run make_chart.py PRINTER_PROFILE.icc OUTPUT_DIR")
    profile, out_dir = Path(sys.argv[1]), Path(sys.argv[2])
    out_dir.mkdir(parents=True, exist_ok=True)
    build_colorsync()
    rng = np.random.default_rng(SEED)
    ramp, core, pool = candidates()
    shared = np.vstack([ramp, core])
    n_unique = COLS * ROWS - len(shared)

    pool_pred, wtpt = predict(profile, pool)
    pool_lab, pool_spread, pool_risk, _ = summarize(pool_pred)
    ok = pool_spread <= MAX_ENGINE_SPREAD
    print(f"pool {len(pool)}, engines agree within {MAX_ENGINE_SPREAD} on {ok.sum()}")
    idx_ok = np.flatnonzero(ok)
    pick = idx_ok[farthest_point(pool_lab[idx_ok], n_unique * len(PRINTS), rng)]
    rng.shuffle(pick)
    unique = pool[pick].reshape(len(PRINTS), n_unique, 3)

    rows = []
    for p, name in enumerate(PRINTS):
        colors = np.vstack([shared, unique[p]])
        kind = ["ramp"] * len(ramp) + ["core"] * len(core) + ["unique"] * n_unique
        order = rng.permutation(len(colors))  # scatter patches over the field
        colors, kind = colors[order], [kind[i] for i in order]
        pred, _ = predict(profile, colors)
        mean, spread, risk, rel = summarize(pred)
        draw_print(name, colors, out_dir, profile.name)
        for i, rgb in enumerate(colors):
            r, c = divmod(i, COLS)
            rows.append({
                "print": name, "patch": i, "row": r, "col": c,
                "x_mm": round(FIELD_X0 + c * PITCH + PATCH / 2, 3),
                "y_mm": round(FIELD_Y0 + r * PITCH + PATCH / 2, 3),
                "kind": kind[i], "R": int(rgb[0]), "G": int(rgb[1]), "B": int(rgb[2]),
                "L": round(mean[i, 0], 3), "a": round(mean[i, 1], 3), "b": round(mean[i, 2], 3),
                "engine_spread_dE00": round(float(spread[i]), 3),
                "intent_risk_dE00": round(float(risk[i]), 3),
                "L_rel": round(rel[i, 0], 3), "a_rel": round(rel[i, 1], 3), "b_rel": round(rel[i, 2], 3),
            })
    with open(out_dir / "patches.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0]))
        w.writeheader()
        w.writerows(rows)

    paper = lab(wtpt)
    spread = np.array([r["engine_spread_dE00"] for r in rows])
    risk = np.array([r["intent_risk_dE00"] for r in rows])
    md5 = lambda f: hashlib.md5(Path(f).read_bytes()).hexdigest()
    lines = [
        f"profile: {profile.name}  created {profile_date(profile)}  md5 {md5(profile)}",
        f"prints: {', '.join(f'chart_{n}.png' for n in PRINTS)}, {WIDTH_IN}x{HEIGHT_IN} in, "
        f"{W}x{H} px, {DPI} ppi, sRGB IEC61966-2.1",
        f"patches: {len(rows)} ({ROWS}x{COLS} per print, {PATCH} mm on a {PITCH} mm pitch), "
        f"seed {SEED}",
        f"paper white (absolute, D50): L={paper[0]:.2f} a={paper[1]:.2f} b={paper[2]:.2f}",
        f"engine spread dE00: median {np.median(spread):.2f}, "
        f"95% {np.percentile(spread, 95):.2f}, max {spread.max():.2f}",
        f"intent risk dE00: median {np.median(risk):.2f}, "
        f"95% {np.percentile(risk, 95):.2f}, max {risk.max():.2f}",
        "md5:",
        *[f"  {md5(out_dir / f)}  {f}" for f in
          [f"chart_{n}.png" for n in PRINTS] + ["patches.csv"]],
    ]
    (out_dir / "manifest.txt").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))


if __name__ == "__main__":
    main()
