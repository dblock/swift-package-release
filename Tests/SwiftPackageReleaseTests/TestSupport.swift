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
    var latest = true
    var prerelease = false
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

  func createRelease(tag: String, title: String, notes: String, latest: Bool, prerelease: Bool) throws {
    if failToCreate { throw ReleaseError("Creating the release failed.") }
    lock.lock()
    storage.append(Release(tag: tag, title: title, notes: notes, latest: latest, prerelease: prerelease))
    lock.unlock()
  }

  func releaseFlags(tag: String) throws -> ReleaseFlags? {
    guard let release = releases.last(where: { $0.tag == tag }) else { return nil }
    return ReleaseFlags(latest: releases.last { $0.latest && !$0.prerelease }?.tag == tag, prerelease: release.prerelease)
  }

  func latestReleaseTag() throws -> String? { releases.last { $0.latest && !$0.prerelease }?.tag }

  /// The tags whose flags were changed, in order.
  var updated: [String] = []

  func updateRelease(tag: String, latest: Bool, prerelease: Bool) throws {
    lock.lock()
    defer { lock.unlock() }
    updated.append(tag)
    for index in storage.indices {
      if storage[index].tag == tag {
        storage[index].latest = latest
        storage[index].prerelease = prerelease
      } else if latest {
        storage[index].latest = false
      }
    }
  }

  /// The tags whose releases were deleted, in order.
  var deleted: [String] = []
  var failToDelete = false

  func publishedReleases() throws -> [HostedRelease] {
    releases.map { HostedRelease(tag: $0.tag, prerelease: $0.prerelease) }
  }

  func deleteRelease(tag: String) throws {
    if failToDelete { throw ReleaseError("Deleting the release failed.") }
    lock.lock()
    storage.removeAll { $0.tag == tag }
    deleted.append(tag)
    lock.unlock()
  }

  /// Forgets the releases, as if creating them had failed, and keeps the assets.
  func removeReleases() {
    lock.lock()
    storage.removeAll()
    lock.unlock()
  }

  func releaseExists(tag: String) throws -> Bool {
    !hidesReleases && releases.contains { $0.tag == tag }
  }

  /// Assets by tag and name, with their SHA-256. Set one before a release to stand for an asset that is already attached.
  var assets: [String: [String: String]] {
    get {
      lock.lock()
      defer { lock.unlock() }
      return assetStorage
    }
    set {
      lock.lock()
      assetStorage = newValue
      lock.unlock()
    }
  }
  private var assetStorage: [String: [String: String]] = [:]
  /// The names of the files attached, in order.
  var uploads: [String] = []
  var failToAttach = false

  func assetNames(tag: String) throws -> [String] { assets[tag].map { Array($0.keys) } ?? [] }

  func attachAssets(tag: String, assets list: [ReleaseAsset], from directory: URL) throws -> [String] {
    if failToAttach { throw ReleaseError("Attaching the assets failed.") }
    var uploaded: [String] = []
    for asset in list {
      let sha256 = try SHA256.file(directory.appendingPathComponent(asset.name)).sha256
      if let existing = assets[tag]?[asset.name] {
        guard existing == sha256 else { throw ReleaseError("The asset \(asset.name) differs.") }
        continue
      }
      assets[tag, default: [:]][asset.name] = sha256
      uploaded.append(asset.name)
    }
    uploads += uploaded
    return uploaded
  }
}

/// A host that only implements what every host must, to check the default of the optional parts.
struct MinimalHost: ReleaseHost {
  func createRelease(tag: String, title: String, notes: String, latest: Bool, prerelease: Bool) throws {}
  func releaseExists(tag: String) throws -> Bool { true }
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

  /// A second clone of the remote, as another contributor would have, that never signs.
  func clone(named name: String = "other") throws -> URL {
    let other = directory.appendingPathComponent(name)
    try git(in: directory, "clone", "--quiet", remote.path, other.path)
    try git(in: other, "config", "user.name", "Other")
    try git(in: other, "config", "user.email", "other@example.com")
    try git(in: other, "config", "commit.gpgsign", "false")
    try git(in: other, "config", "tag.gpgsign", "false")
    return other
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

/// Routes chosen commands to canned results and records every command, and runs the rest, such as `git`, for real.
final class RoutedRunner: CommandRunner, @unchecked Sendable {
  struct Call: Equatable {
    let executable: String
    let arguments: [String]
    /// The contents of the file given with `--body-file`, which is deleted after the call.
    let body: String?
  }

  private let lock = NSLock()
  private var storage: [Call] = []
  private let route: @Sendable (String, [String]) -> CommandResult?

  init(route: @escaping @Sendable (String, [String]) -> CommandResult?) { self.route = route }

  var calls: [Call] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
    guard let result = route(executable, arguments) else { return try ProcessRunner().run(executable, arguments, in: directory) }
    var body: String?
    if let index = arguments.firstIndex(of: "--body-file") { body = try String(contentsOfFile: arguments[index + 1], encoding: .utf8) }
    lock.lock()
    storage.append(Call(executable: executable, arguments: arguments, body: body))
    lock.unlock()
    return result
  }

  static func ok(_ output: String = "") -> CommandResult { CommandResult(status: 0, output: output, error: "") }
  static func failure(_ error: String = "boom") -> CommandResult { CommandResult(status: 1, output: "", error: error) }
}

/// A package index that records requests.
final class FakeIndex: PackageIndex, @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [PackageRepository] = []
  var status = PackageIndexStatus.unknown
  var acknowledged = true
  var failure: ReleaseError?
  var submitFailure: ReleaseError?

  var submissions: [PackageRepository] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  func status(of repository: PackageRepository) throws -> PackageIndexStatus {
    if let failure { throw failure }
    return status
  }

  /// The looks that miss the tag before one finds it.
  var missedLooks = 0
  private var looked: [String] = []

  var looks: [String] {
    lock.lock()
    defer { lock.unlock() }
    return looked
  }

  func shows(tag: String, of repository: PackageRepository) throws -> Bool {
    lock.lock()
    defer { lock.unlock() }
    looked.append(tag)
    return looked.count > missedLooks
  }

  func submit(_ repository: PackageRepository) throws -> PackageSubmission {
    if let submitFailure { throw submitFailure }
    lock.lock()
    storage.append(repository)
    lock.unlock()
    return PackageSubmission(url: "https://github.com/SwiftPackageIndex/PackageList/issues/1", acknowledged: acknowledged)
  }
}

extension TestRepository {
  /// Makes the checkout's remote look like a GitHub repository, while fetches and pushes still go to the local bare remote.
  func pretendToBeOnGitHub(_ url: String = "https://github.com/example/example.git") throws {
    try gitWork("config", "remote.origin.url", url)
    try gitWork("config", "url.\(remote.path).insteadOf", url)
  }
}

extension Fetcher {
  /// Collects what a fetcher hands over, for tests.
  func artifacts(matching: (String) -> Bool) throws -> [FetchedFile] {
    var files: [FetchedFile] = []
    try artifacts(matching: matching) { files.append($0) }
    return files
  }

  func releaseAssets(tag: String, matching: (String) -> Bool) throws -> [FetchedFile] {
    var files: [FetchedFile] = []
    try releaseAssets(tag: tag, matching: matching) { files.append($0) }
    return files
  }
}

/// Fetches canned files and records what was asked for.
final class FakeFetcher: Fetcher, @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []
  var artifactFiles: [FetchedFile] = []
  var releaseFiles: [FetchedFile] = []
  var urlData = Data()

  var calls: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  private func record(_ call: String) {
    lock.lock()
    storage.append(call)
    lock.unlock()
  }

  func artifacts(matching: (String) -> Bool, each: (FetchedFile) throws -> Void) throws {
    record("artifacts")
    for file in artifactFiles where matching(file.name) { try each(file) }
  }

  func releaseAssets(tag: String, matching: (String) -> Bool, each: (FetchedFile) throws -> Void) throws {
    record("release \(tag)")
    for file in releaseFiles where matching(file.name) { try each(file) }
  }

  func file(at url: URL) throws -> Data {
    record("url \(url.absoluteString)")
    return urlData
  }
}
