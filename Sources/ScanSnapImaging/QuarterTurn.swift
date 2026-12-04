// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import ScanSnapCore

extension RasterPage {
    /// The page turned clockwise by `degrees` (0, 90, 180, or 270), pixel
    /// for pixel. Gray and color pages only; others come back as they are.
    func quarterTurned(_ degrees: Int) -> RasterPage {
        let turn = ((degrees % 360) + 360) % 360
        guard kind != .mono, turn != 0, turn % 90 == 0 else { return self }
        let c = components, w = width, h = height
        let (nw, nh) = turn == 180 ? (w, h) : (h, w)
        var out = [UInt8](repeating: 0, count: nw * nh * c)
        for y in 0..<nh {
            for x in 0..<nw {
                let (sx, sy) = switch turn {
                case 90: (y, h - 1 - x)
                case 180: (w - 1 - x, h - 1 - y)
                default: (w - 1 - y, x)
                }
                for k in 0..<c { out[c * (y * nw + x) + k] = pixels[c * (sy * w + sx) + k] }
            }
        }
        return RasterPage(kind: kind, width: nw, height: nh, resolution: resolution, pixels: out)
    }
}
