// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The invisible text layer of a PDF page, in the usual form of OCR text
// layers: each word in text render mode 3 (neither filled nor
// stroked), placed and stretched onto its box, in a font without visible
// glyphs. The font is a Type0 font with Identity-H encoding: each
// character is its UTF-16 code, every code shows the same glyph, and a
// ToUnicode map gives the code back as the character, so that search,
// selection, and copying work. That glyph is a single line from corner to
// corner of its box, which encloses no area: filled, it shows nothing,
// even in a viewer that ignored the render mode, and its bounds span the
// box, which PDFKit needs to select it (it selects nothing of an empty
// glyph). The font program is generated here from the TrueType tables'
// definitions, about 700 bytes.

import Foundation

public enum TextLayer {
    /// Each glyph's advance, in thousandths of the font size.
    static let advance = 500
    static let unitsPerEm = 1000
    static let fontName = "ScanSnapInvisibleText"

    /// The content-stream operators that draw `text` invisibly on a page of
    /// `widthPoints` by `heightPoints`, with the font as `/F0`. The words of
    /// a line share its baseline (the bottom edge of the line's box) and its
    /// height as font size, the way readers group text into lines; each word
    /// starts and ends where its own box does, projected onto that baseline,
    /// and a space stretched over the gap separates it from the next.
    public static func content(_ text: PageText, widthPoints: Double, heightPoints: Double) -> String {
        guard text.width > 0, text.height > 0 else { return "" }
        let sx = widthPoints / Double(text.width), sy = heightPoints / Double(text.height)
        // PDF space, y up.
        func pdf(_ p: TextPoint) -> (x: Double, y: Double) { (p.x * sx, heightPoints - p.y * sy) }
        var out = "BT\n3 Tr\n/F0 1 Tf\n"
        for line in text.lines {
            let start = pdf(line.box.bottomLeft), end = pdf(line.box.bottomRight)
            let length = hypot(end.x - start.x, end.y - start.y)
            let top = pdf(line.box.topLeft), topEnd = pdf(line.box.topRight)
            let height = (hypot(top.x - start.x, top.y - start.y) + hypot(topEnd.x - end.x, topEnd.y - end.y)) / 2
            guard length > 0, height > 0 else { continue }
            // Along the baseline, and across it (a quarter turn counterclockwise).
            let u = ((end.x - start.x) / length, (end.y - start.y) / length)
            let v = (-u.1 * height, u.0 * height)
            func position(_ p: TextPoint) -> Double {
                let q = pdf(p)
                return (q.x - start.x) * u.0 + (q.y - start.y) * u.1
            }
            /// Shows `codes` from `t0` to `t1` along the baseline.
            func show(_ codes: [UInt16], from t0: Double, to t1: Double) {
                // Text space: x along the baseline, scaled so that the
                // advances fill the stretch; y across it, one unit the height.
                let scale = (t1 - t0) / (Double(codes.count * advance) / Double(unitsPerEm))
                let origin = (start.x + t0 * u.0, start.y + t0 * u.1)
                out += [scale * u.0, scale * u.1, v.0, v.1, origin.0, origin.1].map(PDFWriter.number).joined(separator: " ")
                out += " Tm\n<" + codes.map { String(format: "%04X", $0) }.joined() + "> Tj\n"
            }
            let words = line.words.compactMap { word -> (codes: [UInt16], t0: Double, t1: Double)? in
                let codes = utf16(word.text)
                let t0 = position(word.box.bottomLeft), t1 = position(word.box.bottomRight)
                return codes.isEmpty || t1 <= t0 ? nil : (codes, t0, t1)
            }
            let sliver = 0.01 * height
            for (index, word) in words.enumerated() {
                show(word.codes, from: word.t0, to: word.t1)
                // The space keeps the word break in every reader; where the
                // boxes touch or overlap, it is a sliver at the word's end.
                guard index + 1 < words.count else { continue }
                show([0x20], from: word.t1, to: max(words[index + 1].t0, word.t1 + sliver))
            }
        }
        out += "ET\n"
        return out
    }

    /// The UTF-16 codes of `text`; characters outside the Basic
    /// Multilingual Plane become U+FFFD, since a code is one unit.
    static func utf16(_ text: String) -> [UInt16] {
        text.unicodeScalars.map { $0.value <= 0xFFFF && !(0xD800...0xDFFF).contains($0.value) ? UInt16($0.value) : 0xFFFD }
    }

    /// The ToUnicode CMap: each code is its own UTF-16 character. In
    /// ranges that differ only in the last byte, as the PDF reference
    /// requires; the surrogate block is left out.
    public static let toUnicode: String = {
        let ranges = (0..<256).filter { !(0xD8...0xDF).contains($0) }.map {
            String(format: "<%02X00> <%02XFF> <%02X00>", $0, $0, $0)
        }
        var blocks = ""
        for start in stride(from: 0, to: ranges.count, by: 100) {
            let block = ranges[start..<min(ranges.count, start + 100)]
            blocks += "\(block.count) beginbfrange\n" + block.joined(separator: "\n") + "\nendbfrange\n"
        }
        return """
            /CIDInit /ProcSet findresource begin
            12 dict begin
            begincmap
            /CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def
            /CMapName /Adobe-Identity-UCS def
            /CMapType 2 def
            1 begincodespacerange
            <0000> <FFFF>
            endcodespacerange
            \(blocks)endcmap
            CMapName currentdict /CMapResource defineresource pop
            end
            end

            """
    }()

    /// The CIDToGIDMap: every code to glyph 1.
    public static let cidToGID: [UInt8] = Array(repeating: [0, 1], count: 65536).flatMap { $0 }

    /// A TrueType font with two glyphs, an empty .notdef and the line that
    /// all codes show, each `advance` wide, with an em of `unitsPerEm`; its
    /// ascent is the whole em and its descent zero, so that a selection
    /// covers the word's box.
    public static let fontProgram: [UInt8] = {
        var tables: [(tag: String, data: [UInt8])] = []
        let em = unitsPerEm, width = advance
        // head
        var head = Bytes()
        head.u32(0x0001_0000); head.u32(0x0001_0000); head.u32(0) // checkSumAdjustment, set below
        head.u32(0x5F0F_3CF5); head.u16(0x000B); head.u16(em)
        head.u64(0); head.u64(0)
        head.i16(0); head.i16(0); head.i16(width); head.i16(em)
        head.u16(0); head.u16(3); head.i16(2); head.i16(0); head.i16(0)
        tables.append(("head", head.data))
        // hhea
        var hhea = Bytes()
        hhea.u32(0x0001_0000); hhea.i16(em); hhea.i16(0); hhea.i16(0)
        hhea.u16(width); hhea.i16(0); hhea.i16(0); hhea.i16(width)
        hhea.i16(1); hhea.i16(0); hhea.i16(0)
        for _ in 0..<4 { hhea.i16(0) }
        hhea.i16(0); hhea.u16(2)
        tables.append(("hhea", hhea.data))
        // maxp
        var maxp = Bytes()
        maxp.u32(0x0001_0000); maxp.u16(2)
        for value in [2, 1, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0] { maxp.u16(value) }
        tables.append(("maxp", maxp.data))
        // hmtx
        var hmtx = Bytes()
        for _ in 0..<2 { hmtx.u16(width); hmtx.i16(0) }
        tables.append(("hmtx", hmtx.data))
        // glyf: .notdef empty, glyph 1 one contour of two on-curve points,
        // (0, 0) and (advance, em). loca has short offsets (halved).
        var glyf = Bytes()
        glyf.i16(1); glyf.i16(0); glyf.i16(0); glyf.i16(width); glyf.i16(em)
        glyf.u16(1); glyf.u16(0)
        glyf.append([0x01, 0x01])
        glyf.i16(0); glyf.i16(width)
        glyf.i16(0); glyf.i16(em)
        var loca = Bytes()
        for offset in [0, 0, glyf.data.count / 2] { loca.u16(offset) }
        tables.append(("loca", loca.data))
        tables.append(("glyf", glyf.data))
        // cmap: a format 4 subtable that maps nothing (codes reach the
        // glyph through the CIDToGIDMap).
        var cmap = Bytes()
        cmap.u16(0); cmap.u16(1); cmap.u16(3); cmap.u16(1); cmap.u32(12)
        cmap.u16(4); cmap.u16(24); cmap.u16(0); cmap.u16(2); cmap.u16(2); cmap.u16(0); cmap.u16(0)
        cmap.u16(0xFFFF); cmap.u16(0); cmap.u16(0xFFFF); cmap.i16(1); cmap.u16(0)
        tables.append(("cmap", cmap.data))
        // name
        let names: [(Int, String)] = [(1, fontName), (2, "Regular"), (4, fontName), (6, fontName)]
        var name = Bytes(), strings = Bytes()
        name.u16(0); name.u16(names.count); name.u16(6 + 12 * names.count)
        for (id, value) in names {
            let utf16 = Array(value.utf16)
            name.u16(3); name.u16(1); name.u16(0x409); name.u16(id); name.u16(2 * utf16.count); name.u16(strings.data.count)
            for unit in utf16 { strings.u16(Int(unit)) }
        }
        tables.append(("name", name.data + strings.data))
        // OS/2, version 4
        var os2 = Bytes()
        os2.u16(4); os2.i16(width); os2.u16(400); os2.u16(5); os2.u16(0)
        for value in [650, 600, 0, 75, 650, 600, 0, 350, 50, 300, 0] { os2.i16(value) }
        os2.append([UInt8](repeating: 0, count: 10))
        for _ in 0..<4 { os2.u32(0) }
        os2.append(Array("NONE".utf8))
        os2.u16(0x0040); os2.u16(0x0020); os2.u16(0xFFFF)
        os2.i16(em); os2.i16(0); os2.i16(0); os2.u16(em); os2.u16(0)
        os2.u32(1); os2.u32(0)
        os2.i16(em / 2); os2.i16(em); os2.u16(0); os2.u16(0x20); os2.u16(0)
        tables.append(("OS/2", os2.data))
        // post, version 3: no glyph names.
        var post = Bytes()
        post.u32(0x0003_0000); post.u32(0); post.i16(-100); post.i16(50); post.u32(1)
        for _ in 0..<4 { post.u32(0) }
        tables.append(("post", post.data))

        tables.sort { $0.tag < $1.tag }
        var font = Bytes()
        let count = tables.count
        let power = 1 << Int(log2(Double(count)))
        font.u32(0x0001_0000); font.u16(count); font.u16(power * 16); font.u16(Int(log2(Double(power)))); font.u16((count - power) * 16)
        var offset = 12 + 16 * count
        var headOffset = 0
        for table in tables {
            font.append(Array(table.tag.utf8))
            font.u32(checksum(table.data)); font.u32(UInt32(offset)); font.u32(UInt32(table.data.count))
            if table.tag == "head" { headOffset = offset }
            offset += (table.data.count + 3) & ~3
        }
        for table in tables {
            font.append(table.data)
            font.append([UInt8](repeating: 0, count: ((table.data.count + 3) & ~3) - table.data.count))
        }
        var bytes = font.data
        let adjustment = UInt32(0xB1B0_AFBA) &- checksum(bytes)
        for k in 0..<4 { bytes[headOffset + 8 + k] = UInt8(truncatingIfNeeded: adjustment >> (24 - 8 * k)) }
        return bytes
    }()

    static func checksum(_ data: [UInt8]) -> UInt32 {
        var sum: UInt32 = 0
        for i in stride(from: 0, to: data.count, by: 4) {
            var word: UInt32 = 0
            for k in 0..<4 { word = word << 8 | UInt32(i + k < data.count ? data[i + k] : 0) }
            sum = sum &+ word
        }
        return sum
    }

    /// Big-endian bytes.
    struct Bytes {
        var data: [UInt8] = []
        mutating func u16(_ v: Int) { data += [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        mutating func i16(_ v: Int) { u16(v & 0xFFFF) }
        mutating func u32(_ v: UInt32) { data += (0..<4).map { UInt8(truncatingIfNeeded: v >> (24 - 8 * $0)) } }
        mutating func u64(_ v: UInt64) { data += (0..<8).map { UInt8(truncatingIfNeeded: v >> (56 - 8 * $0)) } }
        mutating func append(_ bytes: [UInt8]) { data += bytes }
    }
}
