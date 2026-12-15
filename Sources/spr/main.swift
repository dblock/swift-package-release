import Foundation
import SwiftPackageRelease

if CommandLine.arguments.dropFirst().contains("--version") {
  print("spr \(toolVersion)")
} else {
  FileHandle.standardError.write(Data("spr: not implemented yet.\n".utf8))
  exit(1)
}
