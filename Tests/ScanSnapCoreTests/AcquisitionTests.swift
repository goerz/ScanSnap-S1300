// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore
import ScanSnapTestSupport

@Suite struct ScanModes {
    @Test func tableShape() {
        #expect(ScanMode.s300.count == 8)
        for mode in ScanMode.s300 {
            for window in [mode.coarseCalibrationWindow, mode.fineCalibrationWindow, mode.sendCalibrationWindow, mode.scanWindow] {
                #expect(window.count == 72)
            }
            #expect(mode.calibrationHeader1.count == 14)
            #expect(mode.calibrationHeader2.count == 7)
            #expect(ScanMode.lines(in: mode.coarseCalibrationWindow) == 1)
            #expect(ScanMode.lines(in: mode.fineCalibrationWindow) == 16)
            // The last byte of the last plane fits in the line.
            #expect(2 * mode.planeStride + 3 * (mode.planeWidth - 1) + 1 < mode.lineStride)
            #expect(2 * mode.calibrationPlaneStride + 3 * (mode.calibrationPlaneWidth - 1) + 1 < mode.calibrationLineStride)
        }
        #expect(ScanMode.coarseCalibrationPayload.count == 28)
    }

    @Test func selection() throws {
        let ac300 = try #require(ScanMode.select(resolution: 300, usbPower: false))
        #expect(ac300.xResolution == 300 && !ac300.usbPower)
        #expect(ac300.outputWidth(resolution: 300) == 2592)
        #expect(ac300.maxHeight == 5324)
        #expect(ac300.lineStride == 8192 * 3 && ac300.blockHeight == 21)
        let ac200 = try #require(ScanMode.select(resolution: 200, usbPower: false))
        #expect(ac200.xResolution == 225 && ac200.yResolution == 200)
        #expect(ac200.outputWidth(resolution: 200) == 1728)
        #expect(ScanMode.select(resolution: 150, usbPower: true)?.usbPower == true)
        #expect(ScanMode.select(resolution: 600, usbPower: false)?.outputWidth(resolution: 600) == 5184)
        #expect(ScanMode.select(resolution: 1200, usbPower: false) == nil)
    }

    @Test func scanWindowLines() throws {
        let mode = try #require(ScanMode.select(resolution: 300, usbPower: false))
        let window = mode.scanWindow(lines: 0x0102_0304)
        #expect(Array(window[0x1a..<0x1e]) == [1, 2, 3, 4])
        #expect(ScanMode.lines(in: window) == 0x0102_0304)
        #expect(Array(window[0..<0x1a]) == Array(mode.scanWindow[0..<0x1a]))
    }
}

@Suite struct Unpacking {
    /// A raw line where every byte says where it is.
    func rawLine(_ layout: LineLayout) -> [UInt8] {
        var raw = [UInt8](repeating: 0, count: layout.lineStride)
        for plane in 0..<3 {
            for k in 0..<layout.planeWidth {
                for sensor in 0..<2 {
                    raw[plane * layout.planeStride + 3 * k + sensor] = UInt8((k * 2 + sensor + plane * 50) & 0xff)
                }
            }
        }
        return raw
    }

    @Test func fullResolution() {
        let layout = LineLayout(lineStride: 3 * 40, planeStride: 40, planeWidth: 12,
                                inputResolution: 300, outputResolution: 300, outputWidth: 12)
        let image = Descrambler.unpackAll(rawLine(layout), lines: 1, layout: layout)
        for sensor in 0..<2 {
            for x in 0..<12 {
                for plane in 0..<3 {
                    #expect(image[sensor][3 * x + plane] == UInt8(x * 2 + sensor + plane * 50))
                }
            }
        }
    }

    @Test func averagesColumnsWhenReducing() {
        // 225 to 200 dpi: nine raw columns become eight.
        let layout = LineLayout(lineStride: 3 * 40, planeStride: 40, planeWidth: 9,
                                inputResolution: 225, outputResolution: 200, outputWidth: 8)
        #expect((0..<8).map { layout.rawColumns(of: $0).count }.reduce(0, +) == 9)
        let image = Descrambler.unpackAll(rawLine(layout), lines: 1, layout: layout)
        for x in 0..<8 {
            let columns = layout.rawColumns(of: x)
            let expected = columns.map { $0 * 2 }.reduce(0, +) / columns.count
            #expect(Int(image[0][3 * x]) == expected)
        }
    }
}

@Suite struct CalibrationMath {
    @Test func bisectionHalves() {
        var b = Bisection(low: -64, high: 63, value: 63)
        b.update(.tooHigh)
        #expect(b.value == 0)
        b.update(.tooLow)
        #expect(b.value == 31)
        b.update(.inRange)
        #expect(b.done && b.value == 31)
        b.update(.tooHigh)
        #expect(b.value == 31)
    }

    @Test func gainPayloadLayout() throws {
        let mode = try #require(ScanMode.select(resolution: 300, usbPower: false))
        let width = mode.calibrationPlaneWidth
        var gains = [UInt8](repeating: 0, count: 2 * width * 3)
        gains[(1 * width + 7) * 3 + 2] = 0xab
        let raw = FineCalibration.payload(gains: gains, mode: mode)
        #expect(raw.count == mode.calibrationLineStride * 2)
        #expect(raw[2 * mode.calibrationPlaneStride * 2 + 7 * 6 + 2 + 1] == 0xab)
        #expect(raw.filter { $0 != 0 }.count == 1)
    }

    @Test func flatFieldDeadbandAndBinning() {
        // Two calibration columns per output column; one column 10% dim.
        var white = [Double](repeating: 200, count: 8 * 3)
        white[2 * 3] = 180
        white[3 * 3] = 180
        white[5 * 3 + 1] = 200.2 // inside the deadband
        let ff = FlatField(white: [white, white], calibrationWidth: 8, outputWidth: 4, deadband: 0.0025)
        #expect(ff.width == 4)
        #expect(ff.gains[0][1 * 3] > 1.08)
        #expect(ff.gains[0][2 * 3 + 1] == 1)
        #expect(ff.gains[0][0 * 3] < 1)
        #expect(ff.clamped == [0, 0])
    }
}

@Suite struct SimulatedScans {
    @Test func calibratesAndScansAStack() throws {
        let mode = try #require(ScanMode.select(resolution: 300, usbPower: false))
        let sim = SimulatedScanner(mode: mode, sheets: 2, sheetLines: 50)
        let scanner = Scanner(transport: sim)
        let acquisition = try Acquisition(scanner: scanner, usbPower: false, resolution: 300, sides: [.front, .back])
        var started: [Int] = []
        var sheets: [ScannedSheet] = []
        let count = try acquisition.scanStack(firstSheet: 1, shouldStop: { false },
                                              sheetStarted: { started.append($0) }, sheetDone: { sheets.append($0) })
        #expect(count == 2)
        #expect(started == [1, 2])
        let calibration = try #require(acquisition.calibration)
        #expect(calibration.fineConverged)
        #expect(calibration.whiteReferenceLines == 128)
        // The white strip lands on the target times the channel balance.
        let targets = CalibrationTargets()
        #expect(abs(calibration.flatField.whiteMean[0][0] - targets.whiteTargets(sensor: 0)[0]) < 2)
        #expect(abs(calibration.flatField.whiteMean[1][1] - targets.whiteTargets(sensor: 1)[1]) < 2)

        let sheet = sheets[0]
        #expect(sheet.linesRead == 63) // 50 lines, rounded up to whole blocks
        #expect(sheet.linesReported == 50)
        #expect(sheet.pages.map(\.side) == [.front, .back])
        let front = sheet.pages[0].page
        let back = sheet.pages[1].page
        #expect(front.width == 2592 && front.height == 63 && back.height == 63)

        // RGB order: the balance targets red lowest, then blue, then green.
        let (r, g, b) = front.pixel(x: 1000, y: 30)
        #expect(r < b && b < g)
        // The dark stripe is at columns 10 to 19 of each head; the back is
        // mirrored.
        #expect(front.pixel(x: 15, y: 30).2 < 100)
        #expect(back.pixel(x: 2591 - 15, y: 30).2 < 100)
        #expect(back.pixel(x: 15, y: 30).2 > 150)
        // The dim column is flattened.
        let dim = Int(front.pixel(x: SimulatedScanner.dimColumn, y: 30).2)
        let near = Int(front.pixel(x: SimulatedScanner.dimColumn + 3, y: 30).2)
        #expect(abs(dim - near) <= 2)

        // The lamp is off at the end, and the last ingest found no paper.
        #expect(Array(sim.commands.suffix(2)) == [0xd4, 0xd0])
    }

    @Test func emptyChuteScansNothing() throws {
        let mode = try #require(ScanMode.select(resolution: 300, usbPower: false))
        let sim = SimulatedScanner(mode: mode, sheets: 0, sheetLines: 50)
        let acquisition = try Acquisition(scanner: Scanner(transport: sim), usbPower: false, resolution: 300, sides: [.front])
        let count = try acquisition.scanStack(firstSheet: 1, shouldStop: { false }, sheetStarted: { _ in }, sheetDone: { _ in })
        #expect(count == 0)
        #expect(acquisition.calibration == nil)
        // Five ingest attempts, no calibration, no lamp.
        #expect(sim.commands == [0x33, 0xd4, 0xd4, 0xd4, 0xd4, 0xd4])
    }

    @Test func stopsBetweenSheets() throws {
        let mode = try #require(ScanMode.select(resolution: 300, usbPower: false))
        let sim = SimulatedScanner(mode: mode, sheets: 3, sheetLines: 30)
        let acquisition = try Acquisition(scanner: Scanner(transport: sim), usbPower: false, resolution: 300, sides: [.front])
        var done = 0
        let count = try acquisition.scanStack(firstSheet: 1, shouldStop: { done >= 1 }, sheetStarted: { _ in }, sheetDone: { _ in done += 1 })
        #expect(count == 1)
        #expect(sim.sheetsInChute == 2)
    }
}
