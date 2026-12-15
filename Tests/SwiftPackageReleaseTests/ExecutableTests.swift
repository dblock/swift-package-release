import Foundation
import Testing

@testable import SwiftPackageRelease

/// Runs the built `spr` executable, as a user or a workflow would.
@Suite struct ExecutableTests {
  private static var executable: URL {
    // Tests/SwiftPackageReleaseTests/ExecutableTests.swift -> the package root.
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return root.appendingPathComponent(".build/debug/spr")
  }

  private func run(_ arguments: [String], in directory: URL) throws -> CommandResult {
    try ProcessRunner().run(Self.executable.path, arguments, in: directory)
  }

  @Test func executableIsBuilt() {
    #expect(FileManager.default.isExecutableFile(atPath: Self.executable.path))
  }

  @Test func printsTheVersion() throws {
    let result = try run(["--version"], in: FileManager.default.temporaryDirectory)
    #expect(result.status == 0)
    #expect(result.output == "spr \(toolVersion)\n")
  }

  @Test func exitsWithUsageStatusOnBadUsage() throws {
    let result = try run(["bogus"], in: FileManager.default.temporaryDirectory)
    #expect(result.status == 64)
    #expect(result.error.hasPrefix("Unknown command bogus."))
    #expect(result.output.isEmpty)
  }

  @Test func checksAReleaseInARealCheckout() throws {
    let repository = try TestRepository(configuration: #"{ "githubRelease": false }"#)
    defer { repository.remove() }
    let version = try run(["version"], in: repository.work)
    #expect(version.output == "1.2.0\n")
    let dryRun = try run(["release", "--dry-run"], in: repository.work)
    #expect(dryRun.status == 0)
    #expect(dryRun.output.contains("Releasing 1.3.0 as tag 1.3.0"))
    let failure = try run(["release", "major", "--dry-run", "--directory", repository.directory.path], in: repository.work)
    #expect(failure.status == 1)
  }

  @Test func releasesInARealCheckout() throws {
    let repository = try TestRepository(configuration: #"{ "githubRelease": false }"#)
    defer { repository.remove() }
    let result = try run(["release", "--date", "2026/12/15"], in: repository.work)
    #expect(result.status == 0)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") != nil)
  }
}
