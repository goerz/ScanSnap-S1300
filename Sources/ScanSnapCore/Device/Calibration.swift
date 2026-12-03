// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The calibration procedure (analog offset and gain per sensor, then a gain
// per pixel against the scanner's white strip) follows the epjitsu backend
// of SANE (m. allan noah and contributors). The white level, the longer white
// reference, and the flat-field are this tool's.

import Foundation

/// The levels calibration aims for. Channels are in raw order: blue, red,
/// green.
public struct CalibrationTargets: Sendable, Equatable {
    /// Mean raw level of a lamp-off line after the analog offset is set.
    public var darkLevel = 15
    /// Range for the brightest channel of a lamp-on line after the analog
    /// gain is set, and the most clipped pixels allowed, per mille.
    public var analogWhite = 88...92
    public var analogClippedPerMille = 9
    /// The level each head's white strip is brought to per pixel, front and
    /// back. Measured on this scanner (2026-12-03), plain printing paper
    /// reads 1.25 times the strip on the front head and 1.48 times on the
    /// back, so these put such paper near 225 on both sides. That leaves
    /// headroom for brighter stock and photo paper, whose tone the raw pages
    /// have to keep. (epjitsu uses 185 and 150, which pegs thousands of
    /// pixels at minimum gain and leaves streaks; 220 on both heads clipped
    /// most of the paper.)
    public var white: [Double] = [181, 152]
    /// Per raw channel, the white strip's level relative to `white`. Taken
    /// from the paper-to-strip ratio per channel, which was the same on both
    /// heads, so that white paper comes out neutral. (epjitsu's
    /// [1.0, 0.93, 0.98] gave paper a blue cast of about 10 levels.)
    public var channelBalance: [Double] = [1.0, 0.985, 1.018]

    /// The per-channel targets of one head.
    public func whiteTargets(sensor: Int) -> [Double] {
        channelBalance.map { white[sensor] * $0 }
    }
    /// Rounds of per-pixel gain adjustment before giving up on convergence.
    public var fineRounds = 8
    /// Reads of 16 lines averaged for the white reference behind the
    /// flat-field. Eight reads cut its noise to a third of a single read's.
    public var whiteReferenceReads = 8
    /// Flat-field corrections smaller than this fraction are noise in the
    /// white reference and are left out.
    public var flatFieldDeadband = 0.0025

    public init() {}
}

/// A search for one register value by halving an interval.
struct Bisection: Equatable {
    var low: Int
    var high: Int
    var value: Int
    var done = false

    enum Reading { case tooLow, tooHigh, inRange }

    mutating func update(_ reading: Reading) {
        guard !done else { return }
        switch reading {
        case .tooHigh: high = value
        case .tooLow: low = value
        case .inRange: done = true; return
        }
        value = (low + high) / 2
    }
}

/// Statistics of one calibration line, per sensor.
enum LineStatistics {
    /// The mean over all three channels.
    static func mean(_ line: [UInt8]) -> Double {
        guard !line.isEmpty else { return 0 }
        return Double(line.reduce(0) { $0 + Int($1) }) / Double(line.count)
    }

    /// Per raw channel: the mean level, and the share of pixels at 255 in per
    /// mille.
    static func channels(_ line: [UInt8]) -> (means: [Double], clippedPerMille: [Int]) {
        let width = line.count / 3
        guard width > 0 else { return ([0, 0, 0], [0, 0, 0]) }
        var sums = [0, 0, 0], clipped = [0, 0, 0]
        for x in 0..<width {
            for c in 0..<3 {
                let v = line[3 * x + c]
                sums[c] += Int(v)
                if v == 255 { clipped[c] += 1 }
            }
        }
        return (sums.map { Double($0) / Double(width) }, clipped.map { $0 * 1000 / width })
    }
}

/// The per-pixel gain search. The scanner's gain register is inverted: 0xff
/// is the lowest gain. Each pixel's response to the register is measured at
/// two settings, and then every round moves each register by the remaining
/// error times that response, damped when a pixel overshoots.
public struct FineCalibration: Sendable {
    public static let lowGain: UInt8 = 0xff
    public static let higherGain: UInt8 = 0xbf

    /// Pixels per sensor.
    public let width: Int
    /// Indexed `(sensor * width + x) * 3 + channel`.
    public private(set) var gains: [UInt8]
    private var stepPerLevel: [Float]
    private var previousError: [Float]

    public struct Round: Sendable, Equatable {
        /// Mean and variance of (target - level), per sensor and channel.
        public var meanError: [[Double]]
        public var variance: [[Double]]
        /// Registers that wanted to go past the lowest or the highest gain.
        public var peggedAtLowest = 0
        public var peggedAtHighest = 0

        public var converged: Bool {
            meanError.joined().allSatisfy { abs($0) <= 1 } && variance.joined().allSatisfy { $0 <= 3 }
        }
    }

    /// `atLowGain` and `atHigherGain` are the white strip read with every
    /// register at `lowGain` and at `higherGain`. The search continues from
    /// `higherGain`.
    public init(width: Int, atLowGain: [UInt8], atHigherGain: [UInt8]) {
        self.width = width
        let span = Float(Int(Self.lowGain) - Int(Self.higherGain))
        stepPerLevel = zip(atLowGain, atHigherGain).map { low, high in
            // Register steps per level of output; capped at one so that a
            // pixel already clipped at the higher gain is not overcorrected.
            let rise = Float(Int(high) - Int(low))
            return rise < span ? -1 : -span / rise
        }
        gains = [UInt8](repeating: Self.higherGain, count: atLowGain.count)
        previousError = [Float](repeating: 0, count: atLowGain.count)
    }

    /// One round: compares `measured` (read with the current `gains`) with
    /// the targets and moves every register.
    public mutating func adjust(measured: [UInt8], targets: [[Double]]) -> Round {
        var sum = [[Double]](repeating: [0, 0, 0], count: 2)
        var sumSquares = sum
        var round = Round(meanError: sum, variance: sum)
        for sensor in 0..<2 {
            for x in 0..<width {
                for c in 0..<3 {
                    let i = (sensor * width + x) * 3 + c
                    let error = Float(targets[sensor][c]) - Float(measured[i])
                    if error * previousError[i] < 0 { stepPerLevel[i] *= 0.75 }
                    previousError[i] = error
                    let moved = Int(gains[i]) + Int((error * stepPerLevel[i]).rounded())
                    if moved < 0 {
                        round.peggedAtHighest += 1
                    } else if moved > 0xff {
                        round.peggedAtLowest += 1
                    }
                    gains[i] = UInt8(clamping: moved)
                    sum[sensor][c] += Double(error)
                    sumSquares[sensor][c] += Double(error * error)
                }
            }
        }
        let n = Double(width)
        for sensor in 0..<2 {
            for c in 0..<3 {
                round.meanError[sensor][c] = sum[sensor][c] / n
                round.variance[sensor][c] = (sumSquares[sensor][c] - sum[sensor][c] * sum[sensor][c] / n) / n
            }
        }
        return round
    }

    /// The bytes `1b c3` and `1b c4` carry: for each channel plane, two
    /// bytes per sensor per pixel, a dark offset (always 0 here) and the
    /// gain register.
    public static func payload(gains: [UInt8], mode: ScanMode) -> [UInt8] {
        let width = mode.calibrationPlaneWidth
        let planeBytes = mode.calibrationPlaneStride * 2
        var raw = [UInt8](repeating: 0, count: mode.calibrationLineStride * 2)
        for sensor in 0..<2 {
            for x in 0..<width {
                for c in 0..<3 {
                    raw[c * planeBytes + x * 6 + sensor * 2 + 1] = gains[(sensor * width + x) * 3 + c]
                }
            }
        }
        return raw
    }

    public static func uniformPayload(gain: UInt8, mode: ScanMode) -> [UInt8] {
        payload(gains: [UInt8](repeating: gain, count: 2 * mode.calibrationPlaneWidth * 3), mode: mode)
    }
}

/// The software flat-field: a multiplier per sensor, column, and channel
/// that maps the white reference to its channel mean. The scanner's 8-bit
/// gain registers cannot flatten the sensor exactly, and what they leave
/// shows as streaks along the feed.
public struct FlatField: Sendable, Equatable {
    /// Pixels per sensor, at the output resolution.
    public let width: Int
    /// Indexed `[sensor][x * 3 + channel]`, raw channel order.
    public let gains: [[Float]]
    /// The white reference's mean per sensor and raw channel.
    public let whiteMean: [[Double]]
    /// Multipliers that hit the 0.5 or 2.0 limit, per sensor.
    public let clamped: [Int]

    /// `white` is the white reference per sensor at calibration width,
    /// `[x * 3 + channel]`. It is first averaged down to the output width,
    /// the same way the scan's columns are.
    public init(white: [[Double]], calibrationWidth: Int, outputWidth: Int, deadband: Double) {
        width = outputWidth
        var gains: [[Float]] = []
        var means: [[Double]] = []
        var clamped: [Int] = []
        for sensor in white {
            var binned = [Double](repeating: 0, count: outputWidth * 3)
            var counts = [Int](repeating: 0, count: outputWidth)
            for cx in 0..<calibrationWidth {
                let x = cx * outputWidth / calibrationWidth
                counts[x] += 1
                for c in 0..<3 { binned[x * 3 + c] += sensor[cx * 3 + c] }
            }
            for x in 0..<outputWidth where counts[x] > 0 {
                for c in 0..<3 { binned[x * 3 + c] /= Double(counts[x]) }
            }
            let mean = (0..<3).map { c in
                stride(from: c, to: binned.count, by: 3).reduce(0.0) { $0 + binned[$1] } / Double(outputWidth)
            }
            var g = [Float](repeating: 1, count: outputWidth * 3)
            var limited = 0
            for x in 0..<outputWidth {
                for c in 0..<3 {
                    let level = binned[x * 3 + c]
                    guard level >= 8 else { continue }
                    var factor = mean[c] / level
                    let deviation = factor - 1
                    factor = abs(deviation) <= deadband ? 1 : 1 + deviation - (deviation < 0 ? -deadband : deadband)
                    if factor < 0.5 || factor > 2 {
                        limited += 1
                        factor = min(max(factor, 0.5), 2)
                    }
                    g[x * 3 + c] = Float(factor)
                }
            }
            gains.append(g)
            means.append(mean)
            clamped.append(limited)
        }
        self.gains = gains
        self.whiteMean = means
        self.clamped = clamped
    }

    /// No correction, for a scan without calibration data.
    public init(identityWidth width: Int) {
        self.width = width
        gains = [[Float]](repeating: [Float](repeating: 1, count: width * 3), count: 2)
        whiteMean = [[0, 0, 0], [0, 0, 0]]
        clamped = [0, 0]
    }
}
