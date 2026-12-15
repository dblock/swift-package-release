import Foundation
import SwiftPackageRelease

let status = CLI.run(
  arguments: Array(CommandLine.arguments.dropFirst()),
  directory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
  output: { print($0) },
  errorOutput: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
)
exit(status)
