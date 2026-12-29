import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct CLITests {
  struct Result {
    let status: Int32
    let output: String
    let error: String
  }

  private func run(
    _ arguments: [String], in directory: URL, runner: CommandRunner = ProcessRunner(),
    // Without GITHUB_ACTIONS, so that no test reads repository rules from GitHub when the suite runs there.
    environment: [String: String] = ProcessInfo.processInfo.environment.filter { $0.key != "GITHUB_ACTIONS" }
  ) -> Result {
    let output = Capture()
    let error = Capture()
    let status = CLI.run(
      arguments: arguments, directory: directory, runner: runner,
      now: Date(timeIntervalSince1970: 1_797_336_000),  // Midday on 2026-12-15 UTC.
      environment: environment, output: output.reporter, errorOutput: error.reporter)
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
    ["bogus"], ["--bogus"], ["version", "extra"], ["channel"],
    ["channel", "next", "extra"], ["release", "1.0.0", "extra"], ["release", "huge"], ["release", "--date"],
    ["release", "--root"],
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
    let repository = try TestRepository(configuration: #"{ "destinations": [] }"#)
    defer { repository.remove() }
    let result = run(["release", "minor"], in: repository.work)
    #expect(result.status == 0)
    #expect(result.output.contains("Released 1.3.0."))
    #expect(try repository.read("CHANGELOG.md").contains("## 1.3.0 (2026/12/15)"))
  }

  // The clock of the tests reads 12:00 UTC, which is already the next day 14 hours ahead.
  @Test(arguments: [("", "2026/12/15"), (#", "timezone": "Pacific/Kiritimati""#, "2026/12/16")])
  func datesTheReleaseInTheConfiguredTimeZone(_ setting: String, _ date: String) throws {
    let repository = try TestRepository(configuration: #"{ "destinations": []\#(setting) }"#)
    defer { repository.remove() }
    let result = run(["release", "1.3.0"], in: repository.work)
    #expect(result.status == 0)
    #expect(try repository.read("CHANGELOG.md").contains("## 1.3.0 (\(date))"))
  }

  @Test func usesTheGivenDateAndDirectory() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [] }"#)
    defer { repository.remove() }
    let result = run(["--root", repository.work.path, "release", "1.3.0", "--date", "2030/01/02"], in: nowhere)
    #expect(result.status == 0)
    #expect(try repository.read("CHANGELOG.md").contains("## 1.3.0 (2030/01/02)"))
  }

  @Test func usesARelativeDirectory() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let result = run(["--root", "work", "version"], in: repository.directory)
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

  @Test func generatesGitHubReleaseNotesFromTheConfiguredRemote() throws {
    let repository = try TestRepository(configuration: #"{ "changelog-format": "github-release-notes" }"#)
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub("git@github.com:example/notes.git")
    let gh = ScriptedRunner()
    struct Mixed: CommandRunner {
      let gh: ScriptedRunner
      func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
        guard executable == "gh" else { return try ProcessRunner().run(executable, arguments, in: directory) }
        _ = try gh.run(executable, arguments, in: directory)
        return CommandResult(status: 0, output: arguments.first == "api" ? "* Added a thing by @dev\n" : "", error: "")
      }
    }
    let result = run(["release", "minor", "--dry-run"], in: repository.work, runner: Mixed(gh: gh))
    #expect(result.status == 0)
    #expect(gh.calls.map { Array($0.arguments.prefix(4)) } == [["api", "--method", "POST", "repos/example/notes/releases/generate-notes"]])
    #expect(result.output.hasSuffix("Dry run: nothing was changed.\n* Added a thing by @dev"))
  }

  @Test func requiresAGitHubRemoteForGitHubReleaseNotes() throws {
    let repository = try TestRepository(configuration: #"{ "changelog-format": "github-release-notes" }"#)
    defer { repository.remove() }
    let result = run(["release", "minor", "--dry-run"], in: repository.work)
    #expect(result.status == 1)
    #expect(result.error == "The github-release-notes changelog format needs a GitHub remote, and origin is not one.")
  }

  @Test func attestsWithADirectory() throws {
    let repository = try TestRepository(files: [".gitignore": ".build/\n"], configuration: ReleaseAssetsTests.configuration)
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let handoff = repository.directory.appendingPathComponent("handoff")
    try FileManager.default.createDirectory(at: handoff, withIntermediateDirectories: true)
    let result = run(
      ["release", "--dry-run", "--attestations", "build-provenance", "--attestation-directory", "handoff", "--root", "work"],
      in: repository.directory)
    #expect(result.status == 0, "\(result.error)")
    #expect(result.output.contains("Before the tag, the assets and their inventory would be attested, and the attestations checked."))
  }

  @Test func checksTheAttestationDirectory() throws {
    let repository = try TestRepository(files: [".gitignore": ".build/\n"], configuration: ReleaseAssetsTests.configuration)
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let result = run(
      ["release", "--dry-run", "--attestations", "build-provenance", "--attestation-directory", "missing"], in: repository.work)
    #expect(result.status == 1)
    #expect(result.error == "The attestation directory \(repository.work.appendingPathComponent("missing").path) does not exist.")
  }

  /// Releases with --attestations through a handoff that a thread answers, and returns the `gh` calls.
  private func attestedRelease(_ extra: [String], environment: [String: String], remote: String?) throws -> (Result, [[String]]) {
    let repository = try TestRepository(
      files: [".gitignore": ".build/\n"],
      configuration:
        #"{ "destinations": ["github"], "assets": [".build/a.zip"], "package-command": ["sh", "-c", "mkdir -p .build && echo a > .build/a.zip"], "artifact-check-command": ["true"] }"#
    )
    defer { repository.remove() }
    if let remote { try repository.pretendToBeOnGitHub(remote) }
    let handoff = repository.directory.appendingPathComponent("handoff")
    try FileManager.default.createDirectory(at: handoff, withIntermediateDirectories: true)
    Thread.detachNewThread {
      let ready = handoff.appendingPathComponent(WorkflowAttester.ready).path
      for _ in 0..<3000 where !FileManager.default.fileExists(atPath: ready) { Thread.sleep(forTimeInterval: 0.01) }
      FileManager.default.createFile(atPath: handoff.appendingPathComponent(WorkflowAttester.attested).path, contents: nil)
    }
    let gh = ScriptedRunner()
    struct Mixed: CommandRunner {
      let gh: ScriptedRunner
      func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
        guard executable == "gh" else { return try ProcessRunner().run(executable, arguments, in: directory) }
        _ = try gh.run(executable, arguments, in: directory)
        // Creating the GitHub Release fails, after the attestations that the test is about.
        return CommandResult(status: arguments.first == "release" ? 1 : 0, output: "", error: "")
      }
    }
    let result = run(
      ["release", "--attestations", "build-provenance", "--attestation-directory", handoff.path] + extra, in: repository.work,
      runner: Mixed(gh: gh), environment: environment)
    // The release stops at the GitHub Release, and keeps its copies of the assets.
    if let line = result.output.split(separator: "\n").first(where: { $0.hasPrefix("The retained assets are in ") }) {
      try? FileManager.default.removeItem(atPath: String(line.dropFirst("The retained assets are in ".count).dropLast()))
    }
    return (result, gh.calls.map(\.arguments).filter { $0.first == "attestation" })
  }

  @Test func attestsForTheWorkflowRepositoryFirst() throws {
    let (result, calls) = try attestedRelease(
      ["--attestation-signer", "dblock/swift-package-release"], environment: ["GITHUB_REPOSITORY": "example/from-env"],
      remote: "git@github.com:example/from-remote.git")
    #expect(calls.count == 2, "\(result.error)")
    #expect(calls.allSatisfy { Array($0.dropFirst(3)) == ["--repo", "example/from-env", "--signer-repo", "dblock/swift-package-release"] })
  }

  @Test func attestsForTheRemoteOutsideAWorkflow() throws {
    let (result, calls) = try attestedRelease([], environment: [:], remote: "git@github.com:example/from-remote.git")
    #expect(calls.count == 2, "\(result.error)")
    #expect(calls.allSatisfy { Array($0.dropFirst(3)) == ["--repo", "example/from-remote"] })
  }

  @Test func attestsOnlyForAGitHubRepository() throws {
    let (result, calls) = try attestedRelease([], environment: [:], remote: nil)
    #expect(result.status == 1)
    #expect(result.error == "Attestations need a GitHub repository, and origin is not one.")
    #expect(calls.isEmpty)
  }

  @Test(arguments: [
    (["release", "--attestation-signer", "o/n"], "--attestation-directory and --attestation-signer need --attestations."),
    (
      ["release", "--attestation-directory", "d"], "--attestation-directory and --attestation-signer need --attestations."
    ),
    (
      ["release", "--attestations", "build-provenance"],
      "--attestations needs --attestation-directory, through which a workflow step attests."
    ),
    (
      ["version", "--attestations", "build-provenance"],
      "--attestations and --attestation-signer are options of release and containers."
    ),
    (
      ["version", "--attestation-signer", "o/n"],
      "--attestations and --attestation-signer are options of release and containers."
    ),
    (
      ["release", "--attestations", "slsa"],
      "--attestations takes build-provenance and sbom, separated by commas or spaces, and not \"slsa\"."
    ),
    (["release", "--attestations", ""], "--attestations takes build-provenance and sbom, separated by commas or spaces, and not \"\"."),
    (["release", "--attestations", ","], "--attestations takes build-provenance and sbom, separated by commas or spaces, and not \",\"."),
    (
      ["containers", "1.0.0", "--attestations", "build-provenance", "--attestation-directory", "d"],
      "--attestation-directory is an option of release."
    ),
    (["release", "--attestation-signer"], "--attestation-signer needs a value."),
    (["release", "--attestations"], "--attestations needs a value."),
    (["release", "--attestation-directory"], "--attestation-directory needs a value."),
  ])
  func refusesAttestationOptionsThatCannotBeUsed(_ arguments: [String], _ message: String) {
    let result = run(arguments, in: nowhere)
    #expect(result.status == 64)
    #expect(result.error.hasPrefix(message))
  }

  @Test func takesSeparatedAttestationKinds() throws {
    let repository = try TestRepository(files: [".gitignore": ".build/\n"], configuration: ReleaseAssetsTests.configuration)
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    try FileManager.default.createDirectory(at: repository.directory.appendingPathComponent("handoff"), withIntermediateDirectories: true)
    let result = run(
      ["release", "--dry-run", "--attestations", "build-provenance,\nbuild-provenance", "--attestation-directory", "../handoff"],
      in: repository.work)
    #expect(result.status == 0, "\(result.error)")
  }

  /// The `sbom` kind signs the SBOM of the configuration, so it stops before anything changes without one.
  @Test(arguments: ["sbom", "build-provenance sbom", "sbom,build-provenance"])
  func needsAnSBOMForTheSBOMKind(_ kinds: String) throws {
    let repository = try TestRepository(files: [".gitignore": ".build/\n"], configuration: ReleaseAssetsTests.configuration)
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    try FileManager.default.createDirectory(at: repository.directory.appendingPathComponent("handoff"), withIntermediateDirectories: true)
    let result = run(
      ["release", "--dry-run", "--attestations", kinds, "--attestation-directory", "../handoff"], in: repository.work)
    #expect(result.status == 1)
    #expect(
      result.error == "The sbom attestation needs the sbom key in spr.json, which names or generates the SBOM of the release.")
  }

  // MARK: Failures

  @Test func reportsReleaseFailuresWithStatusOne() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.write("untracked.txt", "x")
    let result = run(["release", "--dry-run"], in: repository.work)
    #expect(result.status == 1)
    #expect(result.error == "The checkout has uncommitted changes (1 path):\n  ?? untracked.txt")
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

@Suite struct IndexCommandTests {
  private func run(_ arguments: [String], in repository: TestRepository, route: @escaping @Sendable (String, [String]) -> CommandResult?)
    -> (Int32, String, String, RoutedRunner)
  {
    let runner = RoutedRunner(route: route)
    let output = Capture()
    let error = Capture()
    let status = CLI.run(
      arguments: arguments, directory: repository.work, runner: runner, indexAttempts: 1, indexInterval: 0, output: output.reporter,
      errorOutput: error.reporter)
    return (status, output.text, error.text, runner)
  }

  private func route(page: String = "404", existing: String = "") -> @Sendable (String, [String]) -> CommandResult? {
    { executable, arguments in
      if executable == "curl", arguments.contains("--write-out") { return RoutedRunner.ok(page) }
      if executable == "curl" { return RoutedRunner.ok("[]") }
      if executable == "gh", arguments.starts(with: ["issue", "list"]) { return RoutedRunner.ok(existing) }
      if executable == "gh", arguments.starts(with: ["issue", "create"]) {
        return RoutedRunner.ok("https://github.com/SwiftPackageIndex/PackageList/issues/3")
      }
      if executable == "gh", arguments.starts(with: ["issue", "view"]) { return RoutedRunner.ok("An automated check is validating it.") }
      return nil
    }
  }

  @Test func showsAnIndexedPackage() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let result = run(["index"], in: repository, route: route(page: "200"))
    #expect(result.0 == 0)
    #expect(result.1 == "Indexed: https://swiftpackageindex.com/example/example")
  }

  @Test func showsAnOpenRequest() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let result = run(["index"], in: repository, route: route(existing: "https://github.com/SwiftPackageIndex/PackageList/issues/2"))
    #expect(
      result.1
        == "A request to list https://github.com/example/example.git is open: https://github.com/SwiftPackageIndex/PackageList/issues/2")
  }

  @Test func asksToListAnUnlistedPackage() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let result = run(["index"], in: repository, route: route())
    #expect(result.0 == 0)
    #expect(
      result.1
        == "Asked the Swift Package Index to list https://github.com/example/example.git: https://github.com/SwiftPackageIndex/PackageList/issues/3"
    )
    #expect(result.3.calls.contains { $0.arguments.starts(with: ["issue", "create"]) })
  }

  @Test func aDryRunDoesNotAsk() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let result = run(["index", "--dry-run"], in: repository, route: route())
    #expect(result.1.hasPrefix("Not listed. Without --dry-run, this would ask"))
    #expect(
      result.1.contains(
        "To do it by hand instead, open: https://github.com/SwiftPackageIndex/PackageList/issues/new?template=add_package.yml"))
    #expect(!result.3.calls.contains { $0.arguments.starts(with: ["issue", "create"]) })
  }

  @Test func offersAPrefilledLinkWhenAskingFails() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let result = run(["index"], in: repository) { executable, arguments in
      if executable == "gh", arguments.starts(with: ["issue", "create"]) {
        return RoutedRunner.failure("Resource not accessible by integration")
      }
      return route()(executable, arguments)
    }
    #expect(result.0 == 1)
    #expect(
      result.1.contains(
        "To list it by hand instead, open: https://github.com/SwiftPackageIndex/PackageList/issues/new?template=add_package.yml"))
    #expect(result.2.contains("Resource not accessible by integration"))
  }

  @Test func rejectsARemoteThatIsNotOnGitHub() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let result = run(["index"], in: repository, route: route())
    #expect(result.0 == 1)
    #expect(result.2 == "origin is not a GitHub repository.")
  }

  @Test func rejectsArguments() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    #expect(run(["index", "extra"], in: repository, route: route()).0 == 64)
  }
}
