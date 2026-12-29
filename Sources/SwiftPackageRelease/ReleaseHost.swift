import Foundation

/// Where a release is announced, normally GitHub.
public protocol ReleaseHost: Sendable {
  /// Creates the release. When `latest` is false, it must not replace the release that is shown as the latest. When `prerelease`
  /// is true, it is marked as a prerelease.
  func createRelease(tag: String, title: String, notes: String, latest: Bool, prerelease: Bool) throws
  func releaseExists(tag: String) throws -> Bool
  /// The flags of the release of a tag, for correcting them on a rerun, or nil when the host cannot tell.
  func releaseFlags(tag: String) throws -> ReleaseFlags?
  /// The tag of the release that is shown as the latest, or nil when there is none or it cannot be read.
  func latestReleaseTag() throws -> String?
  /// Changes the flags of an existing release. When `latest` is true, it is shown as the latest release.
  func updateRelease(tag: String, latest: Bool, prerelease: Bool) throws
  /// Attaches files from a directory to the release, in order. A hosted asset with the same name, size, and SHA-256 is kept, one that
  /// differs stops with an error and is never replaced, and the others are uploaded. Returns the names it uploaded.
  func attachAssets(tag: String, assets: [ReleaseAsset], from directory: URL) throws -> [String]
  /// The names of the files attached to the release, for finishing one that an earlier run left without some.
  func assetNames(tag: String) throws -> [String]
  /// The published releases, without drafts, for removing old builds of a prerelease channel.
  func publishedReleases() throws -> [HostedRelease]
  /// Deletes a release and its tag, for removing old builds of a prerelease channel.
  func deleteRelease(tag: String) throws
  /// The pull requests from a branch of this repository, never of a fork, in any state, newest first.
  func pullRequests(from branch: String) throws -> [HostedPullRequest]
  func createPullRequest(_ proposal: PullRequestProposal) throws -> HostedPullRequest
}

/// A published release, as a host lists it.
public struct HostedRelease: Equatable, Sendable {
  public let tag: String
  public let prerelease: Bool

  public init(tag: String, prerelease: Bool) {
    self.tag = tag
    self.prerelease = prerelease
  }
}

/// How a host shows a release.
public struct ReleaseFlags: Equatable, Sendable {
  /// Whether it is the release that is shown as the latest.
  public let latest: Bool
  public let prerelease: Bool

  public init(latest: Bool, prerelease: Bool) {
    self.latest = latest
    self.prerelease = prerelease
  }
}

extension ReleaseHost {
  public func releaseFlags(tag: String) throws -> ReleaseFlags? { nil }

  public func latestReleaseTag() throws -> String? { nil }

  public func updateRelease(tag: String, latest: Bool, prerelease: Bool) throws {
    throw ReleaseError("This release host cannot change releases.")
  }

  public func attachAssets(tag: String, assets: [ReleaseAsset], from directory: URL) throws -> [String] {
    throw ReleaseError("This release host cannot attach assets.")
  }

  public func assetNames(tag: String) throws -> [String] {
    throw ReleaseError("This release host cannot list assets.")
  }

  public func publishedReleases() throws -> [HostedRelease] {
    throw ReleaseError("This release host cannot list releases.")
  }

  public func deleteRelease(tag: String) throws {
    throw ReleaseError("This release host cannot delete releases.")
  }

  public func pullRequests(from branch: String) throws -> [HostedPullRequest] {
    throw ReleaseError("This release host cannot find pull requests, which branch-updates pull-request needs.")
  }

  public func createPullRequest(_ proposal: PullRequestProposal) throws -> HostedPullRequest {
    throw ReleaseError("This release host cannot open pull requests, which branch-updates pull-request needs.")
  }
}

/// Creates GitHub Releases with the GitHub CLI, which authenticates with `GH_TOKEN` in Actions.
public struct GitHubCLIHost: ReleaseHost {
  public let runner: CommandRunner
  public let root: URL
  private let sleep: @Sendable (TimeInterval) -> Void

  public init(
    runner: CommandRunner, root: URL, sleep: @escaping @Sendable (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
  ) {
    self.runner = runner
    self.root = root
    self.sleep = sleep
  }

  public func createRelease(tag: String, title: String, notes: String, latest: Bool, prerelease: Bool) throws {
    // Notes go through a file, so that their content can never be read as an option.
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("spr-notes-\(UUID().uuidString).md")
    try notes.write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: file) }
    // Without the option, GitHub decides by date and version, as it did before maintenance branches.
    let options = ["--verify-tag"] + (latest ? [] : ["--latest=false"]) + (prerelease ? ["--prerelease"] : [])
    let arguments = ["release", "create", tag] + options + ["--title", title, "--notes-file", file.path]
    // GitHub can take a moment to see a tag that was just pushed, and `--verify-tag` then stops before creating anything, so only
    // that failure is tried again.
    var attempt = 1
    var result = try runner.run("gh", arguments, in: root)
    while result.status != 0, attempt < Self.createAttempts, result.error.contains("aborting due to --verify-tag flag") {
      sleep(Self.createDelay)
      attempt += 1
      result = try runner.run("gh", arguments, in: root)
    }
    if result.status != 0 { throw result.failure(of: ["gh"] + arguments) }
  }

  private static let createAttempts = 6
  private static let createDelay: TimeInterval = 5

  public func releaseExists(tag: String) throws -> Bool {
    try runner.run("gh", ["release", "view", tag], in: root).status == 0
  }

  /// Nil for a draft, which GitHub does not show, and cannot mark as the latest release.
  public func releaseFlags(tag: String) throws -> ReleaseFlags? {
    let view = ["release", "view", tag, "--json", "isDraft,isPrerelease", "--jq", "[.isDraft, .isPrerelease] | @tsv"]
    let marks = try runner.output("gh", view, in: root).split(whereSeparator: \.isWhitespace)
    guard marks.first != "true" else { return nil }
    return ReleaseFlags(latest: try latestReleaseTag() == tag, prerelease: marks.last == "true")
  }

  public func latestReleaseTag() throws -> String? {
    let arguments = ["api", "repos/{owner}/{repo}/releases/latest", "--jq", ".tag_name"]
    let latest = try runner.run("gh", arguments, in: root)
    // GitHub answers 404 when no release is the latest, such as when all are prereleases.
    if latest.status != 0, latest.error.contains("HTTP 404") { return nil }
    guard latest.status == 0 else { throw ReleaseError("Cannot read the latest GitHub Release: \(latest.error)") }
    return latest.output.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public func updateRelease(tag: String, latest: Bool, prerelease: Bool) throws {
    let options = [latest ? "--latest" : "--latest=false", "--prerelease=\(prerelease)"]
    try runner.output("gh", ["release", "edit", tag] + options, in: root)
  }

  public func assetNames(tag: String) throws -> [String] {
    try hostedAssets(tag: tag).values.filter { $0.state ?? "uploaded" == "uploaded" }.map(\.name)
  }

  public func publishedReleases() throws -> [HostedRelease] {
    // Every page, one tab-separated tag and prerelease flag per line. Tag names cannot have tabs or newlines.
    let output = try runner.output(
      "gh",
      [
        "api", "--paginate", "repos/{owner}/{repo}/releases?per_page=100", "--jq",
        ".[] | select(.draft | not) | [.tag_name, (.prerelease | tostring)] | @tsv",
      ], in: root)
    return try output.split(separator: "\n").map { line in
      let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
      guard fields.count == 2, ["true", "false"].contains(fields[1]) else {
        throw ReleaseError("Cannot read the list of GitHub Releases: \(line)")
      }
      return HostedRelease(tag: String(fields[0]), prerelease: fields[1] == "true")
    }
  }

  public func deleteRelease(tag: String) throws {
    try runner.output("gh", ["release", "delete", tag, "--cleanup-tag", "--yes"], in: root)
  }

  private struct PullRequestResponse: Decodable {
    struct End: Decodable {
      struct Repository: Decodable {
        let fullName: String

        private enum CodingKeys: String, CodingKey { case fullName = "full_name" }
      }
      let ref: String
      /// Missing when a fork was deleted.
      let repo: Repository?
    }

    let url: String
    let state: String
    let mergedAt: String?
    let mergeCommit: String?
    let head: End
    let base: End

    private enum CodingKeys: String, CodingKey {
      case url = "html_url"
      case state
      case mergedAt = "merged_at"
      case mergeCommit = "merge_commit_sha"
      case head, base
    }

    var hosted: HostedPullRequest {
      // Before a merge, GitHub names the commit of a trial merge.
      HostedPullRequest(
        url: url, base: base.ref, state: mergedAt != nil ? .merged : state == "open" ? .open : .closed,
        mergeCommit: mergedAt != nil ? mergeCommit : nil)
    }
  }

  public func pullRequests(from branch: String) throws -> [HostedPullRequest] {
    let query = "state=all&head={owner}:\(Self.pathSegment(branch))&sort=created&direction=desc&per_page=100"
    // Later versions of the API leave out the merge commit.
    let output = try pullRequestOutput(["api", "repos/{owner}/{repo}/pulls?\(query)", "-H", "X-GitHub-Api-Version: 2022-11-28"])
    // The query names an owner, who can have a fork of a repository too, so the repositories are compared.
    return try decode([PullRequestResponse].self, output).filter {
      $0.head.ref == branch && $0.head.repo != nil && $0.head.repo?.fullName == $0.base.repo?.fullName
    }.map(\.hosted)
  }

  public func createPullRequest(_ proposal: PullRequestProposal) throws -> HostedPullRequest {
    // Fields are sent raw, so a value can never be read as a file or a number.
    let fields = [("title", proposal.title), ("head", proposal.branch), ("base", proposal.base), ("body", proposal.body)]
    let output = try pullRequestOutput(
      ["api", "--method", "POST", "repos/{owner}/{repo}/pulls"] + fields.flatMap { ["-f", "\($0.0)=\($0.1)"] })
    return try decode(PullRequestResponse.self, output).hosted
  }

  /// Runs `gh`, and adds the setting that allows what GitHub refused.
  private func pullRequestOutput(_ arguments: [String]) throws -> String {
    let result = try runner.run("gh", arguments, in: root)
    if result.status == 0 { return result.output }
    let reason = "GitHub refused the pull request: \(result.error.trimmingCharacters(in: .whitespacesAndNewlines))"
    if result.error.contains("not permitted to create") {
      throw ReleaseError(
        "\(reason). Allow GitHub Actions to create pull requests in the Actions settings of the repository.")
    }
    if result.error.contains("Resource not accessible") {
      throw ReleaseError("\(reason). Grant pull-requests: write to the release job.")
    }
    throw ReleaseError("\(reason).")
  }

  private func decode<Value: Decodable>(_ type: Value.Type, _ output: String) throws -> Value {
    do {
      return try JSONDecoder().decode(type, from: Data(output.utf8))
    } catch {
      throw ReleaseError("Cannot read the pull request that GitHub returned: \(error.localizedDescription)")
    }
  }

  public func attachAssets(tag: String, assets: [ReleaseAsset], from directory: URL) throws -> [String] {
    let hosted = try hostedAssets(tag: tag)
    var uploaded: [String] = []
    for asset in assets {
      if let existing = hosted[asset.name] {
        guard try matches(existing, asset, tag: tag) else {
          throw ReleaseError(
            "The GitHub Release \(tag) already has an asset \(asset.name) that differs from the retained file, and spr never replaces one."
          )
        }
        continue
      }
      try runner.output("gh", ["release", "upload", tag, directory.appendingPathComponent(asset.name).path], in: root)
      uploaded.append(asset.name)
    }
    // Read back what GitHub has, instead of trusting the uploads.
    let fresh = try hostedAssets(tag: tag)
    for asset in assets {
      guard let existing = fresh[asset.name], try matches(existing, asset, tag: tag) else {
        throw ReleaseError("The asset \(asset.name) of the GitHub Release \(tag) does not match the retained file after the upload.")
      }
    }
    return uploaded
  }

  struct HostedAsset: Decodable, Equatable {
    let name: String
    let size: Int
    let state: String?
    let digest: String?
  }

  /// The assets of a release by name, read from the API since `gh release view` does not show digests.
  func hostedAssets(tag: String) throws -> [String: HostedAsset] {
    let output = try runner.output(
      "gh", ["api", "repos/{owner}/{repo}/releases/tags/\(Self.pathSegment(tag))", "--jq", "[.assets[] | {name, size, state, digest}]"],
      in: root)
    let assets: [HostedAsset]
    do {
      assets = try JSONDecoder().decode([HostedAsset].self, from: Data(output.utf8))
    } catch {
      throw ReleaseError("Cannot read the assets of the GitHub Release \(tag): \(error.localizedDescription)")
    }
    return Dictionary(assets.map { ($0.name, $0) }) { first, _ in first }
  }

  /// Whether a hosted asset has the size and SHA-256 of a file, downloading it when GitHub reports no digest.
  func matches(_ hosted: HostedAsset, _ asset: ReleaseAsset, tag: String) throws -> Bool {
    guard hosted.size == asset.size, hosted.state ?? "uploaded" == "uploaded" else { return false }
    if let digest = hosted.digest {
      guard digest.hasPrefix("sha256:") else { throw ReleaseError("GitHub reports a digest for \(asset.name) that is not SHA-256.") }
      return digest.dropFirst(7).lowercased() == asset.sha256
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-asset-\(UUID().uuidString)")
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
      throw ReleaseError("Cannot create \(directory.path): \(error.localizedDescription)")
    }
    defer { try? FileManager.default.removeItem(at: directory) }
    // The pattern is a glob, so escape the characters that would make the name one.
    let pattern = asset.name.reduce(into: "") { text, character in
      if "*?[]\\".contains(character) { text.append("\\") }
      text.append(character)
    }
    try runner.output("gh", ["release", "download", tag, "--pattern", pattern, "--dir", directory.path], in: root)
    let file = directory.appendingPathComponent(asset.name)
    guard try ReleaseAssets.isRegularFile(file) else { return false }
    return try SHA256.file(file) == (asset.sha256, asset.size)
  }

  /// A value percent-encoded as one URL path segment, so that a tag such as `release/1.0` stays one segment.
  static func pathSegment(_ value: String) -> String {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
  }
}
