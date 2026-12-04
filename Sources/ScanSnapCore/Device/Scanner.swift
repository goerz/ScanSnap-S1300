// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The command bytes, the firmware upload sequence, and the meaning of the
// status bits follow the epjitsu backend of SANE (m. allan noah and
// contributors).

import Foundation

/// What went wrong while talking to the scanner.
public enum DeviceError: Error, Equatable, Sendable, CustomStringConvertible {
    case transport(TransportError)
    /// The scanner answered, but not as the protocol says.
    case unexpectedReply(command: String, reply: [UInt8])
    /// The scanner did not answer the status poll after a failed sheet:
    /// the session cannot go on with it.
    case unresponsive(after: String)
    case firmware(String)

    public var description: String {
        switch self {
        case let .transport(e): e.description
        case let .unexpectedReply(command, reply):
            "unexpected reply to \(command): " + (reply.isEmpty ? "nothing" : hex(reply))
        case let .firmware(why): why
        case let .unresponsive(after): "the scanner stopped answering (\(after))"
        }
    }

    public var isDisconnect: Bool { self == .transport(.disconnected) }

    public var isUnresponsive: Bool {
        if case .unresponsive = self { true } else { false }
    }
}

/// The answer to `1b 03`: firmware and power state.
public struct DeviceStatus: Equatable, Sendable {
    public let bytes: [UInt8]
    public init(bytes: [UInt8]) { self.bytes = bytes }

    public var firmwareLoaded: Bool { bytes[0] & 0x10 != 0 }
    /// Bit 0 set means USB bus power, clear means the AC adapter. It selects
    /// the half of the settings table.
    public var usbPower: Bool { bytes[0] & 0x01 != 0 }
}

/// The answer to `1b 33`: the five sensors.
public struct HardwareStatus: Equatable, Sendable {
    public let bytes: [UInt8]
    public init(bytes: [UInt8]) { self.bytes = bytes }

    /// A sheet is pulled in past the top sensor.
    public var topEdge: Bool { bytes[0] & 0x80 != 0 }
    public var paperInHopper: Bool { bytes[0] & 0x40 == 0 }
    public var coverOpen: Bool { bytes[0] & 0x20 != 0 }
    public var asleep: Bool { bytes[1] & 0x80 != 0 }
    public var buttonPressed: Bool { bytes[1] & 0x01 != 0 }

    public var summary: String {
        "top-edge=\(topEdge ? 1 : 0) hopper=\(paperInHopper ? 1 : 0) cover-open=\(coverOpen ? 1 : 0) "
            + "sleep=\(asleep ? 1 : 0) button=\(buttonPressed ? 1 : 0)"
    }
}

/// The epjitsu command layer for the S1300: each operation is
/// a two-byte command `1b XX` written to bulk OUT and a reply read from bulk
/// IN, as one transfer whose length is checked.
public final class Scanner {
    public let transport: any USBTransport
    /// Called with protocol details for `-v`.
    public var trace: ((String) -> Void)?

    public static let ack: UInt8 = 0x06
    public static let nak: UInt8 = 0x15

    /// Timeouts, as epjitsu's `USB_COMMAND_TIME` and `USB_DATA_TIME`. Right
    /// after the firmware upload the scanner runs its feed motor and leaves
    /// the next command waiting for more than 2 s (seen on 2026-12-03).
    public static let defaultTimeout: TimeInterval = 10
    public var commandTimeout: TimeInterval = defaultTimeout
    public var dataTimeout: TimeInterval = defaultTimeout
    /// Trace every `1b 33` exchange, not only the changes.
    public var tracePolls = false
    /// Whether a read that times out is tried once more. Off on the way out
    /// after a scanner stopped answering, so that the closing commands each
    /// wait once and briefly.
    public var retriesTimeouts = true

    public init(transport: any USBTransport) {
        self.transport = transport
    }

    // MARK: Primitives

    func write(_ bytes: [UInt8], timeout: TimeInterval? = nil) throws(DeviceError) {
        do {
            try transport.write(bytes, timeout: timeout ?? commandTimeout)
        } catch {
            trace?(">> \(bytes.count <= 16 ? hex(bytes) : "\(bytes.count) bytes") failed: \(error)")
            throw .transport(error)
        }
        if bytes.count <= 16 { trace?(">> \(hex(bytes))") } else { trace?(">> \(bytes.count) bytes") }
    }

    /// Reads one transfer. A timeout is retried once with the same timeout
    /// rather than abandoning the command between write and read, unless
    /// `retriesTimeouts` is off.
    func read(length: Int, timeout: TimeInterval? = nil) throws(DeviceError) -> [UInt8] {
        let t = timeout ?? commandTimeout
        var reply: [UInt8]
        do {
            reply = try transport.read(length: length, timeout: t)
        } catch .timeout where retriesTimeouts {
            trace?("<< timeout, reading again")
            do {
                reply = try transport.read(length: length, timeout: t)
            } catch {
                throw .transport(error)
            }
        } catch {
            throw .transport(error)
        }
        if reply.count <= 16 { trace?("<< \(hex(reply))") } else { trace?("<< \(reply.count) bytes") }
        return reply
    }

    /// Writes a command and reads its reply, which must be `length` bytes.
    func exchange(_ command: [UInt8], replyLength: Int, name: String) throws(DeviceError) -> [UInt8] {
        try write(command)
        let reply = try read(length: replyLength)
        guard reply.count == replyLength else {
            throw .unexpectedReply(command: name, reply: reply)
        }
        return reply
    }

    /// Writes bytes and expects the one-byte ACK.
    func expectAck(_ bytes: [UInt8], name: String, timeout: TimeInterval? = nil) throws(DeviceError) {
        try write(bytes, timeout: timeout)
        let reply = try read(length: 1, timeout: timeout)
        guard reply == [Self.ack] else {
            throw .unexpectedReply(command: name, reply: reply)
        }
    }

    /// Reads and discards whatever a previous program left queued: short
    /// reads until one returns nothing or times out.
    /// Ends when the device has been quiet for `quiet` seconds, or after
    /// `limit` seconds in all, whichever comes first: after a failed
    /// exchange the rest of a sheet may still be on its way, and one short
    /// read would leave it to be taken for the reply to the next command.
    @discardableResult
    public func drainStaleInput(quiet: TimeInterval = 0.1, limit: TimeInterval = 2) -> Int {
        var discarded = 0
        let deadline = Date() + limit
        while Date() < deadline {
            guard let chunk = try? transport.read(length: 0x10000, timeout: quiet), !chunk.isEmpty else { break }
            discarded += chunk.count
        }
        if discarded > 0 { trace?("discarded \(discarded) stale byte(s)") }
        return discarded
    }

    // MARK: Commands

    /// `1b 03`: firmware and power state. Works before firmware is loaded.
    public func status() throws(DeviceError) -> DeviceStatus {
        DeviceStatus(bytes: try exchange([0x1b, 0x03], replyLength: 2, name: "1b 03"))
    }

    /// `1b 33`: the sensors. Nil when the scanner answers the single byte
    /// `0x15`, which means no status is available now: before the firmware is
    /// loaded, and on the S1300i between sheets.
    public func hardwareStatus() throws(DeviceError) -> HardwareStatus? {
        // Polled every 100 ms: the monitor traces changes, not every exchange.
        let saved = trace
        if !tracePolls { trace = nil }
        defer { trace = saved }
        try write([0x1b, 0x33])
        let reply = try read(length: 4)
        if reply == [Self.nak] { return nil }
        guard reply.count == 4 else { throw .unexpectedReply(command: "1b 33", reply: reply) }
        return HardwareStatus(bytes: reply)
    }

    /// `1b 13`: vendor and model, space padded, as in `get_ident`.
    public func identity() throws(DeviceError) -> (vendor: String, model: String) {
        let reply = try exchange([0x1b, 0x13], replyLength: 0x20, name: "1b 13")
        func field(_ range: Range<Int>) -> String {
            let bytes = reply[range].filter { $0 != 0xff && $0 != 0 }
            return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        return (field(0..<8), field(8..<24))
    }

    /// Uploads the firmware unless it is already loaded (epjitsu's
    /// `load_fw`). Returns false if it was already there.
    @discardableResult
    public func loadFirmware(_ firmware: Firmware) throws(DeviceError) -> Bool {
        if try status().firmwareLoaded { return false }
        try uploadFirmware(firmware)
        return true
    }

    /// The upload itself, for a caller that has just read `1b 03`.
    public func uploadFirmware(_ firmware: Firmware) throws(DeviceError) {
        try expectAck([0x1b, 0x06], name: "1b 06")
        // The length header and the payload, with no status read between.
        try write([0x01, 0x00, 0x01, 0x00], timeout: dataTimeout)
        try write(firmware.payload, timeout: dataTimeout)
        try expectAck([firmware.checksum], name: "firmware checksum", timeout: dataTimeout)
        try expectAck([0x1b, 0x16], name: "1b 16")
        try expectAck([0x80], name: "reinit")
        let after = try status()
        guard after.firmwareLoaded else {
            throw .firmware("the scanner did not accept the firmware (status \(hex(after.bytes)))")
        }
    }
}
