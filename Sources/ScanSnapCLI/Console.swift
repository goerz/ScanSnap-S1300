// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// Status lines on stderr, prefixed `scansnap:`.
public struct Console: Sendable {
    public enum Level: Int, Sendable { case quiet, normal, verbose }
    public let level: Level

    public init(level: Level) { self.level = level }

    /// A normal status line; hidden by `-q`.
    public func status(_ message: String) {
        if level != .quiet { StandardError.shared.write("scansnap: \(message)\n") }
    }

    /// Protocol and processing detail; shown with `-v`.
    public func detail(_ message: String) {
        if level == .verbose { StandardError.shared.write("scansnap: \(message)\n") }
    }

    /// Always shown.
    public func warning(_ message: String) {
        StandardError.shared.write("scansnap: warning: \(message)\n")
    }
}
