// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// ocr.refine on pages without mathematics: letters, bills, ads. The pages
// are personal documents, read from the kept session folders that
// SCANSNAP_FIXTURES names; nothing of them is printed but the shape of
// what would be written (letters as a or A, digits as 9).

import CryptoKit
import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
@testable import ScanSnapImaging
import ScanSnapMac

// Empty, as `make test` passes it when FIXTURES is not set, means unset.
private let fixtures = ProcessInfo.processInfo.environment["SCANSNAP_FIXTURES"].flatMap { $0.isEmpty ? nil : $0 }

/// The session of the math scan, which is the repository's fixture.
private let mathSession = "2026-12-03-211530"

/// The shape of a text: Latin letters as a or A, digits as 9, the rest as
/// it is.
func shape(_ text: String) -> String {
    String(text.map { c -> Character in
        if c.isASCII, c.isLetter { return c.isUppercase ? "A" : "a" }
        if c.isASCII, c.isNumber { return "9" }
        if c.isLetter, c.unicodeScalars.first!.value < 0x250 { return c.isUppercase ? "A" : "a" }
        return c
    })
}

@Suite(.enabled(if: MathFixture.modelTests && fixtures != nil), .serialized) struct MathOnOrdinaryPages {
    /// Black-and-white pages for Vision and the gray ones for the model, as
    /// in a session with `--mono`.
    @Test func ordinaryTextIsNotRewritten() async throws {
        try #require(FoundationModelsMathReader.unavailability == nil)
        let resolved = try settings(["--mono"]).settings
        let processor = PageProcessor(page: resolved.page, calibration: .none, orientation: VisionOrientation(), image: resolved.image)
        let words = WordList()
        let root = URL(filePath: fixtures!)
        var pages = 0, read = 0, written: [String] = [], lost: [String] = []
        let started = Date()
        for name in try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() where name != mathSession {
            guard let record = try? SessionRecord.read(root.appending(path: name)) else { continue }
            for sheet in Set(record.pages.map(\.sheet)).sorted() {
                let sides = record.pages.filter { $0.sheet == sheet }
                func raw(_ side: Side) -> RasterPage? {
                    sides.first { $0.side == side }.flatMap { try? RasterPage.readPPM($0.file, resolution: $0.resolution) }
                }
                let prepared = processor.prepareSheet(front: raw(.front), back: raw(.back))
                for (side, page) in [(Side.front, prepared.front), (.back, prepared.back)] {
                    guard let page else { continue }
                    let other = side == .front ? prepared.back?.tones : prepared.front?.tones
                    let result = processor.finish(page, other: other)
                    guard !result.blank else { continue }
                    pages += 1
                    let vision = try VisionTextRecognizer().recognize(result.page, languages: nil)
                    let gray = result.tones.kind == .rgb ? result.tones.toGray() : result.tones
                    let (refined, regions) = await MathRefiner.refine(vision, gray: gray, page: pages, reader: CachingMathReader(FoundationModelsMathReader()),
                                                                isWord: words.contains)
                    read += regions.count
                    for word in lostWords(vision: vision, refined: refined, regions: regions) {
                        lost.append("\(name) sheet \(sheet) \(side.rawValue): \(shape(word))")
                    }
                    for region in regions where region.written != nil {
                        written.append("\(name) sheet \(sheet) \(side.rawValue), \(region.kind): "
                            + "\(shape(region.vision)) => \(shape(region.written!))")
                    }
                }
            }
        }
        print(String(format: "math on ordinary pages: %d pages, %d regions read, %d written, %.0f s",
                     pages, read, written.count, Date().timeIntervalSince(started)))
        for line in written { print("math written " + line) }
        for line in lost { print("math lost " + line) }
        #expect(written.count <= 5)
        #expect(lost.isEmpty)
    }
}

/// Vision's words that are not in the refined text, though no written
/// region covers them: a word goes only where a reading replaces it.
func lostWords(vision: PageText, refined: PageText, regions: [MathRefiner.Region]) -> [String] {
    var left: [String: Int] = [:]
    for word in refined.lines.flatMap(\.words) { left[word.text, default: 0] += 1 }
    var lost: [String] = []
    for word in vision.lines.flatMap(\.words) {
        let x = (word.box.topLeft.x + word.box.bottomRight.x) / 2, y = (word.box.topLeft.y + word.box.bottomRight.y) / 2
        let covered = regions.contains { region in
            region.written != nil && Double(region.box.x0) <= x && x <= Double(region.box.x1)
                && Double(region.box.y0) <= y && y <= Double(region.box.y1)
        }
        if covered { continue }
        if let n = left[word.text], n > 0 { left[word.text] = n - 1 } else { lost.append(word.text) }
    }
    return lost
}

/// The model's answers kept by crop, in the folder SCANSNAP_MATH_CACHE
/// names (outside the repository), so that a change to the checks can be
/// measured again without the model. Without it, the model reads.
struct CachingMathReader: MathReader {
    let reader: any MathReader
    let folder: URL?

    init(_ reader: any MathReader) {
        self.reader = reader
        folder = ProcessInfo.processInfo.environment["SCANSNAP_MATH_CACHE"].map { URL(filePath: $0) }
    }

    func read(_ crop: RasterPage, as kind: MathCropKind) async -> MathReading {
        guard let folder else { return await reader.read(crop, as: kind) }
        let digest = SHA256.hash(data: Data(crop.pixels) + Data("\(crop.width)x\(crop.height) \(kind)".utf8))
        let url = folder.appending(path: digest.map { String(format: "%02x", $0) }.joined() + ".txt")
        if let cached = try? String(contentsOf: url, encoding: .utf8) {
            if cached.hasPrefix("T:") { return .text(String(cached.dropFirst(2))) }
            if cached.hasPrefix("R:") { return .retry(String(cached.dropFirst(2))) }
            return .failed(String(cached.dropFirst(2)))
        }
        let reading = await reader.read(crop, as: kind)
        let stored = switch reading {
        case let .text(t): "T:" + t
        case let .retry(t): "R:" + t
        case let .failed(t): "F:" + t
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? stored.write(to: url, atomically: true, encoding: .utf8)
        return reading
    }
}
