// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The recognized text of a page, as the tool's own value.
// Recognition produces it, the session folder keeps it as JSON, and the
// PDF writer and the sidecar take only it, so that a later stage can
// refine the text between recognition and writing, also for old sessions.
// Positions are in the pixels of the final page, origin at the top left,
// y down, the way the page image is stored.

import Foundation

/// A point on the page, in pixels.
public struct TextPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }
}

/// A box around text: its four corners, in reading direction. The text runs
/// from the left corners to the right ones, and the top is the side of the
/// ascenders, so that a box turned with the text describes it.
public struct TextQuad: Codable, Equatable, Sendable {
    public var topLeft: TextPoint
    public var topRight: TextPoint
    public var bottomRight: TextPoint
    public var bottomLeft: TextPoint

    public init(topLeft: TextPoint, topRight: TextPoint, bottomRight: TextPoint, bottomLeft: TextPoint) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomRight = bottomRight
        self.bottomLeft = bottomLeft
    }

    /// An upright box.
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.init(topLeft: TextPoint(x, y), topRight: TextPoint(x + width, y),
                  bottomRight: TextPoint(x + width, y + height), bottomLeft: TextPoint(x, y + height))
    }

    /// The length along the text (the bottom edge).
    public var length: Double { hypot(bottomRight.x - bottomLeft.x, bottomRight.y - bottomLeft.y) }

    /// The height across the text (left and right edges, averaged).
    public var height: Double {
        (hypot(topLeft.x - bottomLeft.x, topLeft.y - bottomLeft.y) + hypot(topRight.x - bottomRight.x, topRight.y - bottomRight.y)) / 2
    }

    /// The direction of the text, in radians from the page's x axis, with
    /// y down (so a positive angle turns clockwise on the page).
    public var angle: Double { atan2(bottomRight.y - bottomLeft.y, bottomRight.x - bottomLeft.x) }

    /// The center.
    public var center: TextPoint {
        TextPoint((topLeft.x + topRight.x + bottomRight.x + bottomLeft.x) / 4,
                  (topLeft.y + topRight.y + bottomRight.y + bottomLeft.y) / 4)
    }
}

public struct TextWord: Codable, Equatable, Sendable {
    public var text: String
    public var box: TextQuad

    public init(text: String, box: TextQuad) {
        self.text = text
        self.box = box
    }
}

public struct TextLine: Codable, Equatable, Sendable {
    public var text: String
    /// The recognizer's confidence, 0 to 1.
    public var confidence: Double
    public var box: TextQuad
    /// The line's words, in reading order, each with its own box.
    public var words: [TextWord]

    public init(text: String, confidence: Double, box: TextQuad, words: [TextWord]) {
        self.text = text
        self.confidence = confidence
        self.box = box
        self.words = words
    }
}

public struct PageText: Codable, Equatable, Sendable {
    /// The page the positions refer to, in pixels, and its resolution.
    public var width: Int
    public var height: Int
    public var resolution: Int
    /// What produced the text (engine, recognition level, OS version).
    public var source: String
    /// The lines in reading order.
    public var lines: [TextLine]

    public init(width: Int, height: Int, resolution: Int, source: String, lines: [TextLine]) {
        self.width = width
        self.height = height
        self.resolution = resolution
        self.source = source
        self.lines = lines
    }

    public var isEmpty: Bool { lines.allSatisfy { $0.words.isEmpty } }

    /// The page's text: one line per recognized line.
    public var plainText: String { lines.map(\.text).joined(separator: "\n") }

    /// The page's text with paragraphs: lines that follow each other closely
    /// (a gap of less than their height) join with a space, a larger gap or
    /// a change of column starts a new paragraph.
    public var paragraphs: [String] {
        var result: [String] = []
        var current: [String] = []
        var previous: TextLine?
        for line in lines {
            if let previous {
                let gap = line.box.topLeft.y - previous.box.bottomLeft.y
                let size = max(line.box.height, previous.box.height)
                let aligned = abs(line.box.topLeft.x - previous.box.topLeft.x) < 3 * size
                if gap > size || gap < -size / 2 || !aligned {
                    result.append(current.joined(separator: " "))
                    current = []
                }
            }
            current.append(line.text)
            previous = line
        }
        if !current.isEmpty { result.append(current.joined(separator: " ")) }
        return result
    }

    // The JSON form kept in the session folder.

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func read(_ url: URL) throws -> PageText {
        try JSONDecoder().decode(PageText.self, from: Data(contentsOf: url))
    }
}

/// Text recognition, which comes from the platform (Vision on macOS).
public protocol TextRecognizer: Sendable {
    /// The text of `page`, with word boxes in its pixels. `languages` are
    /// BCP 47 tags, or nil for automatic detection.
    func recognize(_ page: RasterPage, languages: [String]?) throws -> PageText

    /// Prepares the recognizer, so that the first page does not wait for
    /// it (Vision prepares its model once per new executable, which took 28
    /// seconds on the development machine).
    func warmUp()
}

extension TextRecognizer {
    public func warmUp() {}
}

/// The text of a document, as the sidecar files hold it.
public enum TextSidecar {
    /// Plain text: the lines of each page, pages separated by a form feed
    /// (as `pdftotext` does).
    public static func plain(_ pages: [PageText?]) -> String {
        pages.map { $0?.plainText ?? "" }.joined(separator: "\n\u{0C}") + "\n"
    }

    /// Markdown: a comment marks each page, paragraphs are separated by a
    /// blank line. Characters that Markdown would read as markup at the
    /// start of a paragraph are escaped.
    public static func markdown(_ pages: [PageText?]) -> String {
        var out: [String] = []
        for (index, page) in pages.enumerated() {
            out.append("<!-- page \(index + 1) -->")
            for paragraph in page?.paragraphs ?? [] { out.append(escaped(paragraph)) }
        }
        return out.joined(separator: "\n\n") + "\n"
    }

    static func escaped(_ paragraph: String) -> String {
        var text = paragraph.replacingOccurrences(of: "\\", with: "\\\\")
        for marker in ["*", "_", "`", "[", "]", "<"] { text = text.replacingOccurrences(of: marker, with: "\\" + marker) }
        if let first = text.first, "#>-+|=".contains(first) { text = "\\" + text }
        if let match = text.firstMatch(of: /^(\d+)([.)])/) { text = String(match.1) + "\\" + text.dropFirst(match.1.count) }
        return text
    }
}
