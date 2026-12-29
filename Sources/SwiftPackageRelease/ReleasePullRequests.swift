import Foundation

/// A pull request as a host shows it.
public struct HostedPullRequest: Equatable, Sendable {
  public enum State: Equatable, Sendable {
    case open
    case merged
    /// Closed without merging.
    case closed
  }

  public let url: String
  /// The branch it goes to.
  public let base: String
  public let state: State
  /// The commit that merged it: the merge commit, the commit of a squash, or the last one of a rebase. Nil when it is not merged, or
  /// when the host does not say.
  public let mergeCommit: String?

  public init(url: String, base: String, state: State, mergeCommit: String? = nil) {
    self.url = url
    self.base = base
    self.state = state
    self.mergeCommit = mergeCommit
  }
}

/// What a release pull request is opened with.
public struct PullRequestProposal: Equatable, Sendable {
  /// The branch with the commits, in the same repository.
  public let branch: String
  /// The branch that it goes to.
  public let base: String
  public let title: String
  public let body: String

  public init(branch: String, base: String, title: String, body: String) {
    self.branch = branch
    self.base = base
    self.title = title
    self.body = body
  }
}

// MARK: Releases Through Pull Requests

extension ReleaseWorkflow {
  static let pullRequestBranchPrefix = "release/"
  static let pullRequestSetup =
    "set branch-updates to pull-request in \(Configuration.fileName), grant pull-requests: write to the release job, and allow GitHub Actions to create pull requests in the Actions settings of the repository"
  static let tagOnlyAdvice = "Or set branch-updates to none in \(Configuration.fileName), which pushes only the tag."

  /// The branch of the pull request of a release.
  static func pullRequestBranch(tag: String) -> String { pullRequestBranchPrefix + tag }

  /// The host that opens the pull request of a release.
  func pullRequestHost() throws -> ReleaseHost {
    guard let host else {
      throw ReleaseError("A release through a pull request needs a host that has pull requests, and there is none.")
    }
    return host
  }

  /// The release that a run finishes instead of making a new one, or nil. A run from the commit that a release was made from, or
  /// from its release commit, is a rerun, also when a bump would make another version. From a later commit, only the exact version
  /// of a release that lacks something is one.
  func pullRequestRerun(bump: Bump?, date: String) throws -> ReleasePlan? {
    _ = try pullRequestHost()
    let (branch, maintenance) = try releaseBranch()
    let source = try git.head()
    let tags = try git.remoteTags(remote: configuration.remote)
    // The release commit itself is not on the branch before the pull request is merged.
    let tip =
      try tags.values.contains(source)
      ? git.fetchCommit(remote: configuration.remote, ref: "refs/heads/\(branch)") : fetchTip(of: branch, containing: source)
    try requireHistory()
    var exact: Version?
    if case .exact(let version)? = bump { exact = version }
    guard
      let earlier = try earlierRelease(
        of: exact, source: source, tip: tip, remoteTags: tags, branch: branch, maintenance: maintenance, prereleases: true),
      try belongs(earlier, to: tip),
      // Only a tag that `spr` made has the notes to finish its release with, so no other tag counts.
      let notes = try releaseTagNotes(tag: earlier.tag, version: earlier.version)
    else { return nil }
    try checkPublishing(configuration.destinations)
    return ReleasePlan(
      branch: branch, maintenance: maintenance, latest: try latestRelease(in: tip, remoteTags: tags)?.version, version: earlier.version,
      next: earlier.version.nextDevelopment, tag: earlier.tag, date: date, notes: notes, unfinished: earlier.commit)
  }

  /// A new release from a commit that is not at the tip follows the last release: it is made from its history, with its changelog.
  func checkFollows(_ last: TaggedRelease?, source: String, section: Changelog.Section?) throws {
    guard let last else { return }
    guard try belongs(last, to: source) else {
      throw ReleaseError(
        "The latest release, \(last.tag), is not in the history of this commit, which is older. Release a newer commit.")
    }
    // Before the pull request of the last release is merged, the changelog still has its entries as unreleased ones.
    guard section != nil, let released = try offBranchSource(of: last), try wentThroughPullRequest(last),
      try git.differs(configuration.changelog, between: released, and: last.commit),
      try readChangelog().releasedSection(of: last.version) == nil
    else { return }
    throw ReleaseError(
      "\(configuration.changelog) at this commit has no section of the last release, \(last.version). Release a commit that has its merged pull request."
    )
  }

  /// Stops while the last release of the branch waits for its pull request, since a new release from the branch could publish the
  /// same changelog entries again. This holds after the setting changes.
  func checkMerged(_ last: TaggedRelease?, into branch: String, tip: String) throws {
    guard let last, try waitsForPullRequest(last, tip: tip) else { return }
    let found = try pullRequestHost().pullRequests(from: Self.pullRequestBranch(tag: last.tag))
    let into = found.filter { $0.base == branch }
    if into.contains(where: { $0.state == .merged }) { return }
    // The branch can have another name since then, or be cut from the one that the pull request went to.
    let merges = found.filter { $0.state == .merged }.compactMap(\.mergeCommit)
    if try merges.contains(where: { try git.hasCommit($0) && git.isAncestor($0, of: tip) }) { return }
    let otherwise = "merge the tag \(last.tag) into \(branch), before the next release."
    if let open = into.first(where: { $0.state == .open }) {
      throw ReleaseError(
        "The pull request of the last release, \(last.version), is still open: \(open.url). Merge it before the next release.")
    }
    if let other = found.first(where: { $0.state == .open }) {
      throw ReleaseError(
        "The pull request of the last release, \(last.version), does not go to \(branch): \(other.url). Change its base to \(branch) and merge it, or \(otherwise)"
      )
    }
    if let closed = into.first {
      throw ReleaseError(
        "The pull request of the last release, \(last.version), was closed without merging: \(closed.url). Reopen and merge it, or \(otherwise)"
      )
    }
    if let other = found.first {
      throw ReleaseError(
        "The pull request of the last release, \(last.version), did not go to \(branch): \(other.url). To continue, \(otherwise)")
    }
    guard configuration.branchUpdates == .pullRequest else {
      throw ReleaseError("The last release, \(last.version), has no pull request into \(branch). To continue, \(otherwise)")
    }
    throw ReleaseError(
      "The last release, \(last.version), has no pull request from \(Self.pullRequestBranch(tag: last.tag)) into \(branch). Run spr release \(last.version) to open it, and merge it before the next release."
    )
  }

  /// Stops a channel build that takes its version from the branch while the pull request of the last release is open.
  func checkNoOpenPullRequest(_ last: TaggedRelease?, into branch: String, tip: String, channel: String) throws {
    guard let last, try waitsForPullRequest(last, tip: tip) else { return }
    let found = try pullRequestHost().pullRequests(from: Self.pullRequestBranch(tag: last.tag))
    guard let open = found.first(where: { $0.base == branch && $0.state == .open }) else { return }
    throw ReleaseError(
      "The pull request of the last release, \(last.version), is still open: \(open.url). Merge it before the next build of the \(channel) channel, which takes its version from \(branch)."
    )
  }

  /// Whether a release went through a pull request and its commit is not on the branch, which a squash or rebase merge also leaves.
  private func waitsForPullRequest(_ release: TaggedRelease, tip: String) throws -> Bool {
    try !git.isAncestor(release.commit, of: tip) && wentThroughPullRequest(release)
  }

  private func wentThroughPullRequest(_ release: TaggedRelease) throws -> Bool {
    try git.trailer(Self.branchUpdatesTrailer, of: release.commit) == Configuration.BranchUpdates.pullRequest.rawValue
      && offBranchSource(of: release) != nil
  }

  /// A new release makes the branch of its pull request, which nothing else can have. The host is asked for the pull request, which
  /// cannot exist yet, since a host that cannot answer would fail only after the release is published.
  func checkPullRequestBranch(tag: String, version: Version) throws {
    let branch = Self.pullRequestBranch(tag: tag)
    if try git.remoteBranchTip(remote: configuration.remote, branch: branch) != nil {
      throw ReleaseError("The branch \(branch) exists, but \(version) is not released. Delete the branch before the release.")
    }
    _ = try pullRequestHost().pullRequests(from: branch)
    // Git keeps a branch as a file, so a branch named like one of the directories leaves no room for it.
    let parts = branch.split(separator: "/").dropLast()
    for count in parts.indices {
      let parent = parts[...count].joined(separator: "/")
      if try git.remoteBranchTip(remote: configuration.remote, branch: parent) != nil {
        throw ReleaseError(
          "The branch \(parent) leaves no room for the branch \(branch) of the release pull request. Rename or delete it.")
      }
    }
  }

  /// Whether a released version still needs its pull request: a commit of it is not on the branch, and no pull request from its
  /// branch was ever opened. One that was closed is left alone.
  func lacksPullRequest(_ release: TaggedRelease, head: String, branch: String) throws -> Bool {
    guard configuration.branchUpdates == .pullRequest else { return false }
    let tip = try git.fetchCommit(remote: configuration.remote, ref: "refs/heads/\(branch)")
    let needed =
      try git.isAncestor(release.commit, of: tip)
      ? lacksNextVersion(release.version, commit: release.commit, head: head) : wentThroughPullRequest(release)
    return try needed && pullRequestHost().pullRequests(from: Self.pullRequestBranch(tag: release.tag)).isEmpty
  }

  /// Opens the pull request that brings the release commit and the next development version, which is checked out, to the branch.
  /// Returns its URL, or nil when the release has neither commit. A pull request that exists is left as it is.
  func openPullRequest(_ plan: ReleasePlan, releaseCommit: String, source: String) throws -> String? {
    let host = try pullRequestHost()
    let branch = Self.pullRequestBranch(tag: plan.tag)
    if let url = try existingPullRequest(plan) { return url }
    var development = try git.head()
    let tip = try git.fetchCommit(remote: configuration.remote, ref: "refs/heads/\(plan.branch)")
    guard try !git.isAncestor(development, of: tip) else {
      report("The release has no commit that is not on \(plan.branch), so it needs no pull request.")
      return nil
    }

    if let pushed = try git.remoteBranchTip(remote: configuration.remote, branch: branch) {
      _ = try git.fetchCommit(remote: configuration.remote, ref: "refs/heads/\(branch)")
      // An earlier run made its own commit of the next version, with another time.
      guard try pushed == development || (development != releaseCommit && git.isSameChange(pushed, development)) else {
        throw ReleaseError("The branch \(branch) has other commits than the release. Delete the branch.")
      }
      development = pushed
    } else {
      try git.run(["push", "--quiet", configuration.remote, "\(development):refs/heads/\(branch)"])
      report("Pushed \(branch) to \(configuration.remote).")
    }

    var body = "This pull request brings release \(plan.version) to `\(plan.branch)`. The release is already published.\n\n"
    if releaseCommit != source { body += "- \(releaseCommit) is the release commit, tagged `\(plan.tag)`.\n" }
    if development != releaseCommit { body += "- \(development) prepares the next development version, \(plan.next).\n" }
    body += "\nMerge it before the next release. Any merge method works.\n"
    if try releaseCommit != source && git.differs(configuration.changelog, between: source, and: releaseCommit)
      && git.differs(configuration.changelog, between: source, and: tip)
    {
      let warning =
        "\(configuration.changelog) changed on \(plan.branch) after the source commit of this release. An entry that was added since then can merge into the \(plan.version) section without a conflict. Move such an entry to the next section before merging."
      report("Warning: \(warning)")
      body += "\n> [!WARNING]\n> \(warning)\n"
    }
    let opened = try host.createPullRequest(
      PullRequestProposal(branch: branch, base: plan.branch, title: "Release \(plan.version)", body: body))
    report("Opened the pull request \(opened.url). Merge it before the next release.")
    pullRequestReporter(opened.url)
    return opened.url
  }

  /// The URL of the pull request that a release already has, in any state.
  func existingPullRequest(_ plan: ReleasePlan) throws -> String? {
    guard let found = try pullRequestHost().pullRequests(from: Self.pullRequestBranch(tag: plan.tag)).first else { return nil }
    let state =
      switch found.state {
      case .open: "is open"
      case .merged: "is merged"
      case .closed: "was closed without merging"
      }
    report("The pull request of \(plan.version) \(state): \(found.url).")
    pullRequestReporter(found.url)
    return found.url
  }

  /// Whether a commit only brings a release to its branch: the commits of a release pull request, or the one that merged it.
  static func isReleaseCommit(_ commit: SemanticCommit, tagPrefix: String) -> Bool {
    var subject = commit.message.prefix { !$0.isNewline }[...]
    if subject.hasPrefix("Merge pull request #"), let branch = subject.range(of: "/\(pullRequestBranchPrefix)\(tagPrefix)") {
      return Version(String(subject[branch.upperBound...])) != nil
    }
    // A squash or rebase merge can add the number of the pull request.
    if let number = subject.range(of: #" \(#[0-9]+\)$"#, options: .regularExpression) { subject = subject[..<number.lowerBound] }
    if subject.hasPrefix("Release ") { return Version(String(subject.dropFirst("Release ".count))) != nil }
    return subject.hasPrefix(nextIterationSubject) && subject.hasSuffix(".")
      && Version(String(subject.dropFirst(nextIterationSubject.count).dropLast())) != nil
  }

  /// The error of a release that is published and whose pull request could not be opened.
  static func unopened(_ error: Error, version: Version) -> String {
    let message = (error as? ReleaseError)?.message ?? error.localizedDescription
    return "its pull request could not be opened. \(message) Then run spr release \(version) to open it."
  }
}
