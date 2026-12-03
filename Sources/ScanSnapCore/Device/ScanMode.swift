// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The resolution modes and their line layouts are protocol data from the
// epjitsu backend of SANE (m. allan noah and contributors).

/// One native resolution of the scanner on one power source: the raw line
/// layout, the calibration line layout, and the set-window payloads that
/// select them. The S1300 uses the `MODEL_S300` rows.
public struct ScanMode: Sendable, Equatable {
    /// The resolution the scanner reads at, across and along the feed.
    public let xResolution: Int
    public let yResolution: Int
    /// Which half of the table: USB bus power (`1b 03` bit 0 set) or AC.
    public let usbPower: Bool
    /// Pixels across at `xResolution` and lines along at `yResolution`.
    public let maxWidth: Int
    public let minWidth: Int
    public let maxHeight: Int
    public let minHeight: Int
    /// Bytes per raw scan line (both sensors, three color planes), the
    /// offset from one color plane to the next, and the pixels per plane.
    public let lineStride: Int
    public let planeStride: Int
    public let planeWidth: Int
    /// Lines per `1b d3` block.
    public let blockHeight: Int
    /// The same for calibration lines, which are read at full width.
    public let calibrationLineStride: Int
    public let calibrationPlaneStride: Int
    public let calibrationPlaneWidth: Int
    /// `1b d1` payloads, 72 bytes each.
    public let coarseCalibrationWindow: [UInt8]
    public let fineCalibrationWindow: [UInt8]
    public let sendCalibrationWindow: [UInt8]
    /// Headers sent before the per-pixel calibration data of `1b c3` and
    /// `1b c4` (epjitsu's `sendCal1Header` and `sendCal2Header`).
    public let calibrationHeader1: [UInt8]
    public let calibrationHeader2: [UInt8]
    public let scanWindow: [UInt8]

    /// The first row that reads at least `resolution` in both directions, as
    /// `change_params` picks it.
    public static func select(resolution: Int, usbPower: Bool) -> ScanMode? {
        s300.first { $0.usbPower == usbPower && $0.xResolution >= resolution && $0.yResolution >= resolution }
    }

    /// Pixels across in the delivered image: the native width scaled to the
    /// requested resolution (225 to 200 dpi is the only case that scales).
    public func outputWidth(resolution: Int) -> Int {
        maxWidth * resolution / xResolution
    }

    /// Bytes in one full `1b d3` block, without its 8-byte trailer.
    public var blockBytes: Int { lineStride * blockHeight }

    /// The scan window with the number of lines patched in (big-endian at
    /// `0x1a`, epjitsu's `set_SW_ypix`).
    public func scanWindow(lines: Int) -> [UInt8] {
        var payload = scanWindow
        let value = UInt32(lines)
        payload[0x1a] = UInt8(value >> 24)
        payload[0x1b] = UInt8((value >> 16) & 0xff)
        payload[0x1c] = UInt8((value >> 8) & 0xff)
        payload[0x1d] = UInt8(value & 0xff)
        return payload
    }

    /// The number of lines a window payload asks for.
    public static func lines(in window: [UInt8]) -> Int {
        window[0x1a..<0x1e].reduce(0) { $0 << 8 | Int($1) }
    }
}
