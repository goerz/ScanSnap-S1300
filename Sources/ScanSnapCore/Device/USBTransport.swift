// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The two bulk pipes of the scanner (OUT `0x02`, IN `0x81`). Every call is
/// synchronous and runs on the thread that owns the device; nothing else may
/// touch it.
public protocol USBTransport: AnyObject {
    /// Writes all of `data` in one bulk-OUT transfer.
    func write(_ data: [UInt8], timeout: TimeInterval) throws(TransportError)
    /// Reads one bulk-IN transfer of at most `length` bytes and returns what
    /// arrived, which may be shorter.
    func read(length: Int, timeout: TimeInterval) throws(TransportError) -> [UInt8]
    /// Releases the device. Safe to call more than once.
    func close()
}

public enum TransportError: Error, Equatable, Sendable, CustomStringConvertible {
    case timeout
    /// The device left the bus: the chute closed or the cable came out.
    case disconnected
    case stalled
    /// A short write or another failure, with the IOReturn code if any.
    case failed(String)

    public var description: String {
        switch self {
        case .timeout: "the scanner did not answer in time"
        case .disconnected: "the scanner disconnected"
        case .stalled: "the USB endpoint stalled"
        case let .failed(why): why
        }
    }
}

/// A protocol error: the scanner answered, but not as expected.
public struct ProtocolError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Bytes as `1b 33`, for messages.
public func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
}
