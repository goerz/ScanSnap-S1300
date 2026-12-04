// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore
import ScanSnapImaging

/// A limit on each wait for one system service (Vision, the system
/// language model), shared by every call in a run. A call that overruns
/// is given up, and since a service that stopped answering once is not
/// likely to answer the next call either, the calls after it are not
/// made: they return at once.
final class ServiceBound: @unchecked Sendable {
    /// What the service is, for messages: "text recognition".
    let name: String
    let seconds: Double
    private let lock = NSLock()
    private var stopped = false

    /// The limits of this tool, per call.
    static let recognitionSeconds = 60.0
    static let orientationSeconds = 30.0
    static let mathSeconds = 30.0

    init(_ name: String, seconds: Double) {
        self.name = name
        self.seconds = seconds
    }

    enum Outcome<Value> {
        case done(Value)
        /// This call overran.
        case timedOut
        /// An earlier call overran, so this one was not made.
        case skipped
    }

    /// Whether a call overran in this run.
    var hasStopped: Bool { lock.withLock { stopped } }

    /// "no answer from text recognition within 60 s"
    var timedOutMessage: String { String(format: "no answer from %@ within %.0f s", name, seconds) }

    func blocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) -> Outcome<Result<T, any Error>> {
        guard !hasStopped else { return .skipped }
        guard let result = Deadline.blocking(seconds: seconds, work) else {
            lock.withLock { stopped = true }
            return .timedOut
        }
        return .done(result)
    }

    func run<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> Outcome<T> {
        guard !hasStopped else { return .skipped }
        guard let result = await Deadline.run(seconds: seconds, work) else {
            lock.withLock { stopped = true }
            return .timedOut
        }
        return .done(result)
    }
}

/// Vision's orientation request within its limit; no answer counts as no
/// clear majority, so the page stays as it is. The first time-out is
/// reported.
struct BoundedOrientation: OrientationDetector {
    let base: any OrientationDetector
    let bound: ServiceBound
    let console: Console

    func uprightRotation(_ page: RasterPage) -> Int? {
        switch bound.blocking({ [base] in base.uprightRotation(page) }) {
        case let .done(result): return (try? result.get()) ?? nil
        case .timedOut:
            console.warning("\(bound.timedOutMessage); pages are not turned upright by their text from here on")
            return nil
        case .skipped: return nil
        }
    }
}

/// The system language model's reading of a formula within its limit;
/// no answer keeps Vision's text for that region.
struct BoundedMathReader: MathReader {
    let base: any MathReader
    let bound: ServiceBound

    func read(_ crop: RasterPage, as kind: MathCropKind) async -> MathReading {
        switch await bound.run({ [base] in await base.read(crop, as: kind) }) {
        case let .done(reading): reading
        case .timedOut: .failed(bound.timedOutMessage)
        case .skipped: .failed("\(bound.name) stopped answering earlier")
        }
    }
}
