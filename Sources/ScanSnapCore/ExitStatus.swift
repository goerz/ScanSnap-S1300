// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

/// The exit codes.
public enum ExitStatus: Int32, Sendable {
    case saved = 0
    case error = 1
    case usage = 2
    case noScanner = 3
    case cancelled = 130
}

/// An error that ends the program with a given status and message.
public struct ExitError: Error, CustomStringConvertible, Sendable {
    public let status: ExitStatus
    public let message: String

    public init(_ status: ExitStatus, _ message: String) {
        self.status = status
        self.message = message
    }

    public var description: String { message }
}
