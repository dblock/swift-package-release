import Foundation

/// A release that a tag names.
struct TaggedRelease: Equatable {
  let version: Version
  let tag: String
  /// The commit of the tag, or a ref that points at it.
  let commit: String
}

// MARK: Releases of a Branch

extension ReleaseWorkflow {
  static let branchUpdatesTrailer = "Branch-Updates"

  /// The highest release that belongs to the branch with this commit in its history, among those that are accepted. Builds of a
  /// prerelease channel never count. The tags of the remote count too, since this checkout may lack one.
  func latestRelease(
    in commit: String, remoteTags: [String: String], where accepts: (TaggedRelease) throws -> Bool = { _ in true }
  ) throws -> TaggedRelease? {
    let merged = try highestFirst(git.tags(mergedInto: commit).map { ($0, "refs/tags/\($0)") }).first(where: accepts)
    // From the highest, to check as few commits as needed.
    let others = highestFirst(remoteTags.map { ($0.key, $0.value) }).filter { other in merged.map { other.version > $0.version } ?? true }
    try fetchTags(others)
    return try others.first { try accepts($0) && belongs($0, to: commit) } ?? merged
  }

  /// The commit of the release branch on the remote, which must have the source commit in its history.
  func fetchTip(of branch: String, containing source: String) throws -> String {
    guard try git.remoteBranchTip(remote: configuration.remote, branch: branch) != nil else {
      throw ReleaseError("\(configuration.remote) has no branch \(branch).")
    }
    let tip = try git.fetchCommit(remote: configuration.remote, ref: "refs/heads/\(branch)")
    guard try git.isAncestor(source, of: tip) else {
      throw ReleaseError("The checkout is not in the history of \(configuration.remote)/\(branch). Push it first.")
    }
    return tip
  }

  private func highestFirst(_ tags: [(name: String, commit: String)]) -> [TaggedRelease] {
    tags.compactMap { release(tag: $0.name, commit: $0.commit) }.sorted { $0.version > $1.version }
  }

  /// The tag of a new version, which must be higher than the latest release and have no tag yet.
  func newTag(for version: Version, after latest: Version?, remoteTags: [String: String]) throws -> String {
    let tag = configuration.tagPrefix + version.description
    let local = try git.localTagExists(tag)
    // A tag that is only on the remote is a release that this checkout does not show.
    if let latest, version < latest || (version == latest && local) {
      throw ReleaseError("Version \(version) must be greater than the latest release, \(latest).")
    }
    guard !local, remoteTags[tag] == nil else { throw ReleaseError("The tag \(tag) already exists.") }
    return tag
  }

  /// The release of a tag, or nil for a tag of something else, such as a build of a prerelease channel.
  func release(tag: String, commit: String) -> TaggedRelease? {
    guard tag.hasPrefix(configuration.tagPrefix), let version = Version(String(tag.dropFirst(configuration.tagPrefix.count))),
      !isChannelBuild(version)
    else { return nil }
    return TaggedRelease(version: version, tag: tag, commit: commit)
  }

  /// Fetches the commits of tags that are not here, without creating the tags. A tag-only release is on no branch, so a pull does
  /// not bring its tag.
  func fetchTags(_ releases: [TaggedRelease]) throws {
    let lacking = try releases.filter { try !git.hasCommit($0.commit) }
    guard !lacking.isEmpty else { return }
    try git.run(["fetch", "--quiet", "--no-tags", "--refmap=", configuration.remote] + lacking.map { "refs/tags/\($0.tag)" })
  }

  /// Whether a release was made from the history of a commit: its tagged commit is in it, or the commit it was made from is.
  func belongs(_ release: TaggedRelease, to commit: String) throws -> Bool {
    if try git.isAncestor(release.commit, of: commit) { return true }
    guard let source = try offBranchSource(of: release) else { return false }
    return try git.isAncestor(source, of: commit)
  }

  /// The commit that a release was made from when its release commit was not pushed to the branch, which its trailer says, or nil
  /// for any other tag.
  func offBranchSource(of release: TaggedRelease) throws -> String? {
    guard let setting = try git.trailer(Self.branchUpdatesTrailer, of: release.commit).flatMap(Configuration.BranchUpdates.init),
      setting != .push, try git.subject(of: release.commit) == "Release \(release.version)"
    else { return nil }
    return try git.parent(of: release.commit)
  }
}
