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

  /// The pull requests that were opened, in order, and the state of each.
  var proposals: [PullRequestProposal] = []
  var pullRequests: [(branch: String, pullRequest: HostedPullRequest)] = []
  var failToOpen = false

  func pullRequests(from branch: String) throws -> [HostedPullRequest] {
    pullRequests.filter { $0.branch == branch }.map(\.pullRequest).reversed()
  }

  func createPullRequest(_ proposal: PullRequestProposal) throws -> HostedPullRequest {
    if failToOpen { throw ReleaseError("Opening the pull request failed.") }
    proposals.append(proposal)
    return add(.open, from: proposal.branch, base: proposal.base)
  }

  @discardableResult
  func add(_ state: HostedPullRequest.State, from branch: String, base: String = "master") -> HostedPullRequest {
    let url = "https://github.com/test/package/pull/\(pullRequests.count + 1)"
    let opened = HostedPullRequest(url: url, base: base, state: state)
    pullRequests.append((branch, opened))
    return opened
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
    var contents = ["CHANGELOG.md": changelog]
    if let configuration { contents[Configuration.fileName] = configuration }
    contents.merge(files) { $1 }
    let template = try Templates.shared.directory(files: contents, tags: tags)

    directory = Self.temporaryDirectory()
    remote = directory.appendingPathComponent("remote.git")
    work = directory.appendingPathComponent("work")
    try FileManager.default.copyItem(at: template, to: directory)
    // The remote is recorded by its path, which the copy must point at its own.
    let gitConfiguration = work.appendingPathComponent(".git/config")
    try String(contentsOf: gitConfiguration, encoding: .utf8)
      .replacingOccurrences(of: template.path, with: directory.path)
      .write(to: gitConfiguration, atomically: true, encoding: .utf8)
  }

  private static func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("spr-test-\(UUID().uuidString)")
  }

  /// Creates a repository once for each set of files and tags, for tests to copy. Creating one takes many commands, which are slow
  /// on macOS.
  private final class Templates: @unchecked Sendable {
    private struct Key: Hashable {
      let files: [String: String]
      let tags: [String]
    }

    static let shared = Templates()

    /// Holds every template, and is removed when the tests exit.
    private static let root: URL = {
      atexit { try? FileManager.default.removeItem(at: Templates.root) }
      return FileManager.default.temporaryDirectory.appendingPathComponent("spr-templates-\(UUID().uuidString)")
    }()

    private let lock = NSLock()
    private var directories: [Key: URL] = [:]

    func directory(files: [String: String], tags: [String]) throws -> URL {
      lock.lock()
      defer { lock.unlock() }
      let key = Key(files: files, tags: tags)
      if let directory = directories[key] { return directory }
      let directory = Self.root.appendingPathComponent(UUID().uuidString)
      try create(in: directory, files: files, tags: tags)
      directories[key] = directory
      return directory
    }

    private func create(in directory: URL, files: [String: String], tags: [String]) throws {
      let remote = directory.appendingPathComponent("remote.git")
      let work = directory.appendingPathComponent("work")
      try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
      func git(_ directory: URL, _ arguments: String...) throws {
        _ = try ProcessRunner().output("git", arguments, in: directory)
      }
      try git(remote, "init", "--quiet", "--bare", "--initial-branch=master")
      try git(work, "init", "--quiet", "--initial-branch=master")
      try git(work, "config", "user.name", "Test")
      try git(work, "config", "user.email", "test@example.com")
      try git(work, "config", "commit.gpgsign", "false")
      try git(work, "config", "tag.gpgsign", "false")
      try git(work, "remote", "add", "origin", remote.path)
      for (path, content) in files {
        let url = work.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
      }
      try git(work, "add", "--all")
      try git(work, "commit", "--quiet", "-m", "Initial commit")
      for tag in tags { try git(work, "tag", tag) }
      try git(work, "push", "--quiet", "origin", "master", "--tags")
      try git(work, "branch", "--quiet", "--set-upstream-to=origin/master")
      // Make the remote HEAD resolve to master, as it does for a repository created on GitHub.
      try git(remote, "symbolic-ref", "HEAD", "refs/heads/master")
    }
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
