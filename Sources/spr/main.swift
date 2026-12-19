import Foundation
import SwiftPackageRelease

/// Writes a line unbuffered, so that the lines keep their order with the commands' output when it goes to a file, as in the attesting
/// workflow. A reader that went away, such as `grep -q`, is ignored, as `print` ignores it, instead of raising an exception.
func write(_ line: String, to handle: FileHandle) {
  try? handle.write(contentsOf: Data((line + "\n").utf8))
}

let status = CLI.run(
  arguments: Array(CommandLine.arguments.dropFirst()),
  directory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
  output: { write($0, to: .standardOutput) },
  errorOutput: { write($0, to: .standardError) }
)
exit(status)
