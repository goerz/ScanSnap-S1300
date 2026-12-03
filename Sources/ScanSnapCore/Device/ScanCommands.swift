// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The command bytes and their order follow the epjitsu backend of SANE
// (m. allan noah and contributors).

import Foundation

extension Scanner {
    /// Every image and calibration transfer ends with an 8-byte trailer.
    public static let trailerLength = 8
    /// The largest bulk read requested at once (epjitsu's `MAX_IMG_PASS`).
    public static let maximumRead = 0x10000

    /// `1b XX`, expecting ACK.
    func command(_ code: UInt8, name: String) throws(DeviceError) {
        try expectAck([0x1b, code], name: name)
    }

    /// `1b d1` and a 72-byte window payload.
    public func setWindow(_ payload: [UInt8]) throws(DeviceError) {
        try command(0xd1, name: "1b d1")
        try expectAck(payload, name: "set window payload")
    }

    /// `1b d0`: lamp on or off.
    public func lamp(_ on: Bool) throws(DeviceError) {
        try command(0xd0, name: "1b d0")
        try expectAck([on ? 1 : 0], name: "lamp payload")
    }

    /// `1b c6` and the 28-byte coarse calibration payload.
    public func sendCoarseCalibration(_ payload: [UInt8]) throws(DeviceError) {
        try command(0xc6, name: "1b c6")
        try expectAck(payload, name: "coarse calibration payload")
    }

    /// `1b d2`: reads `lines` calibration lines at the current window.
    /// Returns the raw bytes without the trailer.
    public func readCalibrationLines(_ lines: Int, mode: ScanMode) throws(DeviceError) -> [UInt8] {
        try command(0xd2, name: "1b d2")
        return try readData(count: lines * mode.calibrationLineStride, name: "calibration data")
    }

    /// The per-pixel offsets and gains: the send-calibration window, then the
    /// same data twice, after `1b c3` with the first header and after `1b c4`
    /// with the second, each acknowledged once header and data are written.
    public func sendFineCalibration(_ raw: [UInt8], mode: ScanMode) throws(DeviceError) {
        try setWindow(mode.sendCalibrationWindow)
        try command(0xc3, name: "1b c3")
        try write(mode.calibrationHeader1)
        try write(raw, timeout: dataTimeout)
        try expectReplyAck(name: "1b c3 data")
        try command(0xc4, name: "1b c4")
        try write(mode.calibrationHeader2)
        try write(raw, timeout: dataTimeout)
        try expectReplyAck(name: "1b c4 data")
    }

    /// `1b c5` with an identity tone table: three 12-bit tables of 0x1000
    /// little-endian entries. Brightness, contrast, and gamma are applied on
    /// the host, so the raw pages do not depend on them.
    public func sendIdentityToneTable() throws(DeviceError) {
        try command(0xc5, name: "1b c5")
        try expectAck(Self.identityToneTable, name: "tone table", timeout: dataTimeout)
    }

    static let identityToneTable: [UInt8] = {
        let width = 0x1000
        var table = [UInt8](repeating: 0, count: width * 6)
        for plane in 0..<3 {
            for i in 0..<width {
                table[plane * width * 2 + i * 2] = UInt8(i & 0xff)
                table[plane * width * 2 + i * 2 + 1] = UInt8((i >> 8) & 0x0f)
            }
        }
        return table
    }()

    /// `1b d4` with payload `01`: pulls in a sheet. Up to five attempts, as
    /// `object_position`. Returns false when the scanner reports no paper
    /// (`0x15` or `0x00`).
    public func ingest(attempts: Int = 5) throws(DeviceError) -> Bool {
        for _ in 0..<attempts {
            try write([0x1b, 0xd4])
            guard try read(length: 1) == [Self.ack] else { continue }
            try write([0x01])
            let reply = try read(length: 1)
            switch reply {
            case [Self.ack]: return true
            case [Self.nak], [0x00]: continue
            default: throw .unexpectedReply(command: "1b d4 payload", reply: reply)
            }
        }
        return false
    }

    /// `1b d6`: starts the scan of the sheet just pulled in.
    public func startScan() throws(DeviceError) {
        try command(0xd6, name: "1b d6")
    }

    /// `1b d3`: asks for the next block.
    public func requestBlock() throws(DeviceError) {
        try command(0xd3, name: "1b d3")
    }

    /// `1b 43`: the 10-byte block status. Bytes 6 and 7 are the number of
    /// lines the scanner will deliver for this sheet.
    public func blockStatus() throws(DeviceError) -> [UInt8] {
        try exchange([0x1b, 0x43], replyLength: 10, name: "1b 43")
    }

    /// Reads `count` data bytes and the 8-byte trailer, in requests of at
    /// most `maximumRead` bytes, and returns the data without the trailer.
    /// Not traced: a page is hundreds of reads.
    public func readData(count: Int, name: String) throws(DeviceError) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count + Self.trailerLength)
        var received = 0
        while received < buffer.count {
            let want = min(Self.maximumRead, buffer.count - received)
            var chunk: [UInt8]
            do {
                chunk = try transport.read(length: want, timeout: dataTimeout)
            } catch .timeout {
                trace?("<< \(name): timeout after \(received) of \(buffer.count) bytes, reading again")
                do {
                    chunk = try transport.read(length: want, timeout: dataTimeout)
                } catch {
                    throw .transport(error)
                }
            } catch {
                throw .transport(error)
            }
            guard !chunk.isEmpty else {
                throw .unexpectedReply(command: name, reply: [])
            }
            let take = min(chunk.count, buffer.count - received)
            buffer.withUnsafeMutableBufferPointer { destination in
                chunk.withUnsafeBufferPointer { source in
                    (destination.baseAddress! + received).update(from: source.baseAddress!, count: take)
                }
            }
            received += take
        }
        buffer.removeLast(Self.trailerLength)
        return buffer
    }

    /// Reads the one-byte ACK that ends a command with a data phase.
    func expectReplyAck(name: String) throws(DeviceError) {
        let reply = try read(length: 1)
        guard reply == [Self.ack] else { throw .unexpectedReply(command: name, reply: reply) }
    }
}
