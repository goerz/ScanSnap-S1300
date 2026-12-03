// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
@testable import ScanSnapCore

/// A scanner in software: answers the scan commands the way the S1300 does,
/// with a simple optical model, so calibration and the block loop can run
/// without hardware.
///
/// The model: each pixel has a sensitivity (with one dim column), the analog
/// gain and offset come from the `1b c6` payload, and the per-pixel gain
/// register (0xff lowest) multiplies the signal. Calibration lines see the
/// white strip; scan lines see a sheet that is a little brighter, with a dark
/// stripe at columns 10 to 19 of each head.
final class SimulatedScanner: USBTransport {
    let mode: ScanMode
    var sheetsInChute: Int
    var sheetLines: Int
    /// Every command written, for checking the order.
    private(set) var commands: [UInt8] = []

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

    static let dimColumn = 100

    init(mode: ScanMode, sheets: Int, sheetLines: Int) {
        self.mode = mode
        sheetsInChute = sheets
        self.sheetLines = sheetLines
        gains = [UInt8](repeating: 0xff, count: 2 * mode.calibrationPlaneWidth * 3)
    }

    func write(_ data: [UInt8], timeout: TimeInterval) throws(TransportError) {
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
                if sheetsInChute > 0 {
                    sheetsInChute -= 1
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
        commands.append(data[1])
        switch data[1] {
        case 0x03: output += [0x18, 0x00]
        case 0x33: output += [sheetsInChute > 0 ? 0x00 : 0x40, 0x70, 0x00, 0x00]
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
            statusSent = false
        case 0xd3:
            ack()
            let whole = (sheetLines + mode.blockHeight - 1) / mode.blockHeight * mode.blockHeight
            let lines = min(mode.blockHeight, (statusSent ? whole : mode.maxHeight) - linesSent)
            for _ in 0..<lines { output += line(stride: mode.lineStride, planeStride: mode.planeStride, width: mode.planeWidth, sheet: true) }
            output += [UInt8](repeating: 0, count: 8)
            linesSent += lines
            if linesSent >= whole { sheetIn = false }
        case 0x43:
            statusSent = true
            output += [0, 0, 0, 0, 0, 0, UInt8(sheetLines >> 8), UInt8(sheetLines & 0xff), 0, 0]
        default:
            throw .failed("unknown command \(hex(data))")
        }
    }

    func read(length: Int, timeout: TimeInterval) throws(TransportError) -> [UInt8] {
        guard !output.isEmpty else { throw .timeout }
        let n = min(length, output.count)
        let chunk = Array(output[0..<n])
        output.removeFirst(n)
        return chunk
    }

    func close() {}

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
