// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// CCITT Group 4 (ITU-T T.6) encoding: each row is coded against the row
// above it (an imaginary white row for the first) in pass, vertical, and
// horizontal modes, with the modified Huffman run-length codes of T.4 for
// horizontal mode. The code tables below are the ones T.4 defines.

/// Group 4 compression of 1-bit pages, for `/CCITTFaxDecode` with `/K -1`.
public enum Group4 {
    /// Encodes a mono page (1 = white). The result ends with the
    /// end-of-facsimile-block code and is padded to a whole byte.
    public static func encode(_ page: RasterPage) -> [UInt8] {
        precondition(page.kind == .mono, "Group 4 takes 1-bit pages")
        return encode(width: page.width, height: page.height, bytesPerRow: page.bytesPerRow, pixels: page.pixels)
    }

    /// `pixels` holds rows of `bytesPerRow` bytes, most significant bit
    /// first, 1 for white.
    public static func encode(width: Int, height: Int, bytesPerRow: Int, pixels: [UInt8]) -> [UInt8] {
        var writer = BitWriter()
        var reference: [Int] = []
        var coding: [Int] = []
        reference.reserveCapacity(width + 1)
        coding.reserveCapacity(width + 1)
        pixels.withUnsafeBufferPointer { bits in
            for y in 0..<height {
                changes(of: bits.baseAddress! + y * bytesPerRow, width: width, into: &coding)
                encodeRow(coding, reference: reference, width: width, into: &writer)
                swap(&reference, &coding)
            }
        }
        // EOFB: two EOL codes.
        writer.write(0b0000_0000_0001, length: 12)
        writer.write(0b0000_0000_0001, length: 12)
        return writer.finish()
    }

    /// The changing elements of a row: the positions where the color
    /// differs from the pixel to the left (white before the row). Even
    /// indices start black runs, odd ones white runs.
    static func changes(of row: UnsafePointer<UInt8>, width: Int, into result: inout [Int]) {
        result.removeAll(keepingCapacity: true)
        var black = false
        for x in 0..<width {
            let isBlack = row[x >> 3] & (0x80 >> UInt8(x & 7)) == 0
            if isBlack != black {
                result.append(x)
                black = isBlack
            }
        }
    }

    /// The first changing element after `after` whose color is the opposite
    /// of `black`, or `width`; with its index in `changes`.
    @inline(__always)
    static func next(_ changes: [Int], after position: Int, startsBlack: Bool, width: Int) -> (Int, Int) {
        // Binary search for the first change right of `position`.
        var low = 0, high = changes.count
        while low < high {
            let mid = (low + high) / 2
            if changes[mid] > position { high = mid } else { low = mid + 1 }
        }
        // A change at an even index starts black.
        if low < changes.count && (low % 2 == 0) != startsBlack { low += 1 }
        return low < changes.count ? (changes[low], low) : (width, changes.count)
    }

    static func encodeRow(_ coding: [Int], reference: [Int], width: Int, into writer: inout BitWriter) {
        var a0 = -1
        var black = false
        var codingIndex = 0
        while a0 < width {
            // a1: the next change on the coding line; a2 the one after.
            while codingIndex < coding.count && coding[codingIndex] <= a0 { codingIndex += 1 }
            let a1 = codingIndex < coding.count ? coding[codingIndex] : width
            let a2 = codingIndex + 1 < coding.count ? coding[codingIndex + 1] : width
            // b1: the next change on the reference line of the opposite
            // color to a0's; b2 the one after.
            let (b1, b1Index) = next(reference, after: a0, startsBlack: !black, width: width)
            let b2 = b1Index + 1 < reference.count ? reference[b1Index + 1] : width

            if b2 < a1 {
                writer.write(0b0001, length: 4) // pass
                a0 = b2
            } else if abs(a1 - b1) <= 3 {
                let (code, length) = vertical[a1 - b1 + 3]
                writer.write(code, length: length)
                a0 = a1
                black.toggle()
            } else {
                writer.write(0b001, length: 3) // horizontal
                let start = max(a0, 0)
                writeRun(a1 - start, black: black, into: &writer)
                writeRun(a2 - a1, black: !black, into: &writer)
                a0 = a2
            }
        }
    }

    /// One run: makeup codes for the multiples of 64, then a terminating code.
    static func writeRun(_ length: Int, black: Bool, into writer: inout BitWriter) {
        var run = length
        while run >= 2560 {
            let (code, bits) = extendedMakeup[2560 / 64 - 28]
            writer.write(code, length: bits)
            run -= 2560
        }
        if run >= 64 {
            let multiple = run / 64
            let (code, bits) = multiple >= 28
                ? extendedMakeup[multiple - 28]
                : (black ? blackMakeup : whiteMakeup)[multiple - 1]
            writer.write(code, length: bits)
            run -= multiple * 64
        }
        let (code, bits) = (black ? blackTerminating : whiteTerminating)[run]
        writer.write(code, length: bits)
    }

    // MARK: Codes

    /// VL3, VL2, VL1, V0, VR1, VR2, VR3, indexed by a1 - b1 + 3.
    static let vertical: [(UInt32, Int)] = [
        (0b0000010, 7), (0b000010, 6), (0b010, 3), (0b1, 1), (0b011, 3), (0b000011, 6), (0b0000011, 7),
    ]

    private static func table(_ codes: [String]) -> [(UInt32, Int)] {
        codes.map { (UInt32($0, radix: 2)!, $0.count) }
    }

    /// Run lengths 0 to 63.
    static let whiteTerminating = table([
        "00110101", "000111", "0111", "1000", "1011", "1100", "1110", "1111",
        "10011", "10100", "00111", "01000", "001000", "000011", "110100", "110101",
        "101010", "101011", "0100111", "0001100", "0001000", "0010111", "0000011", "0000100",
        "0101000", "0101011", "0010011", "0100100", "0011000", "00000010", "00000011", "00011010",
        "00011011", "00010010", "00010011", "00010100", "00010101", "00010110", "00010111", "00101000",
        "00101001", "00101010", "00101011", "00101100", "00101101", "00000100", "00000101", "00001010",
        "00001011", "01010010", "01010011", "01010100", "01010101", "00100100", "00100101", "01011000",
        "01011001", "01011010", "01011011", "01001010", "01001011", "00110010", "00110011", "00110100",
    ])

    static let blackTerminating = table([
        "0000110111", "010", "11", "10", "011", "0011", "0010", "00011",
        "000101", "000100", "0000100", "0000101", "0000111", "00000100", "00000111", "000011000",
        "0000010111", "0000011000", "0000001000", "00001100111", "00001101000", "00001101100", "00000110111", "00000101000",
        "00000010111", "00000011000", "000011001010", "000011001011", "000011001100", "000011001101", "000001101000", "000001101001",
        "000001101010", "000001101011", "000011010010", "000011010011", "000011010100", "000011010101", "000011010110", "000011010111",
        "000001101100", "000001101101", "000011011010", "000011011011", "000001010100", "000001010101", "000001010110", "000001010111",
        "000001100100", "000001100101", "000001010010", "000001010011", "000000100100", "000000110111", "000000111000", "000000100111",
        "000000101000", "000001011000", "000001011001", "000000101011", "000000101100", "000001011010", "000001100110", "000001100111",
    ])

    /// Run lengths 64 to 1728 in steps of 64.
    static let whiteMakeup = table([
        "11011", "10010", "010111", "0110111", "00110110", "00110111", "01100100", "01100101",
        "01101000", "01100111", "011001100", "011001101", "011010010", "011010011", "011010100", "011010101",
        "011010110", "011010111", "011011000", "011011001", "011011010", "011011011", "010011000", "010011001",
        "010011010", "011000", "010011011",
    ])

    static let blackMakeup = table([
        "0000001111", "000011001000", "000011001001", "000001011011", "000000110011", "000000110100", "000000110101", "0000001101100",
        "0000001101101", "0000001001010", "0000001001011", "0000001001100", "0000001001101", "0000001110010", "0000001110011", "0000001110100",
        "0000001110101", "0000001110110", "0000001110111", "0000001010010", "0000001010011", "0000001010100", "0000001010101", "0000001011010",
        "0000001011011", "0000001100100", "0000001100101",
    ])

    /// Run lengths 1792 to 2560 in steps of 64, for both colors.
    static let extendedMakeup = table([
        "00000001000", "00000001100", "00000001101", "000000010010", "000000010011", "000000010100", "000000010101",
        "000000010110", "000000010111", "000000011100", "000000011101", "000000011110", "000000011111",
    ])
}

/// Bits, most significant first.
struct BitWriter {
    private var bytes: [UInt8] = []
    private var current: UInt32 = 0
    private var count = 0

    mutating func write(_ code: UInt32, length: Int) {
        for i in stride(from: length - 1, through: 0, by: -1) {
            current = current << 1 | (code >> UInt32(i) & 1)
            count += 1
            if count == 8 {
                bytes.append(UInt8(current))
                current = 0
                count = 0
            }
        }
    }

    mutating func finish() -> [UInt8] {
        if count > 0 {
            bytes.append(UInt8(current << UInt32(8 - count)))
            current = 0
            count = 0
        }
        return bytes
    }
}
