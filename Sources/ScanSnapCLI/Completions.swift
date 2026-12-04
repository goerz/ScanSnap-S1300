// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore

/// The names the shell completions offer, read when the shell asks (the
/// generated scripts call `scansnap` back), so a new profile or size is
/// offered without regenerating them. A file that cannot be read offers
/// what can be read, without a message: the shell is in the middle of a
/// command line.
enum Completions {
    /// `default` and the base names of `profiles/*.toml`, sorted.
    static func profileNames(configDirectory: URL = ProfileStore.defaultConfigDirectory) -> [String] {
        let store = ProfileStore(configDirectory: configDirectory, workingDirectory: configDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(at: store.profilesDirectory, includingPropertiesForKeys: nil)) ?? []
        let names = files.filter { $0.pathExtension == "toml" }.map { $0.deletingPathExtension().lastPathComponent }
        return ["default"] + names.filter { $0 != "default" }.sorted()
    }

    /// `auto`, the built-in size names, and the names of `sizes.toml`
    /// (none of them when the file has an error).
    static func sizeNames(configDirectory: URL = ProfileStore.defaultConfigDirectory) -> [String] {
        let sizes = (try? PaperSizes.load(PaperSizes.url(configDirectory: configDirectory))) ?? .builtIn
        return ["auto"] + sizes.entries.map(\.name)
    }
}
