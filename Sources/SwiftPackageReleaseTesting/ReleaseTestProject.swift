import Foundation
import SwiftPackageRelease

/// A temporary checkout with a local bare `origin`, to run a real release setup without publishing anything.
public struct ReleaseTestProject: Sendable {
  /// The temporary directory that holds the checkout and the remote.
  public let directory: URL
  /// The checkout that is released.
  public let root: URL
  public let remote: URL
  public let branch: String
  /// Stands in for GitHub. Releases and assets stay here.
  public let host = SimulatedReleaseHost()
  /// Stands in for the Swift Package Index.
  public let index = SimulatedPackageIndex()
  /// Stands in for the container registries.
  public let containers = SimulatedContainers()
  /// Runs real commands without the global and system Git configuration, and refuses `gh`.
  public let runner: CommandRunner

  /// Creates an empty project whose remote looks like a GitHub repository. Call `remove()` when done.
  public init(branch: String = "master", repository: String = "example/example") throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-project-\(UUID().uuidString)")
    remote = directory.appendingPathComponent("remote.git")
    root = directory.appendingPathComponent("work")
    self.branch = branch
    try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let configuration = directory.appendingPathComponent("gitconfig")
    try "[user]\n\tname = Example\n\temail = example@example.com\n".write(to: configuration, atomically: true, encoding: .utf8)
    runner = IsolatedRunner(configuration: configuration.path)
    let url = "https://github.com/\(repository).git"
    _ = try runner.output("git", ["init", "--quiet", "--bare", "--initial-branch=\(branch)"], in: remote)
    try git("init", "--quiet", "--initial-branch=\(branch)")
    try git("remote", "add", "origin", url)
    try git("config", "url.\(remote.path).insteadOf", url)
  }

  public func remove() {
    try? FileManager.default.removeItem(at: directory)
  }

  /// Writes a file in the checkout, creating its directories.
  public func write(_ path: String, _ content: String) throws {
    let url = try file(path, in: root)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try content.write(to: url, atomically: true, encoding: .utf8)
  }

  /// Copies files of a real project, such as `spr.json` and `CHANGELOG.md`, keeping their relative paths.
  public func copy(_ paths: [String], from source: URL) throws {
    let files = try paths.map { (from: try file($0, in: source), to: try file($0, in: root)) }
    for file in files where !FileManager.default.fileExists(atPath: file.from.path) {
      throw ReleaseError("There is no file \(file.from.path) to copy.")
    }
    for file in files {
      try FileManager.default.createDirectory(at: file.to.deletingLastPathComponent(), withIntermediateDirectories: true)
      if FileManager.default.fileExists(atPath: file.to.path) { try FileManager.default.removeItem(at: file.to) }
      try FileManager.default.copyItem(at: file.from, to: file.to)
    }
  }

  /// Commits every change and pushes the branch to `origin`.
  public func commit(_ message: String = "Commit") throws {
    try git("add", "--all")
    try git("commit", "--quiet", "-m", message)
    try git("push", "--quiet", "--set-upstream", "origin", branch)
    _ = try runner.output("git", ["symbolic-ref", "HEAD", "refs/heads/\(branch)"], in: remote)
  }

  /// Runs Git in the checkout.
  @discardableResult
  public func git(_ arguments: String...) throws -> String {
    try runner.output("git", arguments, in: root)
  }

  /// A file of a tag or a branch as `origin` has it.
  public func remoteFile(_ ref: String, _ path: String) throws -> String {
    let result = try runner.run("git", ["show", "\(ref):\(path)"], in: remote)
    guard result.status == 0 else { throw ReleaseError("There is no \(path) in \(ref) on the remote.") }
    return result.output
  }

  /// Releases the checkout as `spr release` does, with its `spr.json`, and with the simulated services in place of real ones.
  @discardableResult
  public func release(
    bump: Bump? = nil, channel: String? = nil, date: String = "2026/01/01", dryRun: Bool = false, hooks: LifecycleHooks = LifecycleHooks(),
    report: @escaping Reporter = { _ in }
  ) throws -> ReleasePlan {
    try ReleaseWorkflow(
      root: root, configuration: try Configuration.load(from: root), runner: runner, host: host, index: index,
      releaseNotes: SimulatedReleaseNotes(), containers: containers, hooks: hooks, report: report
    ).run(bump: bump, date: date, dryRun: dryRun, channel: channel)
  }

  private func file(_ path: String, in directory: URL) throws -> URL {
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    // Compared without case, since `.GIT` is `.git` on a default macOS volume.
    guard !path.isEmpty, !path.hasPrefix("/"), !components.contains(".."), !components.contains(where: { $0.lowercased() == ".git" })
    else {
      throw ReleaseError("\(path) is not a path inside the project.")
    }
    var url = directory
    for component in components {
      url.appendPathComponent(String(component))
      // A link can lead outside of the directory, so none is followed.
      if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
        throw ReleaseError("\(path) goes through a symbolic link.")
      }
    }
    return url
  }
}

private struct IsolatedRunner: CommandRunner {
  let configuration: String

  func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
    try run(executable, arguments, in: directory, environment: [:])
  }

  func run(_ executable: String, _ arguments: [String], in directory: URL, environment: [String: String]) throws -> CommandResult {
    guard URL(fileURLWithPath: executable).lastPathComponent != "gh" else {
      return CommandResult(status: 1, output: "", error: "A test project does not run gh.")
    }
    let isolated = ["GIT_CONFIG_GLOBAL": configuration, "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0"]
    let variables = environment.merging(isolated) { _, isolated in isolated }
    // Variables such as GIT_DIR, which Git sets for its hooks, would point the commands at another repository.
    let inherited = ProcessInfo.processInfo.environment.keys.filter { $0.hasPrefix("GIT_") && variables[$0] == nil }.sorted()
    guard !inherited.isEmpty else {
      return try ProcessRunner().run(executable, arguments, in: directory, environment: variables)
    }
    let unset = inherited.flatMap { ["-u", $0] }
    return try ProcessRunner().run("env", unset + [executable] + arguments, in: directory, environment: variables)
  }
}
