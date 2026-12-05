// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore
import ScanSnapTestSupport

let ack: [UInt8] = [0x06]

/// A firmware payload with a known checksum, for scripts.
func testFirmware() -> Firmware {
    Firmware(uncheckedPayload: (0..<Firmware.payloadLength).map { UInt8(truncatingIfNeeded: $0 * 7) })
}

/// The steps `load_fw` takes when the firmware is missing.
func firmwareUploadSteps(_ fw: Firmware) -> [USBStep] {
    [
        .write([0x1b, 0x03]), .read([0x08, 0x00]),
        .write([0x1b, 0x06]), .read(ack),
        .write([0x01, 0x00, 0x01, 0x00]),
        .write(fw.payload),
        .write([fw.checksum]), .read(ack),
        .write([0x1b, 0x16]), .read(ack),
        .write([0x80]), .read(ack),
        .write([0x1b, 0x03]), .read([0x18, 0x00]),
    ]
}

let identityReply: [UInt8] = Array("FUJITSU ScanSnap S1300   ".utf8) + [UInt8](repeating: 0x20, count: 32 - 25)

@Suite struct ScannerCommands {
    @Test func status() throws {
        let t = ScriptedTransport([.write([0x1b, 0x03]), .read([0x18, 0x00])])
        let s = try Scanner(transport: t).status()
        #expect(s.firmwareLoaded)
        #expect(!s.usbPower)
        #expect(t.isComplete)
    }

    @Test func statusWithoutFirmware() throws {
        let t = ScriptedTransport([.write([0x1b, 0x03]), .read([0x08, 0x00])])
        #expect(try !Scanner(transport: t).status().firmwareLoaded)
    }

    @Test func shortStatusReplyIsAnError() {
        let t = ScriptedTransport([.write([0x1b, 0x03]), .read([0x18])])
        #expect(throws: DeviceError.unexpectedReply(command: "1b 03", reply: [0x18])) { try Scanner(transport: t).status() }
    }

    @Test func hardwareStatus() throws {
        let t = ScriptedTransport([
            .write([0x1b, 0x33]), .read([0x40, 0xf0, 0x00, 0x00]),
            .write([0x1b, 0x33]), .read([0x00, 0x71, 0x00, 0x00]),
            .write([0x1b, 0x33]), .read([0xa0, 0x70, 0x00, 0x00]),
        ])
        let scanner = Scanner(transport: t)
        let idle = try #require(try scanner.hardwareStatus())
        #expect(!idle.paperInHopper && idle.asleep && !idle.buttonPressed && !idle.coverOpen && !idle.topEdge)
        let pressed = try #require(try scanner.hardwareStatus())
        #expect(pressed.paperInHopper && pressed.buttonPressed && !pressed.asleep)
        let open = try #require(try scanner.hardwareStatus())
        #expect(open.coverOpen && open.topEdge && open.paperInHopper)
        #expect(t.isComplete)
    }

    @Test func hardwareStatusNak() throws {
        // One byte 0x15: no status available (before firmware, or between sheets).
        let t = ScriptedTransport([.write([0x1b, 0x33]), .read([0x15])])
        #expect(try Scanner(transport: t).hardwareStatus() == nil)
    }

    @Test func hardwareStatusOddLength() {
        let t = ScriptedTransport([.write([0x1b, 0x33]), .read([0x40, 0x70])])
        #expect(throws: DeviceError.self) { try Scanner(transport: t).hardwareStatus() }
    }

    @Test func identity() throws {
        let t = ScriptedTransport([.write([0x1b, 0x13]), .read(identityReply)])
        let id = try Scanner(transport: t).identity()
        #expect(id.vendor == "FUJITSU")
        #expect(id.model == "ScanSnap S1300")
    }

    @Test func timeoutIsReadAgainNotAbandoned() throws {
        let t = ScriptedTransport([.write([0x1b, 0x03]), .readError(.timeout), .read([0x18, 0x00])])
        #expect(try Scanner(transport: t).status().firmwareLoaded)
        #expect(t.isComplete)
    }

    @Test func secondTimeoutFails() {
        let t = ScriptedTransport([.write([0x1b, 0x03]), .readError(.timeout), .readError(.timeout)])
        #expect(throws: DeviceError.transport(.timeout)) { try Scanner(transport: t).status() }
    }

    @Test func disconnect() {
        let t = ScriptedTransport([.write([0x1b, 0x33]), .readError(.disconnected)])
        #expect(throws: DeviceError.transport(.disconnected)) { try Scanner(transport: t).hardwareStatus() }
    }

    @Test func drainReadsUntilEmpty() {
        let t = ScriptedTransport([.read([0x40, 0x70, 0, 0]), .read([0x06]), .readError(.timeout)])
        #expect(Scanner(transport: t).drainStaleInput() == 5)
        #expect(t.isComplete)
    }
}

@Suite struct FirmwareUpload {
    @Test func uploadSequence() throws {
        let fw = testFirmware()
        let t = ScriptedTransport(firmwareUploadSteps(fw))
        #expect(try Scanner(transport: t).loadFirmware(fw))
        #expect(t.isComplete, "\(t.failure ?? "") remaining: \(t.remaining)")
    }

    @Test func skippedWhenLoaded() throws {
        let t = ScriptedTransport([.write([0x1b, 0x03]), .read([0x18, 0x00])])
        #expect(try !Scanner(transport: t).loadFirmware(testFirmware()))
        #expect(t.isComplete)
    }

    @Test func rejectedChecksum() {
        let fw = testFirmware()
        var steps = Array(firmwareUploadSteps(fw).prefix(7))
        steps.append(.read([0x15]))
        let t = ScriptedTransport(steps)
        #expect(throws: DeviceError.unexpectedReply(command: "firmware checksum", reply: [0x15])) {
            try Scanner(transport: t).loadFirmware(fw)
        }
    }

    @Test func notLoadedAfterUpload() {
        let fw = testFirmware()
        var steps = Array(firmwareUploadSteps(fw).dropLast())
        steps.append(.read([0x08, 0x00]))
        let t = ScriptedTransport(steps)
        #expect(throws: DeviceError.self) { try Scanner(transport: t).loadFirmware(fw) }
    }

    @Test func checksumIsByteSum() {
        let fw = Firmware(uncheckedPayload: [UInt8](repeating: 1, count: Firmware.payloadLength))
        #expect(fw.checksum == 0) // 0x10000 ones wrap to 0
    }

    @Test func md5Vectors() {
        #expect(MD5.hex([]) == "d41d8cd98f00b204e9800998ecf8427e")
        #expect(MD5.hex(Array("abc".utf8)) == "900150983cd24fb0d6963f7d28e17f72")
        #expect(MD5.hex(Array("12345678901234567890123456789012345678901234567890123456789012345678901234567890".utf8))
            == "57edf4a22be3c955ac49da2e2107b67a")
    }

    @Test func refusesWrongFile() {
        #expect(throws: DeviceError.self) { try Firmware(fileData: [UInt8](repeating: 0, count: 65793)) }
        #expect(throws: DeviceError.self) { try Firmware(contentsOf: URL(filePath: "/nonexistent/1300_0C26.nal")) }
    }

    /// The real file, when it is on this machine: SCANSNAP_FIRMWARE, or the
    /// installed copy. It is never part of the repository.
    @Test func realFile() throws {
        let path = ProcessInfo.processInfo.environment["SCANSNAP_FIRMWARE"] ?? Firmware.defaultURL.path
        guard FileManager.default.fileExists(atPath: path) else { return }
        let fw = try Firmware(contentsOf: URL(filePath: path))
        #expect(fw.payload.count == 0x10000)
        #expect(fw.checksum == 0x65) // the sum over the payload
    }
}

@Suite struct Monitor {
    func run(_ steps: [USBStep], polls: Int, firmware: Firmware = testFirmware()) -> ([ScannerEvent], ScriptedTransport) {
        let t = ScriptedTransport(steps)
        let monitor = ScannerMonitor(pollInterval: 0) { firmware }
        var events: [ScannerEvent] = []
        var count = 0
        let scanner = Scanner(transport: t)
        scanner.tracePolls = true
        scanner.trace = { line in
            if line.hasPrefix(">> 1b 33") {
                count += 1
                if count == polls { monitor.stop() }
            }
        }
        monitor.run(scanner) { events.append($0) }
        return (events, t)
    }

    @Test func attachUploadsFirmwareAndReportsSensors() {
        let fw = testFirmware()
        let steps: [USBStep] = [.readError(.timeout)] // drain finds nothing
            + firmwareUploadSteps(fw)
            + [.write([0x1b, 0x13]), .read(identityReply), .write([0x1b, 0x03]), .read([0x18, 0x00])]
            + [
                .write([0x1b, 0x33]), .read([0x40, 0x70, 0, 0]), // idle
                .write([0x1b, 0x33]), .read([0x00, 0x70, 0, 0]), // paper loaded
                .write([0x1b, 0x33]), .read([0x00, 0x71, 0, 0]), // button
                .write([0x1b, 0x33]), .read([0x00, 0x70, 0, 0]), // released
                .write([0x1b, 0x33]), .read([0x20, 0xf0, 0, 0]), // cover open, asleep
                .write([0x1b, 0x33]), .read([0x00, 0x70, 0, 0]), // cover closed, awake
            ]
        let (events, t) = run(steps, polls: 6, firmware: fw)
        #expect(t.isComplete, "\(t.failure ?? "") remaining: \(t.remaining)")
        #expect(events == [
            .connected(model: "ScanSnap S1300", firmwareUploaded: true, usbPower: false),
            .paperLoaded,
            .buttonPressed(paperInHopper: true),
            .coverOpened, .asleep,
            .coverClosed, .awake,
            .stopped,
        ])
    }

    @Test func buttonWithEmptyChute() {
        let steps: [USBStep] = [.read([])]
            + [.write([0x1b, 0x03]), .read([0x18, 0x00])]
            + [.write([0x1b, 0x13]), .read(identityReply), .write([0x1b, 0x03]), .read([0x19, 0x00])]
            + [.write([0x1b, 0x33]), .read([0x40, 0x71, 0, 0])]
        let (events, t) = run(steps, polls: 1)
        #expect(t.isComplete)
        #expect(events == [
            .connected(model: "ScanSnap S1300", firmwareUploaded: false, usbPower: true),
            .buttonPressed(paperInHopper: false),
            .stopped,
        ])
    }

    @Test func chuteClosedEndsWithDisconnect() {
        let steps: [USBStep] = [.read([])]
            + [.write([0x1b, 0x03]), .read([0x18, 0x00])]
            + [.write([0x1b, 0x13]), .read(identityReply), .write([0x1b, 0x03]), .read([0x18, 0x00])]
            + [.write([0x1b, 0x33]), .read([0x40, 0x70, 0, 0]), .write([0x1b, 0x33]), .readError(.disconnected)]
        let (events, _) = run(steps, polls: 100)
        #expect(events.last == .disconnected)
    }

    @Test func missingFirmwareFails() {
        let t = ScriptedTransport([.read([]), .write([0x1b, 0x03]), .read([0x08, 0x00])])
        let monitor = ScannerMonitor { () throws(DeviceError) -> Firmware in throw .firmware("no firmware") }
        var events: [ScannerEvent] = []
        monitor.run(Scanner(transport: t)) { events.append($0) }
        #expect(events == [.failed(.firmware("no firmware"))])
        #expect(t.isComplete)
    }
}

@Suite struct FirmwareLoading {
    @Test func embeddedFirmwareIsCheckedToo() {
        #expect(throws: DeviceError.self) { try Firmware.load(embedded: [UInt8](repeating: 0, count: 0x10100)) }
    }
}
