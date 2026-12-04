// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// Bounds a wait on work that may never end, such as a request to Vision
/// or to the system language model that the system service stops
/// answering. The caller gets the result or, once the time is up, nil,
/// whether or not the work ever returns: work that overruns is left to
/// finish on its own (cancelled, where it can be), and its result is
/// dropped. A task group would not do, since it waits for all its tasks.
public enum Deadline {
    /// `work` on a thread of its own, waited for at most `seconds`.
    public static func blocking<T: Sendable>(seconds: Double,
                                             _ work: @escaping @Sendable () throws -> T) -> Result<T, any Error>? {
        let box = Box<Result<T, any Error>>()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.value = Result { try work() }
            done.signal()
        }
        // Vision's recognizers want more than a secondary thread's default.
        thread.stackSize = 8 << 20
        thread.start()
        guard done.wait(timeout: .now() + seconds) == .success else { return nil }
        return box.value
    }

    /// `work` as a task, awaited for at most `seconds`; on time-out the
    /// task is cancelled.
    public static func run<T: Sendable>(seconds: Double,
                                        _ work: @escaping @Sendable () async -> T) async -> T? {
        let once = Once<T?>()
        return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            once.set(continuation)
            let worker = Task { once.resume(await work()) }
            once.whenResumed(Task {
                try? await Task.sleep(for: .seconds(seconds))
                if once.resume(nil) { worker.cancel() }
            })
        }
    }

    private final class Box<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value?
        var value: Value? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// Resumes a continuation once, with whichever value comes first.
    private final class Once<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value, Never>?
        private var resumed = false
        private var timer: Task<Void, Never>?

        func set(_ continuation: CheckedContinuation<Value, Never>) {
            lock.withLock { self.continuation = continuation }
        }

        /// The timer, cancelled once the work has answered.
        func whenResumed(_ timer: Task<Void, Never>) {
            let done = lock.withLock {
                self.timer = timer
                return resumed
            }
            if done { timer.cancel() }
        }

        /// Whether this call resumed it.
        @discardableResult
        func resume(_ value: Value) -> Bool {
            let (continuation, timer): (CheckedContinuation<Value, Never>?, Task<Void, Never>?) = lock.withLock {
                guard !resumed else { return (nil, nil) }
                resumed = true
                defer { self.continuation = nil }
                return (self.continuation, self.timer)
            }
            guard let continuation else { return false }
            continuation.resume(returning: value)
            timer?.cancel()
            return true
        }
    }
}
