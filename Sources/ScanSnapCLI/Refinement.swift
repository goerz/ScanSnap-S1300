// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore
import ScanSnapImaging

/// `ocr.refine = "math"` over the pages of a saved document
/// (Docs/configuration.md, `ocr.refine`). The session folder's `math/` folder
/// holds the gray page of each page with text while the session is processed,
/// and a record of every region read, per page, which a repeated refinement
/// on the same system reuses.
struct MathRefinement: Sendable {
    static let folderName = "math"

    static func grayURL(_ directory: URL, key: String) -> URL { directory.appending(path: key + ".pgm") }
    static func recordURL(_ directory: URL, key: String) -> URL { directory.appending(path: key + ".json") }

    /// The record of one page.
    struct Record: Codable, Equatable {
        /// The system that read the regions: Apple updates the model with
        /// macOS.
        var system: String
        var regions: [MathRefiner.Region]
    }

    static var system: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    let reader: any MathReader
    let isWord: @Sendable (String) -> Bool
    var system: String = Self.system

    struct Outcome {
        var texts: [PageText?]
        /// Regions read by the model now, and reused from the record.
        var read = 0
        var reused = 0
        /// Regions whose reading went into the text.
        var written = 0
    }

    /// The refined text of each page. `keys` names each page's files in
    /// the session folder; pages without text, or without their gray page,
    /// keep their text.
    func refine(_ texts: [PageText?], keys: [String], resolutions: [Int], folder: URL, console: Console) async -> Outcome {
        let directory = folder.appending(path: Self.folderName)
        var outcome = Outcome(texts: texts)
        for (index, text) in texts.enumerated() {
            guard let text, !text.isEmpty else { continue }
            let key = keys[index]
            guard let gray = try? RasterPage.readPPM(Self.grayURL(directory, key: key), resolution: resolutions[index]),
                  gray.width == text.width, gray.height == text.height else {
                console.detail("page \(index + 1): no gray page for math, the text stays as Vision read it")
                continue
            }
            let recordURL = Self.recordURL(directory, key: key)
            let earlier = (try? Data(contentsOf: recordURL)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
            let known = earlier?.system == system ? earlier!.regions : []
            var regions: [MathRefiner.Region] = []
            let (refined, _) = await MathRefiner.refine(
                text, gray: gray, page: index + 1, reader: reader, isWord: isWord, known: known,
                progress: { n, count in console.progress("refining math: page \(index + 1), \(n) of \(count)") },
                record: { region in
                    regions.append(region)
                    if known.contains(where: { $0.box == region.box && $0.kind == region.kind }) {
                        outcome.reused += 1
                    } else {
                        outcome.read += 1
                    }
                    if region.written != nil { outcome.written += 1 }
                    // Written after each region, so that an interrupted
                    // refinement keeps what it read, along with the
                    // earlier record's regions not reached yet.
                    let rest = known.filter { k in !regions.contains { $0.box == k.box && $0.kind == k.kind } }
                    Self.write(Record(system: system, regions: regions + rest), to: recordURL)
                })
            console.endProgress()
            Self.write(Record(system: system, regions: regions), to: recordURL)
            outcome.texts[index] = refined
        }
        return outcome
    }

    static func write(_ record: Record, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(record) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// The gray pages go with the processed ones once the document is
    /// saved; the records stay.
    static func removeGrayPages(in folder: URL) {
        let directory = folder.appending(path: folderName)
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension == "pgm" { try? FileManager.default.removeItem(at: file) }
    }
}
