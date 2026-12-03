// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// Turns a name typed at the save prompt, or the positional `OUTPUT`, into a
/// file and a format.
public enum OutputName {
    public struct Target: Equatable, Sendable {
        public let url: URL
        public let format: Settings.Format
    }

    /// - Parameters:
    ///   - input: The name as typed.
    ///   - bareNameDirectory: Where a name without `/` or a leading `~` goes:
    ///     `output.directory` for the prompt, the working directory for `OUTPUT`.
    ///   - workingDirectory: What a relative path with `/` is resolved against.
    ///   - format: The format when the name has no known extension.
    ///   - formatIsFixed: With `--format`, the extension does not change the
    ///     format, and a different one gets the format's extension appended.
    public static func resolve(
        _ input: String,
        bareNameDirectory: URL,
        workingDirectory: URL,
        format: Settings.Format,
        formatIsFixed: Bool = false
    ) -> Target {
        let isPath = input.contains("/") || input.hasPrefix("~")
        var url = isPath
            ? PathExpansion.url(for: input, relativeTo: workingDirectory)
            : bareNameDirectory.appending(path: input).standardizedFileURL
        let ext = url.pathExtension
        if let selected = Settings.Format(fileExtension: ext) {
            if !formatIsFixed || selected == format {
                return Target(url: url, format: selected)
            }
        }
        url = url.deletingLastPathComponent().appending(path: url.lastPathComponent + "." + format.fileExtension)
        return Target(url: url, format: format)
    }

    /// The format an `OUTPUT` argument selects by its extension, if any.
    public static func format(of input: String) -> Settings.Format? {
        Settings.Format(fileExtension: (input as NSString).pathExtension)
    }
}
