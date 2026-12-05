// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// A page ready to be written: 8-bit RGB, 8-bit gray, or 1-bit mono, with
/// its resolution, so that its physical size is exact.
public struct RasterPage: Sendable {
    public enum Kind: String, Sendable {
        case rgb, gray
        /// One bit per pixel, packed from the most significant bit, rows
        /// padded to whole bytes; 1 is white, as in PDF's DeviceGray.
        case mono
    }

    public let kind: Kind
    public let width: Int
    public let height: Int
    /// Pixels per inch, the same across and along the feed.
    public let resolution: Int
    public let pixels: [UInt8]

    public init(kind: Kind, width: Int, height: Int, resolution: Int, pixels: [UInt8]) {
        precondition(pixels.count == Self.bytesPerRow(kind, width) * height, "pixel buffer size")
        self.kind = kind
        self.width = width
        self.height = height
        self.resolution = resolution
        self.pixels = pixels
    }

    public static func bytesPerRow(_ kind: Kind, _ width: Int) -> Int {
        switch kind {
        case .rgb: width * 3
        case .gray: width
        case .mono: (width + 7) / 8
        }
    }

    public var bytesPerRow: Int { Self.bytesPerRow(kind, width) }
    public var bitsPerComponent: Int { kind == .mono ? 1 : 8 }
    public var components: Int { kind == .rgb ? 3 : 1 }

    /// The size in PDF points (1/72 inch).
    public var widthPoints: Double { Double(width) * 72 / Double(resolution) }
    public var heightPoints: Double { Double(height) * 72 / Double(resolution) }

    public struct ReadError: Error, CustomStringConvertible, Sendable {
        public let message: String
        public var description: String { message }
    }

    /// Writes a binary PPM: P6 for color, P5 for gray, P4 for black and
    /// white (where a set bit is black, the opposite of a mono page), as
    /// `readPPM` reads them.
    public func writePPM(to url: URL) throws {
        let header = switch kind {
        case .rgb: "P6\n\(width) \(height)\n255\n"
        case .gray: "P5\n\(width) \(height)\n255\n"
        case .mono: "P4\n\(width) \(height)\n"
        }
        try Data(header.utf8).write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        // The pixels go from their own storage, without a copy.
        if kind == .mono {
            try handle.write(contentsOf: pixels.map { ~$0 })
        } else {
            try pixels.withUnsafeBytes { try handle.write(contentsOf: $0) }
        }
    }

    /// Reads a binary PPM (P6, maxval 255), as the session folder holds them,
    /// or a binary PGM (P5) or PBM (P4), as the page processing may write
    /// them.
    public static func readPPM(_ url: URL, resolution: Int) throws(ReadError) -> RasterPage {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw ReadError(message: "cannot read \(url.path)")
        }
        // "P6" or "P5", width, height, maxval, separated by whitespace, then
        // one whitespace byte and the pixels.
        var fields: [Int] = []
        var index = data.startIndex
        guard data.count > 2, data[index] == UInt8(ascii: "P"),
              (UInt8(ascii: "4")...UInt8(ascii: "6")).contains(data[index + 1]) else {
            throw ReadError(message: "\(url.path) is not a binary PPM")
        }
        let kind: Kind = [UInt8(ascii: "6"): .rgb, UInt8(ascii: "5"): .gray, UInt8(ascii: "4"): .mono][data[index + 1]]!
        index += 2
        // A PBM has no maxval.
        while fields.count < (kind == .mono ? 2 : 3) {
            while index < data.endIndex, data[index] == 0x20 || data[index] == 0x0a || data[index] == 0x0d || data[index] == 0x09 {
                index += 1
            }
            var value = 0
            var digits = 0
            while index < data.endIndex, (0x30...0x39).contains(data[index]), digits < 9 {
                value = value * 10 + Int(data[index] - 0x30)
                index += 1
                digits += 1
            }
            guard digits > 0 else { throw ReadError(message: "\(url.path) has a broken PPM header") }
            fields.append(value)
        }
        index += 1
        let (width, height) = (fields[0], fields[1])
        if kind == .mono {
            guard width > 0, height > 0, data.endIndex - index == bytesPerRow(.mono, width) * height else {
                throw ReadError(message: "\(url.path): expected \(width) x \(height) 1-bit pixels")
            }
            // In a PBM a set bit is black.
            return RasterPage(kind: .mono, width: width, height: height, resolution: resolution,
                              pixels: data[index...].map { ~$0 })
        }
        guard fields[2] == 255, width > 0, height > 0, data.endIndex - index == width * height * (kind == .rgb ? 3 : 1) else {
            throw ReadError(message: "\(url.path): expected \(width) x \(height) 8-bit \(kind == .rgb ? "RGB" : "gray") pixels")
        }
        return RasterPage(kind: kind, width: width, height: height, resolution: resolution,
                          pixels: [UInt8](data[index...]))
    }

    /// Luminance with the Rec. 601 weights.
    public func toGray() -> RasterPage {
        guard kind == .rgb else { return self }
        var gray = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeBufferPointer { rgb in
            gray.withUnsafeMutableBufferPointer { out in
                for i in 0..<(width * height) {
                    let r = UInt32(rgb[3 * i]), g = UInt32(rgb[3 * i + 1]), b = UInt32(rgb[3 * i + 2])
                    out[i] = UInt8((299 * r + 587 * g + 114 * b + 500) / 1000)
                }
            }
        }
        return RasterPage(kind: .gray, width: width, height: height, resolution: resolution, pixels: gray)
    }

    /// A 1-bit page as 8-bit gray, black 0 and white 255; other pages as
    /// they are.
    public func expandedToGray() -> RasterPage {
        guard kind == .mono else { return self }
        var gray = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width where pixels[y * bytesPerRow + x / 8] & (0x80 >> UInt8(x % 8)) != 0 {
                gray[y * width + x] = 255
            }
        }
        return RasterPage(kind: .gray, width: width, height: height, resolution: resolution, pixels: gray)
    }

    /// Black where the gray level is below `threshold`.
    public func toMono(threshold: Int) -> RasterPage {
        let gray = kind == .rgb ? toGray() : self
        guard gray.kind == .gray else { return self }
        let rowBytes = Self.bytesPerRow(.mono, width)
        var bits = [UInt8](repeating: 0, count: rowBytes * height)
        gray.pixels.withUnsafeBufferPointer { g in
            bits.withUnsafeMutableBufferPointer { out in
                for y in 0..<height {
                    for x in 0..<width where Int(g[y * width + x]) >= threshold {
                        out[y * rowBytes + x / 8] |= 0x80 >> UInt8(x % 8)
                    }
                }
            }
        }
        return RasterPage(kind: .mono, width: width, height: height, resolution: resolution, pixels: bits)
    }
}
