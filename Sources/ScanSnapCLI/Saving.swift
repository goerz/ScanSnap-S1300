// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore

/// The end of a run: the pages processed, the files saved, the text added,
/// and the outcome turned into the exit status.
extension ScanSnapCommand {
    /// Reports how a session ended, saves its pages when it finished, and
    /// turns the outcome into the exit status.
    static func conclude(session: Session, outcome: SessionMachine.Outcome, finisher: Finisher,
                         console: Console, stdout: some TextSink) async throws {
        let writeErrors = session.closeFolder()
        for error in writeErrors { console.warning("could not write \(error)") }
        let files = session.pageFiles
        switch outcome {
        case let .finished(name):
            guard let folder = session.folder, !files.isEmpty else {
                throw ExitError(.error, "no pages scanned, nothing saved")
            }
            // A document without a page it should have is worse than none.
            // The session lists only the pages written whole, so
            // --reprocess saves those.
            guard writeErrors.isEmpty else {
                throw ExitError(.error, "a raw page could not be written, nothing saved. The pages written are in "
                    + "\(folder.url.path); to save them: \(reprocessCommand(folder.url))")
            }
            let record: SessionRecord
            do {
                record = try SessionRecord.read(folder.url)
            } catch {
                throw ExitError(.error, "\(error.message); the raw pages are in \(folder.url.path)")
            }
            // From here until the files are in place, Ctrl+C cancels the
            // save; SIGTERM and SIGHUP let it end.
            let cancel = session.saveCancel
            cancel.arm()
            defer { cancel.disarm() }
            let pages = try await processedPages(record, queue: session.processing, finisher: finisher, console: console)
            if cancel.isCancelled {
                throw failure(Saver.SaveError(message: "cancelled", kind: .cancelled), folder: folder.url)
            }
            var typed = name
            while true {
                do throws(Saver.SaveError) {
                    try await save(pages, folder: folder.url, typed: typed, scanDate: session.scanDate ?? record.scanDate,
                                   finisher: finisher, console: console, stdout: stdout, cancelled: cancel.check)
                    return
                } catch where error.kind != .source && error.kind != .cancelled && session.canAsk {
                    // Another name may work: ask again, with the pages safe in
                    // the session folder.
                    console.warning(error.message)
                    switch await session.ask(SessionMachine.savePrompt, fill: typed) {
                    case let .line(text):
                        let trimmed = text.trimmingCharacters(in: .whitespaces)
                        typed = trimmed.isEmpty ? name : trimmed
                        cancel.reset()
                    case .interrupt:
                        throw ExitError(.cancelled, "cancelled, nothing saved. " + rawPagesHint(folder.url, count: files.count))
                    case .endOfInput:
                        throw failure(error, folder: folder.url)
                    }
                } catch {
                    throw failure(error, folder: folder.url)
                }
            }
        case .cancelled:
            guard let folder = session.folder else {
                throw ExitError(.cancelled, "cancelled, nothing saved")
            }
            throw ExitError(.cancelled, "cancelled, nothing saved. " + rawPagesHint(folder.url, count: files.count))
        case let .failed(message):
            if let folder = session.folder {
                console.status("the \(files.count) raw pages read so far are in \(folder.url.path); "
                    + "to save them: \(reprocessCommand(folder.url))")
            }
            throw ExitError(.error, message)
        }
    }

    /// A save that cannot be retried here: exit 1, with the way back. A
    /// cancelled save exits 130.
    static func failure(_ error: Saver.SaveError, folder: URL) -> ExitError {
        let back = rawPagesHint(folder)
        guard error.kind == .cancelled else { return ExitError(.error, "\(error.message). " + back) }
        let left = error.leftovers.isEmpty ? "" : " (could not remove \(error.leftovers.map(\.path).joined(separator: ", ")))"
        return ExitError(.cancelled, "cancelled, nothing saved\(left). " + back)
    }

    /// The pages to save, in reading order, and where their text comes
    /// from.
    struct Pages: Sendable {
        var files: [(url: URL, resolution: Int)]
        var queue: ProcessingQueue?
        var entries: [ProcessingQueue.Entry] = []
        var count: Int { files.count }
    }

    /// The pages to save, in reading order: processed (waiting for the
    /// session's background queue, or processing them now for
    /// `--reprocess`), or as scanned when there is no processor.
    static func processedPages(_ record: SessionRecord, queue: ProcessingQueue?, finisher: Finisher,
                               console: Console) async throws -> Pages {
        guard let processor = finisher.processor else {
            return Pages(files: record.pages.map { (url: $0.file, resolution: $0.resolution) })
        }
        let queue = queue ?? {
            let queue = ProcessingQueue(processor: processor, folder: record.url, console: console,
                                        recognition: finisher.recognition)
            queue.submit(record)
            return queue
        }()
        let scan = finisher.settings.scan
        let entries = await queue.finish(order: scan.duplexOrder, blank: finisher.settings.page.blank, sides: scan.sides)
        guard !entries.isEmpty else {
            throw ExitError(.error, "every page is blank, nothing saved (--keep-blank keeps blank pages). "
                + "The raw pages are in \(record.url.path)")
        }
        return Pages(files: entries.map { (url: $0.file, resolution: $0.resolution) }, queue: queue, entries: entries)
    }

    /// Saves the pages, prints the files to stdout, adds the recognized
    /// text, removes the processed pages, and removes the session folder
    /// when `output.keep_raw` is "never". The files are saved before the
    /// text is waited for, and a failure to add it leaves them without.
    static func save(_ pages: Pages, folder: URL, typed: String?, scanDate: Date?, finisher: Finisher, console: Console,
                     stdout: some TextSink,
                     cancelled: @escaping @Sendable () -> Bool = { false }) async throws(Saver.SaveError) {
        let session = folder.lastPathComponent
        // Enter before the proposal was ready: it is worked out now and used.
        if let naming = finisher.naming {
            await naming.settle(queue: pages.queue)
            if let proposal = naming.proposal(pages: pages.count, scanDate: scanDate ?? Date()) {
                console.detail("name: \(proposal.form)")
                naming.record(proposal, in: folder)
            }
        }
        let saved = try finisher.save(pages.files, scanDate: scanDate ?? Date(), typed: typed, session: session,
                                      cancelled: cancelled)
        for file in saved.files { stdout.write(file.path + "\n") }
        SessionRecord.appendSaved(saved.files, to: folder)
        let files = saved.files.count == 1 ? "" : " in \(saved.files.count) files"
        console.status("saved \(pages.count) page\(pages.count == 1 ? "" : "s")\(files)")
        // The session folder stays where a warning says how to finish the
        // files from it.
        var complete = true
        if finisher.recognition != nil, let queue = pages.queue {
            let started = Date()
            // Ctrl+C while the text is pending keeps the saved files as they
            // are, without the text layer, and says how to add it.
            let lock = NSLock()
            let sidecar = finisher.settings.ocr.sidecar == .off ? nil : finisher.settings.ocr.sidecar.rawValue
            let interrupt = TextInterrupt(files: saved.files, lock: lock, console: console, sidecar: sidecar)
            interrupt.install()
            defer { interrupt.remove() }
            // Ctrl+C as the last file was placed: the text is not waited for.
            if cancelled() { interrupt.stop() }
            let texts = await queue.texts(for: pages.entries)
            let found = texts.compactMap { $0 }.filter { !$0.isEmpty }.count
            var added = false
            complete = !queue.isTextMissing
            do throws(Saver.SaveError) {
                let result = try finisher.addText(texts, pages: pages.files, to: saved, session: session, lock: lock)
                added = true
                if !result.failedSidecars.isEmpty { complete = false }
                if saved.plan.format == .pdf {
                    console.detail("text layer on \(found) of \(pages.count) page\(pages.count == 1 ? "" : "s")"
                        + String(format: ", %.1f s after the save", Date().timeIntervalSince(started)))
                }
                for sidecar in result.sidecars { console.status("text in \(sidecar.path)") }
                for failed in result.failedSidecars {
                    let stem = failed.url.deletingPathExtension()
                    let file = saved.files.first { $0.deletingPathExtension() == stem } ?? saved.files[0]
                    console.warning("\(failed.error.message)"
                        + (saved.plan.format == .pdf ? "; \(file.lastPathComponent) has its text layer" : "")
                        + ". To write \(failed.url.lastPathComponent): "
                        + reprocessCommand(file, "--set output.overwrite=true"))
                }
            } catch {
                complete = false
                let add = saved.files.map { reprocessCommand($0, "--set output.overwrite=true") }
                console.warning("\(error.message); the files have no text layer. To add it: " + add.joined(separator: "; "))
            }
            if added, found > 0, finisher.settings.ocr.refine == .math,
               saved.plan.format == .pdf || finisher.settings.ocr.sidecar != .off {
                interrupt.remove()
                await Self.refineMath(texts, pages: pages, saved: saved, folder: folder, finisher: finisher, console: console)
            }
        }
        // Opened once the text layer is in, so that the viewer does not
        // show a file about to be replaced.
        if finisher.settings.output.open, let opener = finisher.opener {
            for file in opener(saved.files) { console.warning("cannot open \(file.path)") }
        }
        ProcessingQueue.removeProcessed(in: folder)
        MathRefinement.removeGrayPages(in: folder)
        if finisher.settings.output.keepRaw == .never {
            if complete {
                try? FileManager.default.removeItem(at: folder)
            } else {
                console.status("the session folder stays for the text: \(folder.path)")
            }
        }
    }

    /// `ocr.refine = "math"` on saved files that have Vision's text layer:
    /// the refined layer replaces it in one step at the end, and Ctrl+C
    /// before that keeps the files as they are.
    static func refineMath(_ texts: [PageText?], pages: Pages, saved: Finisher.Saved, folder: URL, finisher: Finisher,
                           console: Console) async {
        if let reason = finisher.mathUnavailable {
            console.status("math not refined: \(reason); the text layer is Vision's")
            return
        }
        guard let refinement = finisher.mathRefinement else { return }
        let session = folder.lastPathComponent
        let lock = NSLock()
        let interrupt = TextInterrupt(files: saved.files, lock: lock, console: console, refining: true)
        interrupt.install()
        defer { interrupt.remove() }
        let started = Date()
        let outcome = await refinement.refine(texts, keys: pages.entries.map { $0.file.deletingPathExtension().lastPathComponent },
                                              resolutions: pages.entries.map(\.resolution), folder: folder, console: console)
        let regions = outcome.read + outcome.reused
        guard regions > 0 else {
            console.status("math: no formulas found")
            return
        }
        if outcome.written > 0 {
            do throws(Saver.SaveError) {
                _ = try finisher.addText(outcome.texts, pages: pages.files, to: saved, session: session, lock: lock)
            } catch {
                console.warning("\(error.message); the text layer stays as Vision read it")
                return
            }
        }
        console.status("math: \(outcome.written) of \(regions) region\(regions == 1 ? "" : "s") refined"
            + (outcome.reused > 0 ? " (\(outcome.reused) from the session's record)" : "")
            + String(format: ", %.0f s", Date().timeIntervalSince(started)))
    }

    /// Handles Ctrl+C (and SIGTERM, SIGHUP) while the text of saved files
    /// is pending: removes the files being written, leaves the saved ones
    /// and the session folder alone, and exits as cancelled. It takes the
    /// save's lock, so no file is replaced after it has spoken.
    final class TextInterrupt: @unchecked Sendable {
        let files: [URL]
        let lock: NSLock
        let console: Console
        /// The files have Vision's text layer, and `ocr.refine` is at work.
        let refining: Bool
        /// The extension of the text sidecars, when there are any.
        let sidecar: String?
        private let signals = SignalHandlers()

        init(files: [URL], lock: NSLock, console: Console, refining: Bool = false, sidecar: String? = nil) {
            self.files = files
            self.lock = lock
            self.console = console
            self.refining = refining
            self.sidecar = sidecar
        }

        func install() { signals.install { [self] _ in stop() } }

        func remove() { signals.remove() }

        /// The message, also for tests.
        var message: String {
            let names = files.map(\.path).joined(separator: ", ")
            if refining {
                let again = files.map {
                    ScanSnapCommand.reprocessCommand($0, "--set ocr.refine=math --set output.overwrite=true")
                }
                return "cancelled: \(names) keep\(files.count == 1 ? "s" : "") Vision's text layer; the regions read so far are "
                    + "kept in the session, to go on: " + again.joined(separator: "; ")
            }
            let add = files.map { ScanSnapCommand.reprocessCommand($0, "--set output.overwrite=true") }
            return "cancelled: \(names) \(files.count == 1 ? "is" : "are") saved without the text layer; to add it: "
                + add.joined(separator: "; ")
        }

        /// Removes the temporary files of the text pass and exits 130; the
        /// lock keeps the pass from moving files meanwhile.
        func stop() {
            lock.lock()
            for file in files {
                try? FileManager.default.removeItem(at: Saver.temporary(for: file))
                if let sidecar {
                    try? FileManager.default.removeItem(
                        at: Saver.temporary(for: file.deletingPathExtension().appendingPathExtension(sidecar)))
                }
            }
            console.warning(message)
            Foundation.exit(ExitStatus.cancelled.rawValue)
        }
    }
}
