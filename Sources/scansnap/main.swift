import Foundation
import ScanSnapCLI

exit(await CLI.run(Array(CommandLine.arguments.dropFirst())))
