// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The first non-nil value of `body`, tried every 10 ms for up to `timeout`
/// seconds; nil if none came.
///
/// For a folder lock just released: a process that another test starts
/// meanwhile shares every descriptor of this one until its exec, the locks'
/// included, so the folder can read as held for a moment longer.
public func eventually<T>(timeout: TimeInterval = 5, _ body: () throws -> T?) rethrows -> T? {
    let end = Date().addingTimeInterval(timeout)
    while true {
        if let value = try body() { return value }
        if Date() >= end { return nil }
        Thread.sleep(forTimeInterval: 0.01)
    }
}

/// Whether `condition` came true within `timeout` seconds; see
/// ``eventually(timeout:_:)``.
public func eventually(timeout: TimeInterval = 5, _ condition: () throws -> Bool) rethrows -> Bool {
    try eventually(timeout: timeout) { try condition() ? true : nil } ?? false
}
