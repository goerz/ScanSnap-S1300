// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore

@Suite struct Deadlines {
    @Test func workInTimeGivesItsResult() async throws {
        let blocking = Deadline.blocking(seconds: 5) { 42 }
        #expect(try blocking?.get() == 42)
        struct Failure: Error {}
        let failing = Deadline.blocking(seconds: 5) { () throws -> Int in throw Failure() }
        #expect(throws: Failure.self) { try failing?.get() }
        #expect(await Deadline.run(seconds: 5) { () async -> Int in 7 } == 7)
    }

    /// Work that never returns, and ignores cancellation: the wait ends on
    /// time all the same.
    @Test func workThatNeverEndsIsGivenUpOnTime() async {
        let start = Date()
        let blocking: Result<Int, any Error>? = Deadline.blocking(seconds: 0.2) {
            Thread.sleep(forTimeInterval: 30)
            return 1
        }
        #expect(blocking == nil)
        let stuck: Int? = await Deadline.run(seconds: 0.2) { () async -> Int in
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
            return 1
        }
        #expect(stuck == nil)
        #expect(Date().timeIntervalSince(start) < 5)
    }
}
