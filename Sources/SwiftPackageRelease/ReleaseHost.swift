import Foundation

/// Where a release is announced, normally GitHub.
public protocol ReleaseHost: Sendable {
  func createRelease(tag: String, title: String, notes: String) throws
  func releaseExists(tag: String) throws -> Bool
}

/// Creates GitHub Releases with the GitHub CLI, which authenticates with `GH_TOKEN` in Actions.
public struct GitHubCLIHost: ReleaseHost {
  public let runner: CommandRunner
  public let root: URL

  public init(runner: CommandRunner, root: URL) {
    self.runner = runner
    self.root = root
  }

  public func createRelease(tag: String, title: String, notes: String) throws {
    // Notes go through a file, so that their content can never be read as an option.
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("spr-notes-\(UUID().uuidString).md")
    try notes.write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: file) }
    try runner.output("gh", ["release", "create", tag, "--verify-tag", "--title", title, "--notes-file", file.path], in: root)
  }

  public func releaseExists(tag: String) throws -> Bool {
    try runner.run("gh", ["release", "view", tag], in: root).status == 0
  }
}
