import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct CLITests {
  struct Result {
    let status: Int32
    let output: String
    let error: String
  }

  private func run(_ arguments: [String], in directory: URL, runner: CommandRunner = ProcessRunner()) -> Result {
    let output = Capture()
    let error = Capture()
    let status = CLI.run(
      arguments: arguments, directory: directory, runner: runner,
      now: Date(timeIntervalSince1970: 1_797_336_000),  // Midday on 2026-12-15 UTC, so the same date in every time zone.
      output: output.reporter, errorOutput: error.reporter)
    return Result(status: status, output: output.text, error: error.text)
  }

  private let nowhere = FileManager.default.temporaryDirectory

  // MARK: Help and usage

  @Test func printsTheVersion() {
    let result = run(["--version"], in: nowhere)
    #expect(result.status == 0)
    #expect(result.output == "spr \(toolVersion)")
  }

  @Test(arguments: ["--help", "-h", "help"])
  func printsHelp(_ argument: String) {
    let result = run([argument], in: nowhere)
    #expect(result.status == 0)
    #expect(result.output.hasPrefix("Usage: spr <command> [options]"))
  }

  @Test func requiresACommand() {
    let result = run([], in: nowhere)
    #expect(result.status == 64)
    #expect(result.error.hasPrefix("Usage: spr"))
  }

  @Test(arguments: [
    ["bogus"], ["--bogus"], ["version", "extra"], ["release", "1.0.0", "extra"], ["release", "huge"], ["release", "--date"],
    ["release", "--directory"],
    ["release", "--date", "yesterday"], ["release", "--date", "2026-12-15"], ["release", "--date", "2026/1/5"],
  ])
  func rejectsBadUsage(_ arguments: [String]) {
    let result = run(arguments, in: nowhere)
    #expect(result.status == 64)
    #expect(!result.error.isEmpty)
    #expect(result.output.isEmpty)
  }

  // MARK: Commands

  @Test func printsTheLatestVersion() throws {
    let repository = try TestRepository(tags: ["1.2.0", "1.10.0"])
    defer { repository.remove() }
    let result = run(["version"], in: repository.work)
    #expect(result.status == 0)
    #expect(result.output == "1.10.0")
  }

  @Test func printsWhenThereAreNoReleases() throws {
    let repository = try TestRepository(tags: [])
    defer { repository.remove() }
    #expect(run(["version"], in: repository.work).output == "No releases yet.")
  }

  @Test func releasesWithADryRun() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let result = run(["release", "--dry-run"], in: repository.work)
    #expect(result.status == 0)
    #expect(result.output.contains("Releasing 1.3.0 as tag 1.3.0 from master, after 1.2.0."))
    #expect(try repository.git.isClean())
  }

  @Test func releasesForReal() throws {
    let repository = try TestRepository(configuration: #"{ "githubRelease": false }"#)
    defer { repository.remove() }
    let result = run(["release", "minor"], in: repository.work)
    #expect(result.status == 0)
    #expect(result.output.contains("Released 1.3.0."))
    #expect(try repository.read("CHANGELOG.md").contains("## 1.3.0 (2026/12/15)"))
  }

  @Test func usesTheGivenDateAndDirectory() throws {
    let repository = try TestRepository(configuration: #"{ "githubRelease": false }"#)
    defer { repository.remove() }
    let result = run(["--directory", repository.work.path, "release", "1.3.0", "--date", "2030/01/02"], in: nowhere)
    #expect(result.status == 0)
    #expect(try repository.read("CHANGELOG.md").contains("## 1.3.0 (2030/01/02)"))
  }

  @Test func usesARelativeDirectory() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let result = run(["--directory", "work", "version"], in: repository.directory)
    #expect(result.status == 0)
    #expect(result.output == "1.2.0")
  }

  @Test func createsGitHubReleasesWithTheGitHubCLI() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let gh = ScriptedRunner()
    struct Mixed: CommandRunner {
      let gh: ScriptedRunner
      func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
        executable == "gh"
          ? try gh.run(executable, arguments, in: directory) : try ProcessRunner().run(executable, arguments, in: directory)
      }
    }
    let result = run(["release"], in: repository.work, runner: Mixed(gh: gh))
    #expect(result.status == 0)
    #expect(gh.calls.map { Array($0.arguments.prefix(3)) } == [["release", "create", "1.3.0"], ["release", "view", "1.3.0"]])
    #expect(gh.calls.first?.notes == "- Added a thing.")
  }

  // MARK: Failures

  @Test func reportsReleaseFailuresWithStatusOne() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.write("untracked.txt", "x")
    let result = run(["release", "--dry-run"], in: repository.work)
    #expect(result.status == 1)
    #expect(result.error == "The checkout has uncommitted changes.")
  }

  @Test func reportsAnInvalidConfiguration() throws {
    let repository = try TestRepository(configuration: #"{ "nope": 1 }"#)
    defer { repository.remove() }
    let result = run(["version"], in: repository.work)
    #expect(result.status == 1)
    #expect(result.error == "Invalid spr.json: unknown key \"nope\".")
  }

  @Test func reportsAMissingRepository() {
    let result = run(["version"], in: FileManager.default.temporaryDirectory.appendingPathComponent("spr-missing-\(UUID().uuidString)"))
    #expect(result.status == 1)
    #expect(!result.error.isEmpty)
  }
}
