// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import MachO

/// The commit a build was made from. `make` writes it (`abc1234`, with
/// `-dirty` for a modified tree) into a section of the executable, so that
/// the sources stay as they are; a build without it (`swift build`, a
/// build outside a checkout, the tests) has none.
enum BuildInfo {
    static let commit: String? = {
        guard let header = _dyld_get_image_header(0) else { return nil }
        var size: UInt = 0
        let data = UnsafeRawPointer(header).withMemoryRebound(to: mach_header_64.self, capacity: 1) {
            getsectiondata($0, "__TEXT", section, &size)
        }
        guard let data, size > 0, size < 64 else { return nil }
        let text = String(decoding: UnsafeBufferPointer(start: data, count: Int(size)), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return isCommit(text) ? text : nil
    }()

    /// The section `make` fills; see the Makefile.
    static let section = "__scansnap_vers"

    /// A short hash, maybe with `-dirty`.
    static func isCommit(_ text: String) -> Bool {
        let hash = text.hasSuffix("-dirty") ? String(text.dropLast(6)) : text
        return (7...40).contains(hash.count) && hash.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// "0.1.0 (abc1234)", or "0.1.0" without a commit.
    static func version(_ base: String, commit: String?) -> String {
        commit.map { "\(base) (\($0))" } ?? base
    }
}
