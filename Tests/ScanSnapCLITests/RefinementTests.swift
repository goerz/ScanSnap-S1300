// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
@testable import ScanSnapImaging

/// A reader that answers the same for every crop and counts its readings.
private final class CountingReader: MathReader, @unchecked Sendable {
    let answer: String
    private let lock = NSLock()
    private var count = 0
    init(_ answer: String) { self.answer = answer }
    var readings: Int { lock.withLock { count } }
    func read(_ crop: RasterPage, as kind: MathCropKind) async -> MathReading {
        lock.withLock { count += 1 }
        return .text(answer)
    }
}

@Suite struct MathRefinementOfASession {
    /// A session folder with one page: three dark letters Vision read as
    /// "No", and the gray page kept for math.
    private func session() throws -> (folder: URL, text: PageText) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "scansnap-math-\(UUID().uuidString)")
        let w = 300, h = 120
        var pixels = [UInt8](repeating: 250, count: w * h)
        for (x, y, bw, bh) in [(40, 40, 20, 30), (65, 50, 16, 20), (86, 40, 20, 30)] {
            for yy in y..<(y + bh) { for xx in x..<(x + bw) { pixels[yy * w + xx] = 20 } }
        }
        let gray = RasterPage(kind: .gray, width: w, height: h, resolution: 300, pixels: pixels)
        let directory = folder.appending(path: MathRefinement.folderName)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try ProcessingQueue.writePPM(gray, to: MathRefinement.grayURL(directory, key: "0001-front"))
        let word = TextWord(text: "No", box: TextQuad(x: 40, y: 38, width: 66, height: 34))
        let text = PageText(width: w, height: h, resolution: 300, source: "test",
                            lines: [TextLine(text: "No", confidence: 1, box: word.box, words: [word])])
        return (folder, text)
    }

    @Test func formulasAreRecordedAndNotReadAgain() async throws {
        let (folder, text) = try session()
        defer { try? FileManager.default.removeItem(at: folder) }
        let console = Console(level: .quiet, sink: Capture())
        let reader = CountingReader(#"\alpha \hat{\beta} \gamma"#)
        let refinement = MathRefinement(reader: reader, isWord: { _ in false }, system: "macOS 1.0.0")
        let first = await refinement.refine([text, nil], keys: ["0001-front", "0001-back"], resolutions: [300, 300],
                                            folder: folder, console: console)
        #expect(first.read == 1 && first.reused == 0 && first.written == 1)
        #expect(first.texts[0]?.plainText == "αβ̂γ" && first.texts[1] == nil)
        let url = MathRefinement.recordURL(folder.appending(path: MathRefinement.folderName), key: "0001-front")
        let record = try JSONDecoder().decode(MathRefinement.Record.self, from: Data(contentsOf: url))
        #expect(record.system == "macOS 1.0.0" && record.regions.count == 1)
        #expect(record.regions[0].vision == "No" && record.regions[0].written == "αβ̂γ" && record.regions[0].reason == "accepted")

        // Repeated on the same system: the record answers.
        let again = await refinement.refine([text], keys: ["0001-front"], resolutions: [300], folder: folder, console: console)
        #expect(again.read == 0 && again.reused == 1 && reader.readings == 1)
        #expect(again.texts[0]?.plainText == "αβ̂γ")

        // On another system, the model reads again.
        let newer = MathRefinement(reader: reader, isWord: { _ in false }, system: "macOS 2.0.0")
        let third = await newer.refine([text], keys: ["0001-front"], resolutions: [300], folder: folder, console: console)
        #expect(third.read == 1 && reader.readings == 2)

        MathRefinement.removeGrayPages(in: folder)
        #expect(!FileManager.default.fileExists(atPath: MathRefinement.grayURL(folder.appending(path: "math"), key: "0001-front").path))
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func withoutTheGrayPageTheTextStays() async throws {
        let (folder, text) = try session()
        defer { try? FileManager.default.removeItem(at: folder) }
        let reader = CountingReader("x")
        let outcome = await MathRefinement(reader: reader, isWord: { _ in false })
            .refine([text], keys: ["0002-front"], resolutions: [300], folder: folder, console: Console(level: .quiet, sink: Capture()))
        #expect(outcome.texts[0] == text && reader.readings == 0)
    }

    @Test func theKeyIsOffByDefault() throws {
        #expect(try settings([]).settings.ocr.refine == .off)
        #expect(try settings(["--set", "ocr.refine=math"]).settings.ocr.refine == .math)
    }

    @Test func progressReplacesItselfOnATerminal() {
        let out = Capture()
        let console = Console(level: .normal, sink: out, isTerminal: true)
        console.progress("refining math: page 1, 1 of 2")
        console.progress("refining math: page 1, 2 of 2")
        console.status("math: 2 of 2 regions refined")
        #expect(out.text == "\r\u{1b}[Kscansnap: refining math: page 1, 1 of 2\r\u{1b}[Kscansnap: refining math: page 1, 2 of 2"
            + "\r\u{1b}[Kscansnap: math: 2 of 2 regions refined\n")
        let log = Capture()
        Console(level: .normal, sink: log, isTerminal: false).progress("refining math: page 1, 1 of 2")
        #expect(log.text.isEmpty)
    }

    @Test func ctrlCDuringRefinementKeepsVisionsLayer() {
        let interrupt = ScanSnapCommand.TextInterrupt(files: [URL(filePath: "/tmp/my scan.pdf")], lock: NSLock(),
                                                      console: Console(level: .quiet, sink: Capture()), refining: true)
        #expect(interrupt.message == "cancelled: /tmp/my scan.pdf keeps Vision's text layer; the regions read so far are kept "
            + "in the session, to go on: scansnap --reprocess '/tmp/my scan.pdf' --set ocr.refine=math --set output.overwrite=true")
    }
}
