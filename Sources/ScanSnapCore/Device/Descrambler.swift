// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The raw line layout is protocol knowledge from the epjitsu backend of SANE
// (m. allan noah and contributors).

/// Where the bytes of one sensor's pixel sit in a raw line. A raw line holds
/// three color planes, `planeStride` bytes apart. Within a plane, raw column
/// `k` of sensor `s` is byte `3k + s`: sensor 0 is the front head, sensor 1
/// the back head. The planes are blue, red, green, which this code calls
/// "raw channel" order.
public struct LineLayout: Sendable, Equatable {
    public let lineStride: Int
    public let planeStride: Int
    public let planeWidth: Int
    /// Columns per inch in the raw line, and in the unpacked line.
    public let inputResolution: Int
    public let outputResolution: Int
    public let outputWidth: Int

    public init(lineStride: Int, planeStride: Int, planeWidth: Int,
                inputResolution: Int, outputResolution: Int, outputWidth: Int) {
        self.lineStride = lineStride
        self.planeStride = planeStride
        self.planeWidth = planeWidth
        self.inputResolution = inputResolution
        self.outputResolution = outputResolution
        self.outputWidth = outputWidth
    }

    /// The image lines of a scan, unpacked at `resolution`.
    public static func scan(_ mode: ScanMode, resolution: Int) -> LineLayout {
        LineLayout(lineStride: mode.lineStride, planeStride: mode.planeStride, planeWidth: mode.planeWidth,
                   inputResolution: mode.xResolution, outputResolution: resolution,
                   outputWidth: mode.outputWidth(resolution: resolution))
    }

    /// Calibration lines, unpacked at full width.
    public static func calibration(_ mode: ScanMode) -> LineLayout {
        LineLayout(lineStride: mode.calibrationLineStride, planeStride: mode.calibrationPlaneStride,
                   planeWidth: mode.calibrationPlaneWidth, inputResolution: 1, outputResolution: 1,
                   outputWidth: mode.calibrationPlaneWidth)
    }

    /// The raw columns that make up output column `x`: those whose position
    /// scaled to the output resolution rounds down to `x`.
    @inline(__always)
    func rawColumns(of x: Int) -> Range<Int> {
        let start = (x * inputResolution + outputResolution - 1) / outputResolution
        let end = ((x + 1) * inputResolution + outputResolution - 1) / outputResolution
        return start..<min(end, planeWidth)
    }
}

public enum Descrambler {
    /// Unpacks one sensor's part of one raw line into `outputWidth` pixels of
    /// three bytes in raw channel order. When the output resolution is lower,
    /// each output pixel is the mean of its raw columns.
    public static func unpack(_ raw: UnsafeBufferPointer<UInt8>, lineStart: Int, sensor: Int,
                              layout: LineLayout, into output: UnsafeMutablePointer<UInt8>) {
        let blue = lineStart + sensor
        let red = blue + layout.planeStride
        let green = red + layout.planeStride
        if layout.inputResolution == layout.outputResolution {
            for x in 0..<min(layout.planeWidth, layout.outputWidth) {
                output[3 * x] = raw[blue + 3 * x]
                output[3 * x + 1] = raw[red + 3 * x]
                output[3 * x + 2] = raw[green + 3 * x]
            }
            return
        }
        for x in 0..<layout.outputWidth {
            let columns = layout.rawColumns(of: x)
            guard !columns.isEmpty else { break }
            var b = 0, r = 0, g = 0
            for k in columns {
                b += Int(raw[blue + 3 * k])
                r += Int(raw[red + 3 * k])
                g += Int(raw[green + 3 * k])
            }
            let n = columns.count
            output[3 * x] = UInt8(b / n)
            output[3 * x + 1] = UInt8(r / n)
            output[3 * x + 2] = UInt8(g / n)
        }
    }

    /// Unpacks every line of a raw buffer for both sensors. The result is
    /// indexed `[sensor][(line * outputWidth + x) * 3 + channel]`, in raw
    /// channel order.
    public static func unpackAll(_ raw: [UInt8], lines: Int, layout: LineLayout) -> [[UInt8]] {
        let rowBytes = layout.outputWidth * 3
        return (0..<2).map { sensor in
            var image = [UInt8](repeating: 0, count: rowBytes * lines)
            raw.withUnsafeBufferPointer { input in
                image.withUnsafeMutableBufferPointer { output in
                    for line in 0..<lines {
                        unpack(input, lineStart: line * layout.lineStride, sensor: sensor, layout: layout,
                               into: output.baseAddress! + line * rowBytes)
                    }
                }
            }
            return image
        }
    }
}
