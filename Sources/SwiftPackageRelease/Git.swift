import Foundation

/// The Git operations a release needs, over the command line `git`.
public struct Git: Sendable {
  public let runner: CommandRunner
  public let root: URL

  public init(runner: CommandRunner, root: URL) {
    self.runner = runner
    self.root = root
  }

  @discardableResult
  public func run(_ arguments: [String]) throws -> String {
    try runner.output("git", arguments, in: root)
  }

  public func head() throws -> String { try run(["rev-parse", "HEAD"]) }

  public func currentBranch() throws -> String {
    let branch = try run(["rev-parse", "--abbrev-ref", "HEAD"])
    guard branch != "HEAD" else { throw ReleaseError("The checkout has a detached HEAD.") }
    return branch
  }

  /// Whether there are no tracked changes and no untracked files that are not ignored.
  public func isClean() throws -> Bool {
    try changes().isEmpty
  }

  /// The uncommitted changes and untracked files that are not ignored. An untracked directory is one entry that ends with `/`.
  public func changes() throws -> [CheckoutChange] {
    // Not trimmed, since the first status letter may be a space.
    // Untracked files are listed as Git does by default, a directory as one entry, whatever the user's configuration says.
    var fields = try fields(["status", "--porcelain=v1", "-z", "--untracked-files=normal"])
    var changes: [CheckoutChange] = []
    while !fields.isEmpty {
      let field = fields.removeFirst()
      // Split on bytes, since a path that starts with a combining mark would join the space as one character.
      let bytes = Array(field.utf8)
      guard bytes.count > 3 else { continue }
      let status = String(decoding: bytes[0..<2], as: UTF8.self)
      changes.append(CheckoutChange(status: status, path: String(decoding: bytes[3...], as: UTF8.self)))
      // A rename or a copy is followed by the path it came from.
      if status.contains("R") || status.contains("C"), !fields.isEmpty { fields.removeFirst() }
    }
    return changes
  }

  /// The files under the root that Git tracks, relative to it, without those that were deleted and not staged. A submodule is one
  /// path. A file that a sparse checkout leaves out is not deleted, so it is in the list.
  func trackedFiles() throws -> [String] {
    let deleted = Set(try fields(["ls-files", "-z", "--deleted"]))
    return try fields(["ls-files", "-z"]).filter { !deleted.contains($0) }
  }

  /// The fields that end with a null character in the output of a command, which is not trimmed.
  private func fields(_ arguments: [String]) throws -> [String] {
    let result = try runner.run("git", arguments, in: root)
    guard result.status == 0 else { throw result.failure(of: ["git"] + arguments) }
    return result.output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
  }

  /// The branch the remote's `HEAD` points at, from the remote itself.
  public func defaultBranch(remote: String) throws -> String {
    let output = try run(["ls-remote", "--symref", remote, "HEAD"])
    for line in output.split(separator: "\n") where line.hasPrefix("ref: refs/heads/") {
      let name = line.dropFirst("ref: refs/heads/".count).split(separator: "\t").first ?? ""
      if !name.isEmpty { return String(name) }
    }
    throw ReleaseError("Cannot determine the default branch of \(remote).")
  }

  /// The commit a branch points at on the remote, or nil when the remote has no such branch.
  public func remoteBranchTip(remote: String, branch: String) throws -> String? {
    let output = try run(["ls-remote", remote, "refs/heads/\(branch)"])
    return output.split(separator: "\t").first.map(String.init)
  }

  /// The commit a tag points at on the remote, dereferencing annotated tags, or nil when there is no such tag.
  public func remoteTag(remote: String, tag: String) throws -> String? {
    let output = try run(["ls-remote", remote, "refs/tags/\(tag)", "refs/tags/\(tag)^{}"])
    var found: String?
    for line in output.split(separator: "\n") {
      let fields = line.split(separator: "\t").map(String.init)
      guard fields.count == 2 else { continue }
      // The peeled line, when present, is the commit.
      if fields[1].hasSuffix("^{}") || found == nil { found = fields[0] }
    }
    return found
  }

  /// The tags on the remote and the commits they point at, dereferencing annotated tags.
  public func remoteTags(remote: String) throws -> [String: String] {
    try remoteTagRefs(remote: remote).mapValues(\.commit)
  }

  /// The tags on the remote, each with the object of its ref, which an annotated tag is, and the commit it points at.
  func remoteTagRefs(remote: String) throws -> [String: (object: String, commit: String)] {
    var tags: [String: (object: String, commit: String)] = [:]
    for line in try run(["ls-remote", "--tags", remote]).split(separator: "\n") {
      let fields = line.split(separator: "\t").map(String.init)
      guard fields.count == 2, fields[1].hasPrefix("refs/tags/") else { continue }
      var name = String(fields[1].dropFirst("refs/tags/".count))
      // The peeled line, when present, is the commit of an annotated tag.
      if name.hasSuffix("^{}") {
        name.removeLast(3)
        tags[name] = (tags[name]?.object ?? fields[0], fields[0])
      } else {
        tags[name] = (fields[0], tags[name]?.commit ?? fields[0])
      }
    }
    return tags
  }

  /// Fetches a ref of the remote without changing any local ref, not even a remote-tracking branch, and returns the commit it points
  /// at.
  public func fetchCommit(remote: String, ref: String) throws -> String {
    try run(["fetch", "--quiet", "--no-tags", "--refmap=", remote, ref])
    return try run(["rev-parse", "FETCH_HEAD^{commit}"])
  }

  /// Whether a file differs between two commits.
  func differs(_ path: String, between first: String, and second: String) throws -> Bool {
    try !run(["diff", "--name-only", first, second, "--", path]).isEmpty
  }

  /// Whether two commits have the same files, parents, and message, whoever made them and whenever.
  func isSameChange(_ first: String, _ second: String) throws -> Bool {
    let change = { try run(["log", "-1", "--format=%T%n%P%n%B", $0, "--"]) }
    return try change(first) == change(second)
  }

  /// Whether `commit` is `descendant` or in its history.
  public func isAncestor(_ commit: String, of descendant: String) throws -> Bool {
    let arguments = ["merge-base", "--is-ancestor", commit, descendant]
    let result = try runner.run("git", arguments, in: root)
    switch result.status {
    case 0: return true
    case 1: return false
    default:
      let detail = result.error.trimmingCharacters(in: .whitespacesAndNewlines)
      throw ReleaseError(
        "git \(arguments.joined(separator: " ")) failed with status \(result.status)\(detail.isEmpty ? "." : ": \(detail)")")
    }
  }

  /// The first parent of a commit that exists locally, or nil when the commit is not here or has no parent.
  public func parent(of commit: String) throws -> String? {
    let result = try runner.run("git", ["rev-parse", "--verify", "--quiet", "\(commit)^{commit}^1"], in: root)
    return result.status == 0 ? result.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
  }

  /// The first parent of each commit that is here, with an empty string for a commit without one. Commits that are not here are left
  /// out.
  func parents(of commits: [String]) throws -> [String: String] {
    guard !commits.isEmpty else { return [:] }
    var parents: [String: String] = [:]
    for line in try run(["rev-list", "--no-walk", "--parents", "--ignore-missing"] + commits).split(separator: "\n") {
      let ids = line.split(separator: " ").map(String.init)
      parents[ids[0]] = ids.count > 1 ? ids[1] : ""
    }
    return parents
  }

  /// The message of an annotated tag object, such as `refs/tags/1.0.0` or `FETCH_HEAD`, without a signature and surrounding
  /// whitespace, or nil when the object is not an annotated tag.
  public func tagMessage(_ object: String) throws -> String? {
    guard try run(["cat-file", "-t", object]) == "tag" else { return nil }
    let text = try run(["cat-file", "tag", object])
    // The headers end at the first empty line.
    guard let range = text.range(of: "\n\n") else { return "" }
    var message = String(text[range.upperBound...])
    // A signed tag ends with its signature, which is not part of the message.
    if let signature = message.range(of: "\n-----BEGIN ", options: .backwards),
      message[signature.upperBound...].hasPrefix("PGP SIGNATURE-----") || message[signature.upperBound...].hasPrefix("SSH SIGNATURE-----")
    {
      message = String(message[..<signature.lowerBound])
    }
    return message.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Checks out a commit, or `HEAD`, without a branch, so that commits made next are on no branch.
  public func detach(at commit: String = "HEAD") throws {
    try run(["checkout", "--quiet", "--detach", commit])
  }

  /// Checks out a branch.
  public func checkout(_ branch: String) throws {
    try run(["checkout", "--quiet", branch])
  }

  /// The URL a remote is configured with, as written, before any `insteadOf` rewriting.
  public func remoteURL(_ remote: String) throws -> String { try run(["config", "--get", "remote.\(remote).url"]) }

  /// The tags of the repository, or only those reachable from a commit when one is given.
  public func tags(mergedInto commit: String? = nil) throws -> [String] {
    try run(["tag", "--list"] + (commit.map { ["--merged", $0] } ?? [])).split(separator: "\n").map(String.init)
  }

  public func localTagExists(_ tag: String) throws -> Bool {
    try tags().contains(tag)
  }

  /// The commit that a tag of the checkout points at, or nil when there is no such tag.
  func localTagCommit(_ tag: String) throws -> String? {
    let result = try runner.run("git", ["rev-parse", "--verify", "--quiet", "refs/tags/\(tag)^{commit}"], in: root)
    return result.status == 0 ? result.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
  }

  /// The first line of the message of a commit.
  public func subject(of commit: String) throws -> String { try run(["log", "-1", "--format=%s", commit, "--"]) }

  /// The value of a trailer in the message of a commit, or nil when it has none.
  func trailer(_ key: String, of commit: String) throws -> String? {
    let value = try run(["log", "-1", "--format=%(trailers:key=\(key),valueonly)", commit, "--"])
    return value.isEmpty ? nil : value
  }

  /// Whether a file of the root differs from `HEAD`, or is new.
  func hasChanges(_ path: String) throws -> Bool { try !run(["status", "--porcelain", "--untracked-files=normal", "--", path]).isEmpty }

  /// Whether the commit is in this repository.
  public func hasCommit(_ commit: String) throws -> Bool {
    try runner.run("git", ["cat-file", "-e", "\(commit)^{commit}"], in: root).status == 0
  }

  /// Deletes a tag of this repository only, for a tag that never reached a remote.
  public func deleteLocalTag(_ name: String) throws {
    try run(["tag", "--delete", name])
  }

  /// Commits the given files, and nothing else, with the message.
  public func commit(paths: [String], message: String) throws {
    try run(["add", "--"] + paths)
    try run(["commit", "--quiet", "-m", message, "--"] + paths)
  }

  /// Commits as `commit` does, without signing or hooks, for a commit that is thrown away.
  public func commitUnsigned(paths: [String], message: String) throws {
    try run(["add", "--"] + paths)
    try run(["-c", "core.hooksPath=/dev/null", "commit", "--quiet", "--no-gpg-sign", "-m", message, "--"] + paths)
  }

  /// Whether the checkout has only part of the history, as a shallow clone does.
  public func isShallow() throws -> Bool { try run(["rev-parse", "--is-shallow-repository"]) == "true" }

  /// The commits after `base` up to `head`, or all of the history of `head` without a base, oldest first, with their whole messages.
  public func commits(after base: String?, upTo head: String) throws -> [SemanticCommit] {
    let range = base.map { "\($0)..\(head)" } ?? head
    let output = try run(["log", "--reverse", "-z", "--format=%H%x00%B", range, "--"])
    var fields = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
    if fields.last?.isEmpty == true { fields.removeLast() }
    var commits: [SemanticCommit] = []
    var index = 0
    while index + 1 < fields.count {
      // Git ends each commit with a NUL, so the fields alternate between a hash and a message.
      commits.append(SemanticCommit(sha: fields[index], message: fields[index + 1]))
      index += 2
    }
    return commits
  }

  /// Whether Git knows who commits and tags, from `user.name` and `user.email` or the environment.
  public func hasIdentity() throws -> Bool {
    try runner.run("git", ["var", "GIT_COMMITTER_IDENT"], in: root).status == 0
  }

  /// Creates an annotated tag at `HEAD` with the message exactly as given.
  public func tag(_ name: String, message: String) throws {
    // A file keeps a long message off the command line, and verbatim cleanup keeps its lines, including Markdown headings.
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("spr-tag-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    do {
      try Data(message.utf8).write(to: file)
    } catch {
      throw ReleaseError("Cannot write the message of the tag \(name): \(error.localizedDescription)")
    }
    try run(["tag", "--annotate", "--cleanup=verbatim", "--file", file.path, name, "HEAD"])
  }

  /// Points tags of the remote at a commit, creating the missing ones, all of them or none. `expected` is the object each ref
  /// must still have, or nothing when it must not exist, so that a concurrent change is not overwritten.
  func moveRemoteTags(remote: String, commit: String, tags: [(name: String, expected: String)]) throws {
    try run(
      ["push", "--atomic", "--quiet"] + tags.map { "--force-with-lease=refs/tags/\($0.name):\($0.expected)" } + [remote]
        + tags.map { "\(commit):refs/tags/\($0.name)" })
  }

  /// Pushes the refs together, so that the remote gets all of them or none.
  public func pushAtomically(remote: String, refspecs: [String]) throws {
    try run(["push", "--atomic", "--quiet", remote] + refspecs)
  }

  /// Moves the branch back to a commit and keeps uncommitted changes, which undoes a release commit that was not pushed.
  public func undoCommits(to commit: String) throws {
    try run(["reset", "--quiet", "--keep", commit])
  }

  /// Discards uncommitted changes to the given files, staged or not.
  public func restore(_ paths: [String]) throws {
    guard !paths.isEmpty else { return }
    try run(["checkout", "HEAD", "--"] + paths)
  }
}
