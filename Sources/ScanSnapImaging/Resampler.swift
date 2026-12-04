// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The single resampling pass: every output pixel is interpolated once from
// the raw frame, through the affine map of PageGeometry (and the dewarp's
// correction per frame row, when there is one), with cubic
// convolution (Keys, "Cubic convolution interpolation for digital image
// processing", IEEE Trans. ASSP 29, 1981, with a = -0.5).

import Dispatch
import Foundation
import ScanSnapCore

public enum Resampler {
    /// The page `geometry` describes, from `page` (gray or color).
    public static func resample(_ page: RasterPage, _ geometry: PageGeometry) -> RasterPage {
        precondition(page.kind != .mono, "resampling needs gray or color pixels")
        let channels = page.components
        let outWidth = geometry.width, outHeight = geometry.height
        let outRow = outWidth * channels
        var output = [UInt8](repeating: 255, count: outRow * outHeight)
        let srcWidth = page.width, srcHeight = page.height, srcRow = page.bytesPerRow
        let sheet = geometry.sheet
        let rows = geometry.rows

        page.pixels.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                // Each block writes its own rows, so the pointers are shared
                // without a race.
                nonisolated(unsafe) let source = src.baseAddress!
                nonisolated(unsafe) let target = dst.baseAddress!
                let chunk = 32
                DispatchQueue.concurrentPerform(iterations: (outHeight + chunk - 1) / chunk) { block in
                    var weightsX = [Double](repeating: 0, count: 4)
                    var weightsY = [Double](repeating: 0, count: 4)
                    var sums = [Double](repeating: 0, count: channels)
                    for y in (block * chunk)..<min(outHeight, (block + 1) * chunk) {
                        let cy = Double(y) + 0.5
                        let rowStart = target + y * outRow
                        for x in 0..<outWidth {
                            let cx = Double(x) + 0.5
                            if let sheet, cx < sheet.x0 || cx > sheet.x1 || cy < sheet.y0 || cy > sheet.y1 {
                                continue // white
                            }
                            // Source position in pixel units, centers at k + 0.5.
                            var p = geometry.origin + cx * geometry.dx + cy * geometry.dy
                            if let rows { p = rows.apply(p) }
                            let sx = p.x - 0.5, sy = p.y - 0.5
                            let ix = Int(sx.rounded(.down)), iy = Int(sy.rounded(.down))
                            let fx = sx - Double(ix), fy = sy - Double(iy)
                            keys(fx, &weightsX)
                            keys(fy, &weightsY)
                            for c in 0..<channels { sums[c] = 0 }
                            for j in 0..<4 {
                                let row = min(max(iy - 1 + j, 0), srcHeight - 1)
                                let rowPointer = source + row * srcRow
                                let wy = weightsY[j]
                                for i in 0..<4 {
                                    let column = min(max(ix - 1 + i, 0), srcWidth - 1)
                                    let weight = wy * weightsX[i]
                                    let pixel = rowPointer + column * channels
                                    for c in 0..<channels { sums[c] += weight * Double(pixel[c]) }
                                }
                            }
                            let out = rowStart + x * channels
                            for c in 0..<channels {
                                out[c] = UInt8(min(255, max(0, sums[c].rounded())))
                            }
                        }
                    }
                }
            }
        }
        return RasterPage(kind: page.kind, width: outWidth, height: outHeight, resolution: page.resolution, pixels: output)
    }

    /// Keys' cubic convolution weights for the four samples around a point
    /// at fraction `t` past the second one.
    @inline(__always)
    static func keys(_ t: Double, _ w: inout [Double]) {
        let a = -0.5
        func far(_ s: Double) -> Double { a * s * s * s - 5 * a * s * s + 8 * a * s - 4 * a } // 1 < s < 2
        func near(_ s: Double) -> Double { (a + 2) * s * s * s - (a + 3) * s * s + 1 }       // s <= 1
        w[0] = far(1 + t)
        w[1] = near(t)
        w[2] = near(1 - t)
        w[3] = far(2 - t)
    }
}
