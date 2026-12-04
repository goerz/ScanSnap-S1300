// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// An image as a PDF stream: its pixels, already compressed.
public struct PDFImage: Sendable {
    public enum Filter: Sendable, Equatable {
        /// JPEG data as it is.
        case dct
        /// zlib data.
        case flate
        /// CCITT Group 4 data, with the image's columns and rows.
        case ccittG4
    }

    public let width: Int
    public let height: Int
    public let gray: Bool
    public let bitsPerComponent: Int
    public let filter: Filter
    public let data: Data

    public init(width: Int, height: Int, gray: Bool, bitsPerComponent: Int, filter: Filter, data: Data) {
        self.width = width
        self.height = height
        self.gray = gray
        self.bitsPerComponent = bitsPerComponent
        self.filter = filter
        self.data = data
    }
}

/// What goes into the document information dictionary.
public struct PDFMetadata: Sendable, Equatable {
    public var title: String?
    public var keywords: [String] = []
    public var created: Date?
    public var producer = "scansnap"

    public init(title: String? = nil, keywords: [String] = [], created: Date? = nil) {
        self.title = title
        self.keywords = keywords
        self.created = created
    }
}

/// Writes a PDF of image pages, one page per image, straight to a file, so
/// that a long document never has to fit in memory. Each page is the image
/// scaled to the page, whose size comes from the image's resolution.
public final class PDFWriter {
    private let handle: FileHandle
    private var offset = 0
    /// Byte offset of each object, by object number (index 0 unused).
    private var offsets: [Int] = [0]
    private var pageObjects: [Int] = []
    private var finished = false
    /// For tests: the bytes the volume takes before a write fails as on a
    /// full volume, the part that fits written.
    private let capacity: Int?

    // Fixed object numbers; pages follow from 4.
    private let catalogObject = 1
    private let pagesObject = 2
    private let infoObject = 3

    public struct WriteError: Error, CustomStringConvertible, Sendable {
        public let message: String
        public var description: String { message }
    }

    /// Creates (or truncates) the file at `url`.
    public convenience init(url: URL) throws(WriteError) {
        try self.init(url: url, capacity: nil)
    }

    init(url: URL, capacity: Int?) throws(WriteError) {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            throw WriteError(message: "cannot create \(url.path): \(String(cString: strerror(errno)))")
        }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        self.capacity = capacity
        offsets = [0, 0, 0, 0]
        // A comment with high bytes marks the file as binary.
        try write(Data("%PDF-1.4\n%".utf8) + Data([0xe2, 0xe3, 0xcf, 0xd3, 0x0a]))
    }

    deinit {
        if !finished { try? handle.close() }
    }

    private func write(_ data: Data) throws(WriteError) {
        if let capacity, offset + data.count > capacity {
            try? handle.write(contentsOf: data.prefix(max(0, capacity - offset)))
            offset = max(offset, capacity)
            throw WriteError(message: "write failed: \(String(cString: strerror(ENOSPC)))")
        }
        do {
            try handle.write(contentsOf: data)
        } catch {
            throw WriteError(message: "write failed: \(error.localizedDescription)")
        }
        offset += data.count
    }

    private func write(_ text: String) throws(WriteError) { try write(Data(text.utf8)) }

    private func newObject() -> Int {
        offsets.append(0)
        return offsets.count - 1
    }

    private func beginObject(_ number: Int) throws(WriteError) {
        offsets[number] = offset
        try write("\(number) 0 obj\n")
    }

    private func stream(_ number: Int, dictionary: String, data: Data) throws(WriteError) {
        try beginObject(number)
        try write("<< \(dictionary) /Length \(data.count) >>\nstream\n")
        try write(data)
        try write("\nendstream\nendobj\n")
    }

    /// Adds a page showing `image` at `widthPoints` by `heightPoints`, with
    /// `text` as an invisible text layer over it.
    public func addPage(_ image: PDFImage, widthPoints: Double, heightPoints: Double,
                        text: PageText? = nil) throws(WriteError) {
        let page = newObject()
        let content = newObject()
        let xobject = newObject()
        pageObjects.append(page)

        var dictionary = "/Type /XObject /Subtype /Image /Width \(image.width) /Height \(image.height) "
            + "/ColorSpace /\(image.gray ? "DeviceGray" : "DeviceRGB") /BitsPerComponent \(image.bitsPerComponent)"
        switch image.filter {
        case .dct: dictionary += " /Filter /DCTDecode"
        case .flate: dictionary += " /Filter /FlateDecode"
        case .ccittG4:
            dictionary += " /Filter /CCITTFaxDecode /DecodeParms << /K -1 /Columns \(image.width) /Rows \(image.height) /BlackIs1 false >>"
        }
        try stream(xobject, dictionary: dictionary, data: image.data)

        let w = Self.number(widthPoints), h = Self.number(heightPoints)
        var operators = "q\n\(w) 0 0 \(h) 0 0 cm\n/Im0 Do\nQ\n"
        var fonts = ""
        if let text, !text.isEmpty {
            operators += TextLayer.content(text, widthPoints: widthPoints, heightPoints: heightPoints)
            fonts = " /Font << /F0 \(try glyphlessFont()) 0 R >>"
        }
        try stream(content, dictionary: "/Filter /FlateDecode", data: Zlib.compress(Array(operators.utf8)))

        try beginObject(page)
        try write("<< /Type /Page /Parent \(pagesObject) 0 R /MediaBox [0 0 \(w) \(h)] "
            + "/Resources << /XObject << /Im0 \(xobject) 0 R >>\(fonts) >> /Contents \(content) 0 R >>\nendobj\n")
    }

    /// The font of the text layer, written on first use: a Type0 font over
    /// the glyphless TrueType font of `TextLayer`.
    private var fontObject: Int?

    private func glyphlessFont() throws(WriteError) -> Int {
        if let fontObject { return fontObject }
        let type0 = newObject(), cid = newObject(), descriptor = newObject()
        let program = newObject(), toUnicode = newObject(), cidToGID = newObject()
        let name = "/\(TextLayer.fontName)"
        try beginObject(type0)
        try write("<< /Type /Font /Subtype /Type0 /BaseFont \(name) /Encoding /Identity-H "
            + "/DescendantFonts [\(cid) 0 R] /ToUnicode \(toUnicode) 0 R >>\nendobj\n")
        try beginObject(cid)
        try write("<< /Type /Font /Subtype /CIDFontType2 /BaseFont \(name) "
            + "/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> "
            + "/FontDescriptor \(descriptor) 0 R /DW \(TextLayer.advance) /CIDToGIDMap \(cidToGID) 0 R >>\nendobj\n")
        try beginObject(descriptor)
        try write("<< /Type /FontDescriptor /FontName \(name) /Flags 5 /FontBBox [0 0 \(TextLayer.advance) \(TextLayer.unitsPerEm)] "
            + "/ItalicAngle 0 /Ascent \(TextLayer.unitsPerEm) /Descent -1 /CapHeight \(TextLayer.unitsPerEm) /StemV 80 "
            + "/FontFile2 \(program) 0 R >>\nendobj\n")
        try stream(program, dictionary: "/Filter /FlateDecode /Length1 \(TextLayer.fontProgram.count)",
                   data: Zlib.compress(TextLayer.fontProgram))
        try stream(toUnicode, dictionary: "/Filter /FlateDecode", data: Zlib.compress(Array(TextLayer.toUnicode.utf8)))
        try stream(cidToGID, dictionary: "/Filter /FlateDecode", data: Zlib.compress(TextLayer.cidToGID))
        fontObject = type0
        return type0
    }

    /// Writes the page tree, the catalog, the information dictionary, and
    /// the cross-reference table, and closes the file.
    /// `session` goes into the information dictionary as `/ScanSnapSession`
    /// (whatever `metadata` is), so that `--reprocess` can find the raw pages.
    public func finish(metadata: PDFMetadata?, session: String? = nil) throws(WriteError) {
        guard !pageObjects.isEmpty else { throw WriteError(message: "a PDF needs at least one page") }
        try beginObject(pagesObject)
        try write("<< /Type /Pages /Kids [\(pageObjects.map { "\($0) 0 R" }.joined(separator: " "))] /Count \(pageObjects.count) >>\nendobj\n")
        try beginObject(catalogObject)
        try write("<< /Type /Catalog /Pages \(pagesObject) 0 R >>\nendobj\n")
        try beginObject(infoObject)
        var info = ["/Producer \(Self.textString(metadata?.producer ?? "scansnap"))"]
        if let metadata {
            if let title = metadata.title { info.append("/Title \(Self.textString(title))") }
            if !metadata.keywords.isEmpty { info.append("/Keywords \(Self.textString(metadata.keywords.joined(separator: ", ")))") }
            if let created = metadata.created { info.append("/CreationDate (\(Self.date(created)))") }
        }
        if let session, OutputSession.isValid(session) { info.append("/ScanSnapSession \(Self.textString(session))") }
        try write("<< \(info.joined(separator: " ")) >>\nendobj\n")

        let xref = offset
        var table = "xref\n0 \(offsets.count)\n0000000000 65535 f \n"
        for number in 1..<offsets.count {
            table += String(format: "%010d 00000 n \n", offsets[number])
        }
        let id = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        table += "trailer\n<< /Size \(offsets.count) /Root \(catalogObject) 0 R /Info \(infoObject) 0 R /ID [<\(id)> <\(id)>] >>\n"
        table += "startxref\n\(xref)\n%%EOF\n"
        try write(table)
        do {
            try handle.close()
        } catch {
            throw WriteError(message: "closing the PDF failed: \(error.localizedDescription)")
        }
        finished = true
    }

    /// A number as PDF writes it: no exponent, at most four decimals.
    static func number(_ value: Double) -> String {
        var text = String(format: "%.4f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// A text string: literal when plain ASCII, UTF-16BE with a byte order
    /// mark otherwise.
    /// The `/ScanSnapSession` entry of a PDF this writer produced: the
    /// trailer names the information dictionary, which is the last object
    /// before the cross-reference table. Nothing else of the file is read,
    /// and other PDFs give nil.
    public static func session(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        // The information dictionary, the cross-reference table (20 bytes
        // per object), and the trailer: the last megabyte holds them for any
        // file of fewer than about 10000 pages.
        let tailLength = min(size, 1 << 20)
        guard (try? handle.seek(toOffset: size - tailLength)) != nil, let data = try? handle.readToEnd(),
              let tail = String(data: data, encoding: .isoLatin1),
              let trailer = tail.range(of: "trailer", options: .backwards)
        else { return nil }
        guard let info = tail[trailer.upperBound...].firstMatch(of: /\/Info (\d+) 0 R/),
              let object = tail.range(of: "\n\(info.1) 0 obj", options: .backwards),
              let end = tail.range(of: "endobj", range: object.upperBound..<tail.endIndex)
        else { return nil }
        let dictionary = tail[object.upperBound..<end.lowerBound]
        guard let match = dictionary.firstMatch(of: /\/ScanSnapSession \(([^()\\]*)\)/) else { return nil }
        return String(match.1)
    }

    static func textString(_ text: String) -> String {
        if text.allSatisfy({ $0.isASCII && !$0.isNewline && $0 != "\r" }) {
            var escaped = ""
            for c in text {
                if c == "(" || c == ")" || c == "\\" { escaped.append("\\") }
                escaped.append(c)
            }
            return "(\(escaped))"
        }
        let units = [0xfeff] + Array(text.utf16)
        return "<" + units.map { String(format: "%04X", $0) }.joined() + ">"
    }

    /// `D:YYYYMMDDHHmmSS+hh'mm'` in the local time zone.
    static func date(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMddHHmmss"
        let seconds = timeZone.secondsFromGMT(for: date)
        let sign = seconds < 0 ? "-" : "+"
        let minutes = abs(seconds) / 60
        return "D:" + formatter.string(from: date) + String(format: "%@%02d'%02d'", sign, minutes / 60, minutes % 60)
    }
}

/// zlib streams (RFC 1950) for FlateDecode: Foundation compresses to raw
/// DEFLATE, which gets the zlib header and the Adler-32 checksum here.
public enum Zlib {
    public static func compress(_ bytes: [UInt8]) -> Data {
        let deflated = (try? (Data(bytes) as NSData).compressed(using: .zlib) as Data) ?? Data()
        var result = Data([0x78, 0x9c])
        result.append(deflated)
        let sum = adler32(bytes)
        result.append(contentsOf: [UInt8(sum >> 24), UInt8(sum >> 16 & 0xff), UInt8(sum >> 8 & 0xff), UInt8(sum & 0xff)])
        return result
    }

    public static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        var index = 0
        while index < bytes.count {
            // 5552 bytes keep the sums below 2^32 before the modulo.
            let end = min(index + 5552, bytes.count)
            for i in index..<end {
                a += UInt32(bytes[i])
                b += a
            }
            a %= 65521
            b %= 65521
            index = end
        }
        return b << 16 | a
    }
}
