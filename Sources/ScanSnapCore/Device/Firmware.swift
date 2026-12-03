// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The S1300 firmware, `1300_0C26.nal`: a 0x100-byte header,
/// the 0x10000-byte payload the scanner receives, and one trailing byte.
public struct Firmware: Sendable {
    public static let fileName = "1300_0C26.nal"
    public static let md5 = "0132e3264bab0d64eb81b39b564fde6e"
    public static let headerLength = 0x100
    public static let payloadLength = 0x10000

    public let payload: [UInt8]

    /// The byte sum of the payload, sent after it. Not the file's trailing byte.
    public var checksum: UInt8 {
        payload.reduce(0) { $0 &+ $1 }
    }

    /// The firmware built into the binary if there is one, otherwise the
    /// file at `defaultURL`. Either is refused unless its md5 matches.
    public static func load(embedded: [UInt8]?) throws(DeviceError) -> Firmware {
        if let embedded {
            return try Firmware(fileData: embedded, origin: "the firmware built into scansnap")
        }
        return try Firmware(contentsOf: defaultURL)
    }

    public static var defaultURL: URL {
        ProfileStore.defaultConfigDirectory.appending(path: "firmware/\(fileName)")
    }

    /// Reads the file and refuses it unless its md5 is the known one.
    public init(contentsOf url: URL) throws(DeviceError) {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw .firmware("no firmware at \(url.path). Copy \(Self.fileName) there (see the README, or `make firmware`)")
        }
        try self.init(fileData: [UInt8](data), origin: url.path)
    }

    public init(fileData: [UInt8], origin: String = "firmware") throws(DeviceError) {
        let sum = MD5.hex(fileData)
        guard sum == Self.md5 else {
            throw .firmware("\(origin) has md5 \(sum), expected \(Self.md5); refusing to upload it")
        }
        payload = Array(fileData[Self.headerLength..<(Self.headerLength + Self.payloadLength)])
    }

    /// For tests: a payload that is not checked against the md5.
    public init(uncheckedPayload: [UInt8]) {
        precondition(uncheckedPayload.count == Self.payloadLength)
        payload = uncheckedPayload
    }
}

/// MD5 (RFC 1321), for checking the firmware file without leaving Foundation.
public enum MD5 {
    private static let s: [UInt32] = [
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
        5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
        4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
        6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
    ]
    private static let k: [UInt32] = (0..<64).map { UInt32(truncatingIfNeeded: Int64(abs(sin(Double($0 + 1))) * 4_294_967_296)) }

    public static func digest(_ message: [UInt8]) -> [UInt8] {
        var a0: UInt32 = 0x6745_2301, b0: UInt32 = 0xefcd_ab89, c0: UInt32 = 0x98ba_dcfe, d0: UInt32 = 0x1032_5476
        var data = message
        let bitLength = UInt64(message.count) &* 8
        data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        for i in 0..<8 { data.append(UInt8(truncatingIfNeeded: bitLength >> (8 * UInt64(i)))) }
        var m = [UInt32](repeating: 0, count: 16)
        for chunk in stride(from: 0, to: data.count, by: 64) {
            for i in 0..<16 {
                let j = chunk + i * 4
                m[i] = UInt32(data[j]) | UInt32(data[j + 1]) << 8 | UInt32(data[j + 2]) << 16 | UInt32(data[j + 3]) << 24
            }
            var a = a0, b = b0, c = c0, d = d0
            for i in 0..<64 {
                var f: UInt32
                let g: Int
                switch i {
                case 0..<16: f = (b & c) | (~b & d); g = i
                case 16..<32: f = (d & b) | (~d & c); g = (5 * i + 1) % 16
                case 32..<48: f = b ^ c ^ d; g = (3 * i + 5) % 16
                default: f = c ^ (b | ~d); g = (7 * i) % 16
                }
                f = f &+ a &+ k[i] &+ m[g]
                a = d; d = c; c = b
                b = b &+ (f << s[i] | f >> (32 - s[i]))
            }
            a0 = a0 &+ a; b0 = b0 &+ b; c0 = c0 &+ c; d0 = d0 &+ d
        }
        return [a0, b0, c0, d0].flatMap { v in (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * UInt32($0))) } }
    }

    public static func hex(_ message: [UInt8]) -> String {
        digest(message).map { String(format: "%02x", $0) }.joined()
    }
}
