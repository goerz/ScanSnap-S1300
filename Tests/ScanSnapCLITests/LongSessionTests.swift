// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Long and large sessions, measured and held to limits: seconds per page
// for each stage, the wait from the last sheet to the saved file, and the
// memory the process holds, which must not grow with the pages. They take
// about five minutes and 5 GB of disk, so they run only with
// SCANSNAP_LONG=1 (`SCANSNAP_LONG=1 swift test -c release --filter
// LongSessions`, plus the plugin path that `make test` passes), never in
// `make check`. The sessions are synthetic and go to the temporary
// directory, or to SCANSNAP_LONG_DIR.

import CoreGraphics
import CoreText
import Darwin
import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
import ScanSnapImaging
import ScanSnapMac

private let longEnabled = ProcessInfo.processInfo.environment["SCANSNAP_LONG"] == "1"

/// Writes session folders as a scan leaves them: a raw frame per side (the
/// sheet on the gray backing, slightly turned, with the dark rim of its
/// shadow), and `session.toml`. The sheets are letter size, with lines of
/// text set in Times and, for `color`, a logo, a red heading, and a
/// picture.
enum SyntheticSession {
    static func write(to folder: URL, sheets: Int, resolution: Int, color: Bool) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var records = ""
        for sheet in 1...sheets {
            for side in [Side.front, .back] {
                let page = frame(sheet: sheet, side: side, resolution: resolution, color: color)
                let name = SessionFolder.fileName(sheet: sheet, side: side)
                var data = Data(PPMHeader.text(width: page.width, height: page.height).utf8)
                data.append(contentsOf: page.pixels)
                try data.write(to: folder.appending(path: name))
                records += "\n[[session.page]]\nfile = \"\(name)\"\nbatch = 1\nsheet = \(sheet)\nside = \"\(side.rawValue)\"\n"
                    + "width = \(page.width)\nheight = \(page.height)\nresolution = \(resolution)\n"
            }
        }
        let header = "[session]\ncreated = \"2026-12-04T10:00:00Z\"\nresolution = \(resolution)\n\n"
            + "[[session.batch]]\nbatch = 1\nstarted = \"2026-12-04T10:00:05Z\"\nresolution = \(resolution)\npower = \"ac\"\n"
        try Data((header + records).utf8).write(to: folder.appending(path: "session.toml"))
    }

    private struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }

        mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    }

    private static let words = """
        the of and to in is that for it as was with be by on not he this are or his from at which but have an they you were
        her she there been one all we their has would when if so no what up out more about into than them can only other new
        some could these two may first then do any like my now over such our man me even most made after also did many before
        must through back years where much your way well down should because each just those people how too little state good
        account invoice statement balance payment period total amount service customer insurance policy coverage premium
        """.split(whereSeparator: \.isWhitespace).map(String.init)

    /// The sheet's face: RGBA, top row first. Fronts are full pages of
    /// text, backs half pages.
    private static func face(width: Int, height: Int, resolution: Int, seed: Int, front: Bool, color: Bool) -> [UInt8] {
        var random = Random(state: UInt64(seed))
        let space = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.93, green: 0.925, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let scale = Double(resolution) / 72
        // In points from the top left.
        func rect(_ x: Double, _ top: Double, _ w: Double, _ h: Double) -> CGRect {
            CGRect(x: x * scale, y: Double(height) - (top + h) * scale, width: w * scale, height: h * scale)
        }
        let pictureTop = front ? 420.0 : 300.0
        if color {
            context.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.75, alpha: 1))
            context.fill(rect(54, 50, 60, 40))
            context.setFillColor(CGColor(red: 0.85, green: 0.15, blue: 0.1, alpha: 1))
            context.fillEllipse(in: rect(90, 60, 40, 40))
            let colors = [CGColor(red: 0.9, green: 0.6, blue: 0.1, alpha: 1), CGColor(red: 0.2, green: 0.6, blue: 0.3, alpha: 1),
                          CGColor(red: 0.3, green: 0.2, blue: 0.7, alpha: 1)]
            let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 0.5, 1])!
            let picture = rect(380, pictureTop, 170, 120)
            context.saveGState()
            context.clip(to: picture)
            context.drawLinearGradient(gradient, start: CGPoint(x: picture.minX, y: picture.minY),
                                       end: CGPoint(x: picture.maxX, y: picture.maxY), options: [])
            context.restoreGState()
        }
        func line(_ text: String, x: Double, top: Double, size: Double, heading: Bool = false) {
            let font = CTFontCreateWithName((heading ? "Helvetica-Bold" : "Times-Roman") as CFString, size * scale, nil)
            let ink = heading && color ? CGColor(red: 0.7, green: 0.1, blue: 0.1, alpha: 1)
                : CGColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 1)
            let string = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
            ])
            context.textPosition = CGPoint(x: x * scale, y: Double(height) - (top + size) * scale)
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
        }
        let top = color ? 120.0 : 60.0
        line("Synthetic document \(seed) " + (front ? "front" : "back"), x: 72, top: top, size: 16, heading: true)
        var y = top + 36
        while y < (front ? 730 : 480) {
            let besidePicture = color && y > pictureTop - 10 && y < pictureTop + 130
            var text = ""
            while text.count < (besidePicture ? 38 : 78) {
                let word = words[random.below(words.count)]
                text += text.isEmpty ? word.capitalized : " " + word
            }
            line(text, x: 72, top: y, size: 11)
            y += random.below(9) == 0 ? 24 : 14
        }
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: data, count: width * height * 4))
    }

    /// The frame of one side: the scanner's width (2592 pixels at 300 dpi),
    /// from a little before the sheet to a little after it, with noise.
    static func frame(sheet: Int, side: Side, resolution: Int, color: Bool) -> RasterPage {
        let dpi = Double(resolution)
        let sheetWidth = Int(8.5 * dpi), sheetHeight = Int(11 * dpi)
        let front = side == .front
        let content = face(width: sheetWidth, height: sheetHeight, resolution: resolution, seed: 2 * sheet + (front ? 0 : 1),
                           front: front, color: color)
        let width = 2592 * resolution / 300
        let top = front ? 0.55 * dpi : 2
        let height = Int(top) + sheetHeight + Int(0.3 * dpi)
        let theta = (sheet % 2 == 0 ? 0.25 : -0.2) * .pi / 180
        let (sine, cosine) = (sin(theta), cos(theta))
        let center = (x: Double(width) / 2, y: top + Double(sheetHeight) / 2)
        let rim = 2 * dpi / 300
        var random = Random(state: UInt64(7 * sheet + 1))
        var pixels = [UInt8](repeating: 0, count: width * height * 3)
        pixels.withUnsafeMutableBufferPointer { out in
            content.withUnsafeBufferPointer { face in
                for y in 0..<height {
                    for x in 0..<width {
                        let dx = Double(x) + 0.5 - center.x, dy = Double(y) + 0.5 - center.y
                        let qx = cosine * dx + sine * dy + Double(sheetWidth) / 2
                        let qy = -sine * dx + cosine * dy + Double(sheetHeight) / 2
                        let outside = max(-qx, qx - Double(sheetWidth), -qy, qy - Double(sheetHeight))
                        let noise = Int(random.next() & 7) - 3
                        let i = (y * width + x) * 3
                        if outside > 0 {
                            let value = UInt8((outside > rim ? 180 : 110) + noise)
                            (out[i], out[i + 1], out[i + 2]) = (value, value, value)
                        } else {
                            let j = (min(sheetHeight - 1, Int(qy)) * sheetWidth + min(sheetWidth - 1, Int(qx))) * 4
                            for k in 0..<3 { out[i + k] = UInt8(max(0, min(255, Int(face[j + k]) + noise))) }
                        }
                    }
                }
            }
        }
        return RasterPage(kind: .rgb, width: width, height: height, resolution: resolution, pixels: pixels)
    }
}

/// The process's memory, sampled every 10 ms on a thread of its own: the
/// physical footprint (what Activity Monitor shows as memory) and the
/// resident size, with their peaks since the last `reset`.
final class MemorySampler: @unchecked Sendable {
    struct Sample { var footprint = 0, resident = 0 }

    private let lock = NSLock()
    private var peakSample = Sample()
    private var running = true

    static func now() -> Sample {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return Sample() }
        return Sample(footprint: Int(info.phys_footprint), resident: Int(info.resident_size))
    }

    init() {
        let thread = Thread { [self] in
            while lock.withLock({ running }) {
                let sample = Self.now()
                lock.withLock {
                    peakSample.footprint = max(peakSample.footprint, sample.footprint)
                    peakSample.resident = max(peakSample.resident, sample.resident)
                }
                usleep(10_000)
            }
        }
        thread.start()
    }

    /// The peaks since the last reset, which starts the next interval.
    func reset() -> Sample {
        let now = Self.now()
        return lock.withLock {
            defer { peakSample = now }
            return Sample(footprint: max(peakSample.footprint, now.footprint), resident: max(peakSample.resident, now.resident))
        }
    }

    func stop() { lock.withLock { running = false } }
}

/// One measured session, and the limits it must keep. The limits are
/// about twice what an M4 Max measured, for slower machines and for other
/// work running alongside.
struct LongCase: CustomTestStringConvertible, Sendable {
    let name: String
    let sheets: Int
    let resolution: Int
    let color: Bool
    let settings: [String]
    /// Sheets whose stages are timed one at a time.
    let timedSheets: Int
    /// Seconds per page of each stage.
    let secondsPerPage: [String: Double]
    /// Seconds from the last sheet to the saved file with its text.
    let wait: Double
    /// The process's peak footprint, in bytes.
    let footprint: Int

    var testDescription: String { name }

    static let color600 = LongCase(name: "10 sheets, 600 dpi, color", sheets: 10, resolution: 600, color: true,
                                   settings: ["image.mode=\"color\""], timedSheets: 4,
                                   secondsPerPage: ["geometry": 2.5, "tone": 2, "recognition": 0.5, "saving": 0.25],
                                   wait: 20, footprint: 4608 << 20)
    static let text300 = LongCase(name: "50 sheets, 300 dpi, automatic mode", sheets: 50, resolution: 300, color: false,
                                  settings: [], timedSheets: 10,
                                  secondsPerPage: ["geometry": 1, "tone": 1.5, "recognition": 0.5, "saving": 0.1],
                                  wait: 15, footprint: 2048 << 20)
}

@Suite(.enabled(if: longEnabled), .serialized) struct LongSessions {
    private static func mb(_ bytes: Int) -> String { String(format: "%.0f MB", Double(bytes) / 1_048_576) }

    private func settings(_ c: LongCase) throws -> Settings {
        let overrides = try (c.settings + ["name.follow=false", "name.extract=false"]).map { try Override.parseSet($0) }
        return try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: overrides).settings
    }

    private func root() throws -> URL {
        let base = ProcessInfo.processInfo.environment["SCANSNAP_LONG_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? FileManager.default.temporaryDirectory
        let url = base.appending(path: "scansnap-long-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func processor(_ settings: Settings) -> PageProcessor {
        PageProcessor(page: settings.page, calibration: .none, orientation: VisionOrientation(),
                      multifeedTolerance: settings.scan.multifeedTolerance, image: settings.image)
    }

    /// Seconds per page of each stage, the sheets one after the other on
    /// one thread: geometry (`prepareSheet`), tone (`finish`), recognition,
    /// and saving (the PDF, then its text layer).
    private func stages(_ c: LongCase, folder: URL, settings: Settings) throws -> [String: Double] {
        let processor = processor(settings)
        let recognizer = VisionTextRecognizer()
        recognizer.warmUp()
        let record = try SessionRecord.read(folder)
        let out = folder.appending(path: "stages")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        var seconds: [String: Double] = [:]
        func time<T>(_ stage: String, _ body: () throws -> T) rethrows -> T {
            let start = Date()
            defer { seconds[stage, default: 0] += Date().timeIntervalSince(start) }
            return try body()
        }
        var files: [(url: URL, resolution: Int)] = []
        var texts: [PageText?] = []
        for sheet in 1...c.timedSheets {
            let pages = record.pages.filter { $0.sheet == sheet }.sorted { $0.side == .front && $1.side == .back }
            let raws = try time("read") { try pages.map { try RasterPage.readPPM($0.file, resolution: $0.resolution) } }
            let prepared = time("geometry") { processor.prepareSheet(front: raws[0], back: raws[1]) }
            let sides = [prepared.front!, prepared.back!]
            for (index, side) in sides.enumerated() {
                let result = time("tone") { processor.finish(side, other: sides[1 - index].tones) }
                let url = out.appending(path: pages[index].file.lastPathComponent)
                try ProcessingQueue.writePPM(result.page, to: url)
                files.append((url, pages[index].resolution))
                texts.append(try time("recognition") { try recognizer.recognize(result.page, languages: nil) })
            }
        }
        let saver = Saver(settings: settings, encoder: ImageIOEncoder())
        let plan = OutputPlan(directory: out, stem: "stages", format: .pdf, pageCount: files.count, split: 0, counterDigits: 3)
        _ = try time("saving") { try saver.save(files, plan: plan, metadata: nil) }
        _ = try time("saving") { try saver.addText(texts, pages: files, plan: plan, metadata: nil) }
        return seconds.mapValues { $0 / Double(files.count) }
    }

    /// The session as a scan runs it: the sheets go to the processing
    /// queue with recognition, and after the last one, the pages are
    /// saved with their text. The scanner is taken to be slower than the
    /// processing, so the last sheet finds the queue empty: the wait after
    /// it is that sheet's processing and the save of the whole document.
    private func session(_ c: LongCase, folder: URL, settings: Settings, sampler: MemorySampler)
        async throws -> (wait: Double, early: MemorySampler.Sample, late: MemorySampler.Sample, pages: Int) {
        let console = Console(level: .quiet, sink: Capture())
        var finisher = Finisher(settings: settings, output: folder.appending(path: "document.pdf").path, formatIsFixed: false,
                                workingDirectory: folder, encoder: ImageIOEncoder())
        finisher.processor = processor(settings)
        finisher.recognition = ProcessingQueue.Recognition(recognizer: VisionTextRecognizer(), settings: settings.ocr)
        let record = try SessionRecord.read(folder)
        let queue = ProcessingQueue(processor: finisher.processor!, folder: folder, console: console,
                                    recognition: finisher.recognition)
        func submit(_ sheets: ClosedRange<Int>) {
            for sheet in sheets {
                queue.submit(sheet: sheet, pages: record.pages.filter { $0.sheet == sheet }.map { ($0.side, $0.file, $0.resolution) })
            }
        }
        func settle() async { _ = await queue.texts(for: await queue.processed(order: .normal)) }
        _ = sampler.reset()
        // The first few sheets set the level that the rest must keep.
        let early = 3
        submit(1...early)
        await settle()
        let earlyPeak = sampler.reset()
        submit((early + 1)...(c.sheets - 1))
        await settle()
        submit(c.sheets...c.sheets)
        let start = Date()
        let pages = try await ScanSnapCommand.processedPages(record, queue: queue, finisher: finisher, console: console)
        try await ScanSnapCommand.save(pages, folder: folder, typed: nil, scanDate: record.scanDate, finisher: finisher,
                                       console: console, stdout: Capture())
        let wait = Date().timeIntervalSince(start)
        return (wait, earlyPeak, sampler.reset(), pages.count)
    }

    @Test(arguments: [LongCase.color600, LongCase.text300])
    func stagesTimeAndMemory(_ c: LongCase) async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "2026-12-04-100000")
        try SyntheticSession.write(to: folder, sheets: c.sheets, resolution: c.resolution, color: c.color)
        let settings = try settings(c)
        let sampler = MemorySampler()
        defer { sampler.stop() }
        let perPage = try stages(c, folder: folder, settings: settings)
        let run = try await session(c, folder: folder, settings: settings, sampler: sampler)
        let output = try #require(FileManager.default.attributesOfItem(atPath: folder.appending(path: "document.pdf").path)[.size] as? Int)
        let names = ["read", "geometry", "tone", "recognition", "saving"]
        print("LONG \(c.name): " + names.map { String(format: "%@ %.3f", $0, perPage[$0] ?? 0) }.joined(separator: ", ")
            + " s/page; " + String(format: "wait after the last sheet %.1f s; ", run.wait)
            + "peak footprint \(Self.mb(run.early.footprint)) after 3 sheets, \(Self.mb(run.late.footprint)) to the end; "
            + "peak resident \(Self.mb(run.early.resident)), \(Self.mb(run.late.resident)); "
            + "\(run.pages) pages, \(Self.mb(output))")
        #expect(run.pages == 2 * c.sheets)
        for (stage, limit) in c.secondsPerPage {
            #expect(perPage[stage, default: .infinity] <= limit, "\(stage)")
        }
        #expect(run.wait <= c.wait)
        #expect(max(run.early.footprint, run.late.footprint) <= c.footprint)
        // No stage keeps the pages: the sheets after the first three take
        // no more memory than those did, give or take the allocator.
        #expect(run.late.footprint <= run.early.footprint + (256 << 20))
    }
}
