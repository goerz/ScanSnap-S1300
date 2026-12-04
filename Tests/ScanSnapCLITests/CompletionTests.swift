// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import ArgumentParser
import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore

@Suite("Shell completions")
struct ShellCompletions {
    @Test func profilesAreDefaultAndTheProfileFiles() throws {
        let store = try emptyStore()
        defer { try? FileManager.default.removeItem(at: store.configDirectory) }
        #expect(Completions.profileNames(configDirectory: store.configDirectory) == ["default"])
        for name in ["photos.toml", "cards.toml", "notes.txt", "default.toml"] {
            try "".write(to: store.profilesDirectory.appending(path: name), atomically: true, encoding: .utf8)
        }
        #expect(Completions.profileNames(configDirectory: store.configDirectory) == ["default", "cards", "photos"])
        let none = FileManager.default.temporaryDirectory.appending(path: "scansnap-none-\(UUID().uuidString)")
        #expect(Completions.profileNames(configDirectory: none) == ["default"])
    }

    @Test func sizesAreAutoTheBuiltInsAndTheFilesNames() throws {
        let store = try emptyStore()
        defer { try? FileManager.default.removeItem(at: store.configDirectory) }
        #expect(Completions.sizeNames(configDirectory: store.configDirectory) == ["auto"] + PaperSize.names)
        try "check = \"6in x 2.75in\"\na4 = \"200mm x 290mm\"\n".write(to: store.sizesURL, atomically: true, encoding: .utf8)
        #expect(Completions.sizeNames(configDirectory: store.configDirectory) == ["auto"] + PaperSize.names + ["check"])
        try "Check = 6\n".write(to: store.sizesURL, atomically: true, encoding: .utf8)
        #expect(Completions.sizeNames(configDirectory: store.configDirectory) == ["auto"] + PaperSize.names)
    }

    @Test(arguments: [CompletionShell.zsh, .bash, .fish])
    func theScriptsCallBackForProfilesAndSizes(shell: CompletionShell) {
        let script = ScanSnapCommand.completionScript(for: shell)
        #expect(script.contains("---completion -- --profile"))
        #expect(script.contains("---completion -- --paper"))
    }
}
