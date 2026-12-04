// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore

/// A scanner in software: answers the scan commands the way the S1300 does,
/// with a simple optical model, so calibration and the block loop can run
/// without hardware.
///
/// The model: each pixel has a sensitivity (with one dim column), the analog
/// gain and offset come from the `1b c6` payload, and the per-pixel gain
/// register (0xff lowest) multiplies the signal. Calibration lines see the
/// white strip; scan lines see a sheet that is a little brighter, with a dark
/// stripe at columns 10 to 19 of each head.
///
/// Tests on other threads can load paper, press the button, unplug the
/// scanner, or make a sheet jam; every call is serialized.
public final class SimulatedScanner: USBTransport, @unchecked Sendable {
    public let mode: ScanMode
    public var sheetLines: Int
    private let lock = NSLock()
    private var chute: Int
    private var log: [UInt8] = []
    private var button = false
    private var unplugged = false
    private var blocksThisSheet = 0
    private var fault: (block: Int, kind: Fault)?
    /// A late block: reads that time out before it comes, then its bytes in
    /// pieces, ahead of anything answered later.
    private var lateTimeouts = 0
    private var late: [[UInt8]] = []
    private var dead = false
    private var waits: [TimeInterval] = []

    /// `jam`: the block never comes and the sheet is lost. `unplug`: the
    /// chute closes. `late`: the block comes after both reads for it timed
    /// out, in three pieces. `dead`: the scanner stops answering; every
    /// later transfer times out.
    public enum Fault: Sendable { case jam, unplug, late, dead }

    /// Sheets waiting in the chute.
    public var sheetsInChute: Int { lock.withLock { chute } }
    /// Every command written, for checking the order.
    public var commands: [UInt8] { lock.withLock { log } }
    /// The timeout of every transfer since a `late` or `dead` fault.
    public var waitsSinceFault: [TimeInterval] { lock.withLock { waits } }

    public func load(sheets: Int) { lock.withLock { chute += sheets } }
    /// The next `1b 33` reports the button.
    public func pressButton() { lock.withLock { button = true } }
    /// The chute closes: every later transfer fails with `.disconnected`.
    public func unplug() { lock.withLock { unplugged = true } }
    /// At block `block` (from 1) of the next sheet, the paper jams (the
    /// block never arrives and the sheet is lost) or the chute closes.
    public func fail(atBlock block: Int, _ kind: Fault) { lock.withLock { fault = (block, kind) } }

    private var output: [UInt8] = []
    private var awaiting: Awaiting?
    private var lamp = false
    private var coarse = ScanMode.coarseCalibrationPayload
    private var gains: [UInt8]
    private var windowLines = 0
    private var linesSent = 0
    private var sheetIn = false
    private var statusSent = false

    enum Awaiting { case window, lamp, coarse, table, ingest, header(UInt8), calibrationData }

    public static let dimColumn = 100

    public init(mode: ScanMode, sheets: Int, sheetLines: Int) {
        self.mode = mode
        chute = sheets
        self.sheetLines = sheetLines
        gains = [UInt8](repeating: 0xff, count: 2 * mode.calibrationPlaneWidth * 3)
    }

    public func write(_ data: [UInt8], timeout: TimeInterval) throws(TransportError) {
        lock.lock()
        defer { lock.unlock() }
        if unplugged { throw .disconnected }
        if dead || !late.isEmpty || lateTimeouts > 0 { waits.append(timeout) }
        if dead { throw .timeout }
        if let waiting = awaiting {
            awaiting = nil
            switch waiting {
            case .window:
                windowLines = ScanMode.lines(in: data)
                ack()
            case .lamp:
                lamp = data == [1]
                ack()
            case .coarse:
                coarse = data
                ack()
            case .table:
                ack()
            case .ingest:
                if chute > 0 {
                    chute -= 1
                    sheetIn = true
                    ack()
                } else {
                    output.append(0x15)
                }
            case let .header(code):
                awaiting = .calibrationData
                _ = code
            case .calibrationData:
                if data.count == mode.calibrationLineStride * 2 { storeGains(data) }
                ack()
            }
            return
        }
        guard data.count == 2, data[0] == 0x1b else { throw .failed("unexpected write \(hex(data))") }
        log.append(data[1])
        switch data[1] {
        case 0x03: output += [0x18, 0x00]
        case 0x13: output += Array("FUJITSU ScanSnap S1300     0M00".utf8) + [0]
        case 0x33:
            output += [chute > 0 ? 0x00 : 0x40, button ? 0x71 : 0x70, 0x00, 0x00]
            button = false
        case 0xd1: ack(); awaiting = .window
        case 0xd0: ack(); awaiting = .lamp
        case 0xc6: ack(); awaiting = .coarse
        case 0xc5: ack(); awaiting = .table
        case 0xd4: ack(); awaiting = .ingest
        case 0xc3, 0xc4: ack(); awaiting = .header(data[1])
        case 0xd2:
            ack()
            for _ in 0..<windowLines { output += line(stride: mode.calibrationLineStride, planeStride: mode.calibrationPlaneStride, width: mode.calibrationPlaneWidth, sheet: false) }
            output += [UInt8](repeating: 0, count: 8)
        case 0xd6:
            guard sheetIn else { throw .failed("1b d6 without a sheet") }
            ack()
            linesSent = 0
            blocksThisSheet = 0
            statusSent = false
        case 0xd3:
            blocksThisSheet += 1
            if let fault, fault.block == blocksThisSheet {
                self.fault = nil
                sheetIn = false
                switch fault.kind {
                case .unplug:
                    unplugged = true
                    throw .disconnected
                case .jam:
                    ack()
                    return
                case .dead:
                    ack()
                    dead = true
                    return
                case .late:
                    ack()
                    let before = output
                    output = []
                    blockData()
                    let block = output
                    output = before
                    let third = max(1, block.count / 3)
                    late = [Array(block[..<third]), Array(block[third..<(2 * third)]), Array(block[(2 * third)...])]
                    lateTimeouts = 2
                    return
                }
            }
            ack()
            blockData()
        case 0x43:
            statusSent = true
            output += [0, 0, 0, 0, 0, 0, UInt8(sheetLines >> 8), UInt8(sheetLines & 0xff), 0, 0]
        default:
            throw .failed("unknown command \(hex(data))")
        }
    }

    /// The next block of the sheet, queued for reading.
    private func blockData() {
        let whole = (sheetLines + mode.blockHeight - 1) / mode.blockHeight * mode.blockHeight
        let lines = min(mode.blockHeight, (statusSent ? whole : mode.maxHeight) - linesSent)
        for _ in 0..<lines { output += line(stride: mode.lineStride, planeStride: mode.planeStride, width: mode.planeWidth, sheet: true) }
        output += [UInt8](repeating: 0, count: 8)
        linesSent += lines
        if linesSent >= whole { sheetIn = false }
    }

    public func read(length: Int, timeout: TimeInterval) throws(TransportError) -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        if unplugged { throw .disconnected }
        if dead || !late.isEmpty || lateTimeouts > 0 { waits.append(timeout) }
        if dead { throw .timeout }
        if lateTimeouts > 0 {
            lateTimeouts -= 1
            throw .timeout
        }
        // What came late is in the pipe ahead of any later answer, one
        // piece per read.
        if !late.isEmpty {
            let n = min(length, late[0].count)
            let chunk = Array(late[0][..<n])
            late[0].removeFirst(n)
            if late[0].isEmpty { late.removeFirst() }
            return chunk
        }
        guard !output.isEmpty else { throw .timeout }
        let n = min(length, output.count)
        let chunk = Array(output[0..<n])
        output.removeFirst(n)
        return chunk
    }

    public func close() {}

    private func ack() { output.append(0x06) }

    private func storeGains(_ raw: [UInt8]) {
        let width = mode.calibrationPlaneWidth
        let planeBytes = mode.calibrationPlaneStride * 2
        for sensor in 0..<2 {
            for x in 0..<width {
                for c in 0..<3 {
                    gains[(sensor * width + x) * 3 + c] = raw[c * planeBytes + x * 6 + sensor * 2 + 1]
                }
            }
        }
    }

    /// The level of one pixel.
    func level(sensor: Int, x: Int, channel: Int, reflectance: Double) -> UInt8 {
        if !lamp {
            let offset = Double(Int8(bitPattern: coarse[sensor == 0 ? 5 : 7]))
            return UInt8(clamping: Int(max(0, 15 + (offset - 10) / 3)))
        }
        let sensitivity = (x == Self.dimColumn ? 0.85 : 1.0) * (1 + 0.03 * sin(Double(x) / 50)) * [1.0, 0.95, 0.98][channel]
        let analog = 120 * sensitivity * reflectance * (0.6 + Double(coarse[sensor == 0 ? 11 : 13]) / 63)
        let gainX = x * mode.calibrationPlaneWidth / max(1, mode.planeWidth)
        let register = gains[(sensor * mode.calibrationPlaneWidth + min(gainX, mode.calibrationPlaneWidth - 1)) * 3 + channel]
        let value = analog * (1 + Double(0xff - Int(register)) / 96)
        return UInt8(clamping: Int(value))
    }

    private func line(stride: Int, planeStride: Int, width: Int, sheet: Bool) -> [UInt8] {
        var raw = [UInt8](repeating: 0, count: stride)
        for sensor in 0..<2 {
            for x in 0..<width {
                let reflectance = sheet ? ((10..<20).contains(x) ? 0.2 : 1.05) : 1.0
                for c in 0..<3 {
                    raw[c * planeStride + 3 * x + sensor] = level(sensor: sensor, x: x, channel: c, reflectance: reflectance)
                }
            }
        }
        return raw
    }
}
