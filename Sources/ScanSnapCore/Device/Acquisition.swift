// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The scan sequence (pull in a sheet, calibrate, then read the sheet in
// blocks until the scanner reports its end) follows the epjitsu backend of
// SANE (m. allan noah and contributors).

import Foundation

/// What a calibration found, for `-v` and `session.toml`.
public struct CalibrationReport: Sendable {
    public var analogOffset: [Int]
    public var analogGain: [Int]
    public var fineRounds: Int
    public var fineConverged: Bool
    public var lastRound: FineCalibration.Round?
    public var whiteReferenceLines: Int
    public var flatField: FlatField
    public var seconds: Double

    /// The white reference per sensor in RGB order.
    public var whiteRGB: [[Double]] {
        flatField.whiteMean.map { [$0[1], $0[2], $0[0]] }
    }
}

/// One sheet's pages, every line the scanner delivered.
public struct ScannedSheet: Sendable {
    public var number: Int
    public var pages: [(side: Side, page: PageBuffer)]
    /// Lines read, and the sheet length the scanner last reported in the
    /// block status.
    public var linesRead: Int
    public var linesReported: Int
    public var blocks: Int
    public var seconds: Double
}

/// Scans stacks of paper with one scanner and one resolution. The device is
/// driven only from the thread that calls these methods; the unpacking of
/// blocks into pages runs on a queue of its own, so the reads keep up with
/// the paper.
public final class Acquisition {
    /// The version of the calibration behavior: the targets, the procedure,
    /// and the flat-field. Raised whenever any of them changes, so that
    /// corrections measured on raw pages of one version are not applied to
    /// raw pages of another. Version 1 is the per-head targets of 2026-12-03.
    public static let calibrationVersion = 1

    public let scanner: Scanner
    public let mode: ScanMode
    public let resolution: Int
    public let sides: [Side]
    public let targets: CalibrationTargets
    public private(set) var calibration: CalibrationReport?
    private var lampOn = false
    /// Summaries for `-v`. The scanner's own trace, which prints every
    /// command, is silenced during a stack unless `traceCommands` is set.
    private let logger: ((String) -> Void)?
    public var traceCommands = false

    public init(scanner: Scanner, usbPower: Bool, resolution: Int, sides: [Side],
                targets: CalibrationTargets = CalibrationTargets()) throws(DeviceError) {
        guard let mode = ScanMode.select(resolution: resolution, usbPower: usbPower) else {
            throw .firmware("no scan mode for \(resolution) dpi")
        }
        self.scanner = scanner
        self.mode = mode
        self.resolution = resolution
        self.sides = sides
        self.targets = targets
        logger = scanner.trace
    }

    private func log(_ message: @autoclosure () -> String) {
        logger?(message())
    }

    // MARK: Stack

    /// How long the device is given to go quiet after a failed exchange,
    /// and the longest the reading of what it still sends may take.
    public static let drainQuiet: TimeInterval = 0.5
    public static let drainLimit: TimeInterval = 10
    /// The wait of each transfer on the way out after a failure, without a
    /// second try.
    public static let closingTimeout: TimeInterval = 1

    /// The longest the scanner can hold the session once a sheet's reads
    /// stop: a block read and its one retry, the drain (as long as data
    /// keeps coming), lamp off (four transfers), and one status poll (two).
    public static func longestStop(dataTimeout: TimeInterval = Scanner.defaultTimeout) -> TimeInterval {
        2 * dataTimeout + drainLimit + 6 * closingTimeout
    }

    /// Scans sheets until the chute is empty or `shouldStop` says so between
    /// sheets. Calibrates once the first sheet is in. A sheet is never
    /// abandoned halfway. The lamp is off again when this returns or throws.
    /// Returns the number of sheets.
    ///
    /// When an exchange fails, everything the scanner still sends is read
    /// first (until it is quiet, within `drainLimit`), so that none of it is
    /// taken for the reply to a later command; then the lamp goes off, and
    /// one status poll shows whether the scanner still answers. Those two
    /// wait `closingTimeout` per transfer, without a second try. If it
    /// answers, the error is thrown as it was and the session can ask for
    /// the sheet again; if not, `.unresponsive`. No halt is cleared and
    /// nothing is reset.
    public func scanStack(firstSheet: Int, shouldStop: () -> Bool,
                          sheetStarted: (Int) -> Void, sheetDone: (ScannedSheet) -> Void) throws(DeviceError) -> Int {
        let commandTrace = scanner.trace
        if !traceCommands { scanner.trace = nil }
        defer { scanner.trace = commandTrace }
        do {
            let count = try scanSheets(firstSheet: firstSheet, shouldStop: shouldStop,
                                       sheetStarted: sheetStarted, sheetDone: sheetDone)
            lampOff()
            return count
        } catch {
            try close(after: error)
            throw error
        }
    }

    /// After a failed exchange: drain, lamp off, one poll.
    private func close(after error: DeviceError) throws(DeviceError) {
        guard !error.isDisconnect else {
            // Nothing is there to answer; the attempt fails at once.
            lampOff()
            return
        }
        let drained = scanner.drainStaleInput(quiet: Self.drainQuiet, limit: Self.drainLimit)
        log("after \(error): discarded \(drained) byte(s)")
        let saved = (scanner.commandTimeout, scanner.retriesTimeouts)
        scanner.commandTimeout = Self.closingTimeout
        scanner.retriesTimeouts = false
        defer { (scanner.commandTimeout, scanner.retriesTimeouts) = saved }
        lampOff()
        do {
            _ = try scanner.hardwareStatus()
        } catch let poll {
            log("status after the failure: \(poll)")
            throw .unresponsive(after: error.description)
        }
    }

    private func scanSheets(firstSheet: Int, shouldStop: () -> Bool,
                            sheetStarted: (Int) -> Void, sheetDone: (ScannedSheet) -> Void) throws(DeviceError) -> Int {
        var count = 0
        while count == 0 || !shouldStop() {
            if let status = try scanner.hardwareStatus() {
                log("1b 33: \(hex(status.bytes))  \(status.summary)")
            }
            guard try scanner.ingest() else {
                log("1b d4: no paper")
                break
            }
            if calibration == nil {
                calibration = try calibrate()
            }
            sheetStarted(firstSheet + count)
            sheetDone(try scanSheet(number: firstSheet + count))
            count += 1
        }
        return count
    }

    private func lampOff() {
        guard lampOn else { return }
        lampOn = false
        do {
            try scanner.lamp(false)
        } catch {
            log("lamp off failed: \(error)")
        }
    }

    // MARK: Sheet

    /// Reads the sheet just pulled in: `1b d6`, then blocks of lines with
    /// `1b d3`, each followed by `1b 43`, whose bytes 6 and 7 give the number
    /// of lines the scanner will deliver for this sheet.
    public func scanSheet(number: Int) throws(DeviceError) -> ScannedSheet {
        let start = Date()
        let flatField = calibration?.flatField
            ?? FlatField(identityWidth: mode.outputWidth(resolution: resolution))
        let assembler = PageAssembler(mode: mode, resolution: resolution, sides: sides, flatField: flatField)
        try scanner.startScan()
        var total = mode.maxHeight
        var received = 0
        var reported = 0
        var blocks = 0
        while received < total {
            let lines = min(mode.blockHeight, total - received)
            try scanner.requestBlock()
            let block = try scanner.readData(count: lines * mode.lineStride, name: "image block")
            let status = try scanner.blockStatus()
            assembler.consume(block, firstLine: received, lines: lines)
            received += lines
            blocks += 1
            reported = Int(status[6]) << 8 | Int(status[7])
            let whole = (reported + mode.blockHeight - 1) / mode.blockHeight * mode.blockHeight
            if whole < mode.maxHeight, whole != total {
                total = max(whole, received)
                log("1b 43: \(hex(status)), sheet ends at line \(total)")
            }
        }
        let pages = assembler.finish()
        let seconds = Date().timeIntervalSince(start)
        log(String(format: "sheet %d: %d lines in %d blocks, %.1f s", number, received, blocks, seconds))
        return ScannedSheet(number: number, pages: pages.map { (side: $0.0, page: $0.1) },
                            linesRead: received, linesReported: reported, blocks: blocks, seconds: seconds)
    }

    // MARK: Calibration

    /// Sets the analog offset and gain of both heads, then a gain per pixel
    /// against the white strip, reads a long white reference for the
    /// flat-field, and leaves the lamp on with the scan window set.
    public func calibrate() throws(DeviceError) -> CalibrationReport {
        let start = Date()
        var payload = ScanMode.coarseCalibrationPayload
        try scanner.setWindow(mode.coarseCalibrationWindow)

        // Analog offset, lamp off: bring the dark level to its target.
        try scanner.lamp(false)
        var offset = [Bisection(low: -64, high: 63, value: 63), Bisection(low: -64, high: 63, value: 63)]
        for _ in 0..<8 {
            payload[5] = UInt8(truncatingIfNeeded: offset[0].value)
            payload[7] = UInt8(truncatingIfNeeded: offset[1].value)
            try scanner.sendCoarseCalibration(payload)
            let line = try coarseLine()
            var levels: [Int] = []
            for sensor in 0..<2 {
                let level = Int(LineStatistics.mean(line[sensor]))
                levels.append(level)
                offset[sensor].update(level > targets.darkLevel ? .tooHigh : level < targets.darkLevel ? .tooLow : .inRange)
            }
            log("analog offset \(Int8(bitPattern: payload[5]))/\(Int8(bitPattern: payload[7])): dark \(levels[0])/\(levels[1])")
            if offset.allSatisfy(\.done) { break }
        }

        // Analog gain, lamp on: bring the brightest channel into range
        // without clipping.
        try scanner.lamp(true)
        lampOn = true
        var gain = [Bisection(low: 0, high: 63, value: Int(payload[11])),
                    Bisection(low: 0, high: 63, value: Int(payload[13]))]
        for _ in 0..<8 {
            try scanner.sendCoarseCalibration(payload)
            let line = try coarseLine()
            var levels: [Int] = []
            for sensor in 0..<2 {
                let (means, clipped) = LineStatistics.channels(line[sensor])
                let level = Int((0..<3).map { means[$0] * targets.channelBalance[$0] }.max()!)
                levels.append(level)
                let reading: Bisection.Reading =
                    clipped.max()! > targets.analogClippedPerMille || level > targets.analogWhite.upperBound ? .tooHigh
                    : level < targets.analogWhite.lowerBound ? .tooLow : .inRange
                gain[sensor].update(reading)
            }
            log("analog gain \(payload[11])/\(payload[13]): white \(levels[0])/\(levels[1])")
            if gain.allSatisfy(\.done) { break }
            payload[11] = UInt8(gain[0].value)
            payload[13] = UInt8(gain[1].value)
        }

        // Gain per pixel: measure each pixel's response at two register
        // settings, then adjust until the white strip is flat at the target.
        let width = mode.calibrationPlaneWidth
        try scanner.sendFineCalibration(FineCalibration.uniformPayload(gain: FineCalibration.lowGain, mode: mode), mode: mode)
        let atLowGain = try whiteLine().rounded
        try scanner.sendFineCalibration(FineCalibration.uniformPayload(gain: FineCalibration.higherGain, mode: mode), mode: mode)
        var measured = try whiteLine().rounded
        var fine = FineCalibration(width: width, atLowGain: atLowGain, atHigherGain: measured)
        var rounds = 0
        var last: FineCalibration.Round?
        while rounds < targets.fineRounds {
            rounds += 1
            let round = fine.adjust(measured: measured, targets: [targets.whiteTargets(sensor: 0), targets.whiteTargets(sensor: 1)])
            last = round
            log(String(format: "fine round %d: error front %@ back %@, variance %@ / %@, pegged %d low %d high",
                       rounds, Self.format(round.meanError[0]), Self.format(round.meanError[1]),
                       Self.format(round.variance[0]), Self.format(round.variance[1]),
                       round.peggedAtLowest, round.peggedAtHighest))
            // The registers in the scanner are the ones `measured` was read
            // with; a converged round's adjustment is not sent.
            if round.converged { break }
            try scanner.sendFineCalibration(FineCalibration.payload(gains: fine.gains, mode: mode), mode: mode)
            measured = try whiteLine().rounded
        }

        // The white reference for the flat-field, at the final registers.
        var sums = [[Double]](repeating: [Double](repeating: 0, count: width * 3), count: 2)
        var lines = 0
        for _ in 0..<targets.whiteReferenceReads {
            let read = try whiteLine()
            for sensor in 0..<2 {
                for i in 0..<(width * 3) { sums[sensor][i] += read.sums[sensor][i] }
            }
            lines += read.lines
        }
        let white = sums.map { $0.map { $0 / Double(lines) } }
        let flatField = FlatField(white: white, calibrationWidth: width,
                                  outputWidth: mode.outputWidth(resolution: resolution),
                                  deadband: targets.flatFieldDeadband)

        try scanner.sendIdentityToneTable()
        try scanner.lamp(true)
        try scanner.setWindow(mode.scanWindow(lines: mode.maxHeight))

        let report = CalibrationReport(
            analogOffset: [Int(Int8(bitPattern: payload[5])), Int(Int8(bitPattern: payload[7]))],
            analogGain: [Int(payload[11]), Int(payload[13])],
            fineRounds: rounds, fineConverged: last?.converged ?? false, lastRound: last,
            whiteReferenceLines: lines, flatField: flatField, seconds: Date().timeIntervalSince(start))
        log(String(format: "calibrated in %.1f s; white front %@, back %@; flat-field clamped %d/%d",
                   report.seconds, Self.format(report.whiteRGB[0]), Self.format(report.whiteRGB[1]),
                   flatField.clamped[0], flatField.clamped[1]))
        return report
    }

    /// One calibration line at the coarse window, per sensor.
    private func coarseLine() throws(DeviceError) -> [[UInt8]] {
        let raw = try scanner.readCalibrationLines(1, mode: mode)
        return Descrambler.unpackAll(raw, lines: 1, layout: .calibration(mode))
    }

    /// One read of the fine window (16 lines of the white strip), summed per
    /// sensor and pixel.
    private func whiteLine() throws(DeviceError) -> (sums: [[Double]], lines: Int, rounded: [UInt8]) {
        let lines = ScanMode.lines(in: mode.fineCalibrationWindow)
        try scanner.setWindow(mode.fineCalibrationWindow)
        let raw = try scanner.readCalibrationLines(lines, mode: mode)
        let image = Descrambler.unpackAll(raw, lines: lines, layout: .calibration(mode))
        let rowBytes = mode.calibrationPlaneWidth * 3
        var sums = [[Double]](repeating: [Double](repeating: 0, count: rowBytes), count: 2)
        var rounded = [UInt8](repeating: 0, count: 2 * rowBytes)
        for sensor in 0..<2 {
            for i in 0..<rowBytes {
                var total = 0
                for line in 0..<lines { total += Int(image[sensor][line * rowBytes + i]) }
                sums[sensor][i] = Double(total)
                rounded[sensor * rowBytes + i] = UInt8((total + lines / 2) / lines)
            }
        }
        return (sums, lines, rounded)
    }

    static func format(_ values: [Double]) -> String {
        "(" + values.map { String(format: "%.1f", $0) }.joined(separator: ",") + ")"
    }
}
