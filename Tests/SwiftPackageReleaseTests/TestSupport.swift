import Foundation

@testable import SwiftPackageRelease

/// Collects lines reported by the code under test.
final class Capture: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []

  var lines: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  var text: String { lines.joined(separator: "\n") }

  var reporter: Reporter {
    { [self] line in
      lock.lock()
      storage.append(line)
      lock.unlock()
    }
  }
}

/// A host that records what would have been announced, and can be told to fail.
final class FakeHost: ReleaseHost, @unchecked Sendable {
  struct Release: Equatable {
    let tag: String
    let title: String
    let notes: String
  }

  private let lock = NSLock()
  private var storage: [Release] = []
  var failToCreate = false
  var hidesReleases = false

  var releases: [Release] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  func createRelease(tag: String, title: String, notes: String) throws {
    if failToCreate { throw ReleaseError("Creating the release failed.") }
    lock.lock()
    storage.append(Release(tag: tag, title: title, notes: notes))
    lock.unlock()
  }

  func releaseExists(tag: String) throws -> Bool {
    !hidesReleases && releases.contains { $0.tag == tag }
  }
}

/// Runs real commands, except those a test wants to fail or observe.
struct SelectiveRunner: CommandRunner {
  var failing: @Sendable ([String]) -> Bool = { _ in false }
  var failureMessage = "simulated failure"

  func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
    if failing([executable] + arguments) {
      return CommandResult(status: 1, output: "", error: failureMessage)
    }
    return try ProcessRunner().run(executable, arguments, in: directory)
  }
}

/// Returns scripted results and records the calls, for code that would otherwise call the network.
final class ScriptedRunner: CommandRunner, @unchecked Sendable {
  struct Call: Equatable {
    let executable: String
    let arguments: [String]
    let notes: String?
  }

  private let lock = NSLock()
  private var storage: [Call] = []
  var status: Int32 = 0

  var calls: [Call] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
    // The notes file is deleted after the call, so read it now.
    var notes: String?
    if let index = arguments.firstIndex(of: "--notes-file") {
      notes = try String(contentsOfFile: arguments[index + 1], encoding: .utf8)
    }
    lock.lock()
    storage.append(Call(executable: executable, arguments: arguments, notes: notes))
    lock.unlock()
    return CommandResult(status: status, output: "", error: status == 0 ? "" : "boom")
  }
}

/// A checkout with a local bare remote, on `master`, with one commit that is pushed.
struct TestRepository {
  let directory: URL
  let remote: URL
  let work: URL

  static let changelog = """
    # Changelog

    ## 1.3.0 (Next)

    - Added a thing.
    - Your contribution here.

    ## 1.2.0 (2026/01/01)

    - Old thing.

    """

  init(
    changelog: String = TestRepository.changelog,
    files: [String: String] = [:],
    configuration: String? = nil,
    tags: [String] = ["1.2.0"]
  ) throws {
    let fileManager = FileManager.default
    directory = fileManager.temporaryDirectory.appendingPathComponent("spr-test-\(UUID().uuidString)")
    remote = directory.appendingPathComponent("remote.git")
    work = directory.appendingPathComponent("work")
    try fileManager.createDirectory(at: remote, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
    try git(in: remote, "init", "--quiet", "--bare", "--initial-branch=master")
    try git(in: work, "init", "--quiet", "--initial-branch=master")
    try git(in: work, "config", "user.name", "Test")
    try git(in: work, "config", "user.email", "test@example.com")
    try git(in: work, "config", "commit.gpgsign", "false")
    try git(in: work, "config", "tag.gpgsign", "false")
    try git(in: work, "remote", "add", "origin", remote.path)
    try write("CHANGELOG.md", changelog)
    if let configuration { try write(Configuration.fileName, configuration) }
    for (path, content) in files { try write(path, content) }
    try git(in: work, "add", "--all")
    try git(in: work, "commit", "--quiet", "-m", "Initial commit")
    for tag in tags { try git(in: work, "tag", tag) }
    try git(in: work, "push", "--quiet", "origin", "master", "--tags")
    try git(in: work, "branch", "--quiet", "--set-upstream-to=origin/master")
    // Make the remote HEAD resolve to master, as it does for a repository created on GitHub.
    try git(in: remote, "symbolic-ref", "HEAD", "refs/heads/master")
  }

  var git: Git { Git(runner: ProcessRunner(), root: work) }

  func write(_ path: String, _ content: String) throws {
    let url = work.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try content.write(to: url, atomically: true, encoding: .utf8)
  }

  func read(_ path: String) throws -> String {
    try String(contentsOf: work.appendingPathComponent(path), encoding: .utf8)
  }

  func commit(_ message: String, push: Bool = true) throws {
    try git(in: work, "add", "--all")
    try git(in: work, "commit", "--quiet", "-m", message)
    if push { try git(in: work, "push", "--quiet", "origin", "master") }
  }

  /// Runs git in a directory, for set-up and for reading state the code under test must not be trusted to report.
  @discardableResult
  func git(in directory: URL, _ arguments: String...) throws -> String {
    try ProcessRunner().output("git", arguments, in: directory)
  }

  @discardableResult
  func gitWork(_ arguments: String...) throws -> String {
    try ProcessRunner().output("git", arguments, in: work)
  }

  @discardableResult
  func gitRemote(_ arguments: String...) throws -> String {
    try ProcessRunner().output("git", arguments, in: remote)
  }

  func workflow(
    configuration: Configuration? = nil,
    host: ReleaseHost? = FakeHost(),
    runner: CommandRunner = ProcessRunner(),
    capture: Capture = Capture()
  ) throws -> ReleaseWorkflow {
    ReleaseWorkflow(
      root: work, configuration: try configuration ?? Configuration.load(from: work), runner: runner, host: host, report: capture.reporter)
  }

  func remove() {
    try? FileManager.default.removeItem(at: directory)
  }
}

/// The `ReleaseError` a closure throws, or nil when it does not throw one. `#expect(throws:)` only returns the error from Swift 6.1.
func thrownError(_ body: () throws -> Void) -> ReleaseError? {
  do {
    try body()
    return nil
  } catch {
    return error as? ReleaseError
  }
}
