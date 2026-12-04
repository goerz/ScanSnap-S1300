// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Black and white (Docs/processing.md, "Color, gray, or black and white").
// Adaptive is Sauvola's local threshold (Sauvola and Pietikäinen, Pattern
// Recognition 33, 2000): per pixel, with the mean m and standard deviation s
// of a window around it, T = m (1 + k (s / R - 1)). The window statistics
// come from running sums, so the cost does not depend on the window size (the
// idea of Shafait, Keysers, and Breuel, DRR 2008, with column sums in place
// of full integral images to keep the memory to a few rows). Fixed is a
// global threshold.

import Foundation

extension RasterPage {
    /// Sauvola's parameters: the window at 300 dpi, k, and R. With k = 0.2
    /// the threshold on flat paper is 0.8 of its level, where show-through
    /// and the paper's grain lie, and a back with show-through came out
    /// with 13000 specks; with 0.34 (Leptonica's default is 0.35) it is
    /// 0.66, with 230 specks, and text is 7 percent lighter.
    public static let sauvolaWindowAt300 = 31
    public static let sauvolaK = 0.34
    public static let sauvolaR = 128.0

    /// k per step of `image.brightness`: from 0.49 at -5 to 0.19 at +5,
    /// so that positive is darker, as on ScanSnap Manager's slider.
    public static let brightnessStepK = 0.03
    /// The fixed threshold moves by this much per step.
    public static let brightnessStepThreshold = 10

    /// The page in black and white, by `method`; `threshold` is for
    /// `.fixed`, and `brightness` (-5 to 5) darkens or lightens either. A
    /// mono page is returned as it is.
    public func binarized(_ method: Settings.Binarize, threshold: Int, brightness: Int = 0) -> RasterPage {
        switch kind {
        case .mono: self
        case .rgb, .gray:
            method == .fixed
                ? toMono(threshold: min(255, max(0, threshold + Self.brightnessStepThreshold * brightness)))
                : sauvola(k: Self.sauvolaK - Self.brightnessStepK * Double(brightness))
        }
    }

    /// The page through a gamma curve, out = 255 (in / 255)^(1 / gamma):
    /// above 1 lightens the midtones. Black and white pass unchanged, and
    /// so does a mono page.
    public func applyingGamma(_ gamma: Double) -> RasterPage {
        guard kind != .mono, gamma > 0, abs(gamma - 1) > 1e-9 else { return self }
        let table = (0..<256).map { UInt8((255 * pow(Double($0) / 255, 1 / gamma)).rounded()) }
        return RasterPage(kind: kind, width: width, height: height, resolution: resolution,
                          pixels: pixels.map { table[Int($0)] })
    }

    /// Sauvola's threshold on the luminance.
    public func sauvola(window windowAt300: Int = sauvolaWindowAt300, k: Double = sauvolaK,
                        r: Double = sauvolaR) -> RasterPage {
        let gray = kind == .rgb ? toGray() : self
        guard gray.kind == .gray else { return self }
        let w = width, h = height
        let radius = max(1, Int((Double(windowAt300) * Double(resolution) / 300 / 2).rounded()))
        let rowBytes = Self.bytesPerRow(.mono, w)
        var bits = [UInt8](repeating: 0, count: rowBytes * h)
        let strip = 128
        gray.pixels.withUnsafeBufferPointer { source in
            bits.withUnsafeMutableBufferPointer { target in
                nonisolated(unsafe) let g = source
                nonisolated(unsafe) let out = target
                DispatchQueue.concurrentPerform(iterations: (h + strip - 1) / strip) { chunk in
                    let y0 = chunk * strip, y1 = min(h, y0 + strip)
                    // Per column, the sum and sum of squares over the window's
                    // rows, clipped to the page.
                    var columnSum = [Int](repeating: 0, count: w)
                    var columnSquares = [Int](repeating: 0, count: w)
                    func add(_ y: Int, _ sign: Int) {
                        guard y >= 0 && y < h else { return }
                        let row = y * w
                        for x in 0..<w {
                            let v = Int(g[row + x])
                            columnSum[x] += sign * v
                            columnSquares[x] += sign * v * v
                        }
                    }
                    for y in (y0 - radius)...(y0 + radius) { add(y, 1) }
                    for y in y0..<y1 {
                        if y > y0 {
                            add(y + radius, 1)
                            add(y - radius - 1, -1)
                        }
                        let rows = min(h - 1, y + radius) - max(0, y - radius) + 1
                        var sum = 0, squares = 0
                        for x in 0...min(w - 1, radius) {
                            sum += columnSum[x]
                            squares += columnSquares[x]
                        }
                        for x in 0..<w {
                            if x > 0 {
                                if x + radius < w {
                                    sum += columnSum[x + radius]
                                    squares += columnSquares[x + radius]
                                }
                                if x - radius - 1 >= 0 {
                                    sum -= columnSum[x - radius - 1]
                                    squares -= columnSquares[x - radius - 1]
                                }
                            }
                            let n = Double((min(w - 1, x + radius) - max(0, x - radius) + 1) * rows)
                            let mean = Double(sum) / n
                            let variance = max(0, Double(squares) / n - mean * mean)
                            let t = mean * (1 + k * (variance.squareRoot() / r - 1))
                            if Double(g[y * w + x]) > t {
                                out[y * rowBytes + x / 8] |= 0x80 >> UInt8(x % 8)
                            }
                        }
                    }
                }
            }
        }
        return RasterPage(kind: .mono, width: w, height: h, resolution: resolution, pixels: bits)
    }
}
