// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import ArgumentParser
import Foundation
import ScanSnapCore

public enum CLI {
    /// Parses the arguments, runs the command, and returns the exit status
    /// of the tool: usage and profile errors are 2, not ArgumentParser's 64.
    /// Tests pass a configuration directory and a root for session folders
    /// of their own.
    public static func run(_ arguments: [String],
                           configDirectory: URL = ProfileStore.defaultConfigDirectory,
                           sessionRoot: URL = SessionFolder.defaultRoot) async -> Int32 {
        // A closed pipe on stdout or stderr makes writes fail instead of
        // ending the process, so the save goes on.
        signal(SIGPIPE, SIG_IGN)
        do {
            var command = try ScanSnapCommand.parseAsRoot(arguments)
            if var scan = command as? ScanSnapCommand {
                try await scan.run(configDirectory: configDirectory, sessionRoot: sessionRoot)
            } else if var asyncCommand = command as? any AsyncParsableCommand {
                try await asyncCommand.run()
            } else {
                try command.run()
            }
            return ExitStatus.saved.rawValue
        } catch let error as ExitError {
            StandardError.shared.write("scansnap: \(error.message)\n")
            return error.status.rawValue
        } catch let error as SettingsError {
            StandardError.shared.write("scansnap: \(error)\n")
            return ExitStatus.usage.rawValue
        } catch {
            let code = ScanSnapCommand.exitCode(for: error)
            let message = ScanSnapCommand.fullMessage(for: error)
            if code == .success {
                if !message.isEmpty { StandardOutput.shared.write(message + "\n") }
                return 0
            }
            StandardError.shared.write(message + "\n")
            return code == .validationFailure ? ExitStatus.usage.rawValue : code.rawValue
        }
    }
}
