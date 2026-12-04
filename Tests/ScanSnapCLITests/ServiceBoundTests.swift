// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
@testable import ScanSnapImaging

private struct StuckReader: MathReader {
    func read(_ crop: RasterPage, as kind: MathCropKind) async -> MathReading {
        await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
        return .text("never")
    }
}

private struct StuckOrientation: OrientationDetector {
    func uprightRotation(_ page: RasterPage) -> Int? {
        Thread.sleep(forTimeInterval: 30)
        return 90
    }
}

private let crop = RasterPage(kind: .gray, width: 4, height: 4, resolution: 300, pixels: [UInt8](repeating: 255, count: 16))

@Suite struct ServiceBounds {
    @Test func aModelThatStopsAnsweringIsAskedOnlyOnce() async {
        let reader = BoundedMathReader(base: StuckReader(), bound: ServiceBound("the system language model", seconds: 0.2))
        let start = Date()
        #expect(await reader.read(crop, as: .formula) == .failed("no answer from the system language model within 0 s"))
        #expect(await reader.read(crop, as: .line) == .failed("the system language model stopped answering earlier"))
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func orientationThatStopsAnsweringLeavesThePagesAsTheyAre() {
        let messages = Capture()
        let detector = BoundedOrientation(base: StuckOrientation(), bound: ServiceBound("orientation by text", seconds: 0.2),
                                          console: Console(level: .normal, sink: messages, isTerminal: false))
        let start = Date()
        #expect(detector.uprightRotation(crop) == nil)
        #expect(detector.uprightRotation(crop) == nil)
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(messages.snapshot == "scansnap: warning: no answer from orientation by text within 0 s; "
            + "pages are not turned upright by their text from here on\n")
    }
}
