// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore

/// One step of a USB conversation, as recorded or as expected.
public enum USBStep: Equatable, Sendable, CustomStringConvertible {
    /// The host writes these bytes.
    case write([UInt8])
    /// The host reads and the device answers with these bytes.
    case read([UInt8])
    /// The host reads and the transfer fails.
    case readError(TransportError)
    /// The host writes and the transfer fails.
    case writeError(TransportError)

    public var description: String {
        switch self {
        case let .write(b): "> " + (b.count > 32 ? "\(b.count) bytes, md5 \(MD5.hex(b))" : hex(b))
        case let .read(b): "< " + (b.count > 32 ? "\(b.count) bytes, md5 \(MD5.hex(b))" : hex(b))
        case let .readError(e): "< error: \(e)"
        case let .writeError(e): "> error: \(e)"
        }
    }
}

/// A transport that replays a script and fails on the first difference, so
/// tests pin the exact command order and payloads without hardware.
public final class ScriptedTransport: USBTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [USBStep]
    private var position = 0
    /// Every step as it happened, including unexpected ones.
    public private(set) var log: [USBStep] = []
    /// The first mismatch, if any.
    public private(set) var failure: String?
    public private(set) var closed = false
    /// An exchange the host may repeat any number of times between the
    /// scripted steps (the status poll, whose count depends on timing). It
    /// is answered without consuming a step whenever it is not the next one.
    private let idle: (write: [UInt8], reply: [UInt8])?
    private var idleReply: [UInt8]?

    public init(_ steps: [USBStep], idle: (write: [UInt8], reply: [UInt8])? = nil) {
        self.steps = steps
        self.idle = idle
    }

    /// True when every step ran and nothing went wrong.
    public var isComplete: Bool {
        lock.withLock { failure == nil && position == steps.count }
    }

    public var remaining: ArraySlice<USBStep> {
        lock.withLock { steps[position...] }
    }

    private func fail(_ message: String) -> TransportError {
        if failure == nil { failure = message }
        return .failed("script: \(message)")
    }

    public func write(_ data: [UInt8], timeout: TimeInterval) throws(TransportError) {
        lock.lock()
        defer { lock.unlock() }
        let isNext = position < steps.count && steps[position] == .write(data)
        if let idle, data == idle.write, !isNext, idleReply == nil {
            idleReply = idle.reply
            return
        }
        guard position < steps.count else {
            log.append(.write(data))
            throw fail("unexpected write after the script ended: \(USBStep.write(data))")
        }
        switch steps[position] {
        case let .write(expected) where expected == data:
            position += 1
            log.append(.write(data))
        case let .writeError(error):
            position += 1
            log.append(.writeError(error))
            throw error
        case let step:
            log.append(.write(data))
            throw fail("step \(position): expected \(step), got \(USBStep.write(data))")
        }
    }

    public func read(length: Int, timeout: TimeInterval) throws(TransportError) -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        if let reply = idleReply {
            idleReply = nil
            return reply
        }
        guard position < steps.count else {
            throw fail("unexpected read after the script ended")
        }
        switch steps[position] {
        case let .read(reply):
            position += 1
            guard reply.count <= length else {
                throw fail("step \(position - 1): reply of \(reply.count) bytes for a read of \(length)")
            }
            log.append(.read(reply))
            return reply
        case let .readError(error):
            position += 1
            log.append(.readError(error))
            throw error
        case let step:
            throw fail("step \(position): expected \(step), got a read of \(length) bytes")
        }
    }

    public func close() {
        lock.withLock { closed = true }
    }
}

/// Wraps a transport and records every step, for building scripts from real
/// sessions.
public final class RecordingTransport: USBTransport, @unchecked Sendable {
    public let inner: any USBTransport
    private let lock = NSLock()
    private var steps: [USBStep] = []

    public init(_ inner: any USBTransport) {
        self.inner = inner
    }

    public var recorded: [USBStep] { lock.withLock { steps } }

    private func append(_ step: USBStep) { lock.withLock { steps.append(step) } }

    public func write(_ data: [UInt8], timeout: TimeInterval) throws(TransportError) {
        do {
            try inner.write(data, timeout: timeout)
            append(.write(data))
        } catch {
            append(.writeError(error))
            throw error
        }
    }

    public func read(length: Int, timeout: TimeInterval) throws(TransportError) -> [UInt8] {
        do {
            let reply = try inner.read(length: length, timeout: timeout)
            append(.read(reply))
            return reply
        } catch {
            append(.readError(error))
            throw error
        }
    }

    public func close() { inner.close() }
}
