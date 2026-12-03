// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCLI

exit(await CLI.run(Array(CommandLine.arguments.dropFirst())))
