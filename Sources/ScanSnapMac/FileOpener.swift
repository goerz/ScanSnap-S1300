// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import AppKit

/// `output.open`: the saved files in their default application, through
/// Launch Services, as a double click in Finder would open them.
public enum FileOpener {
    /// Opens `urls`; returns those that could not be opened.
    public static func open(_ urls: [URL]) -> [URL] {
        urls.filter { !NSWorkspace.shared.open($0) }
    }
}
