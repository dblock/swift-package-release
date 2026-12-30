import Foundation

public typealias Reporter = @Sendable (String) -> Void

/// Everything decided about a release before anything is changed.
public struct ReleasePlan: Equatable, Sendable {
  public let branch: String
  /// Whether the branch is a listed branch other than the main release branch, such as a patch branch of an older version.
  public let maintenance: Bool
  /// The highest version tag in the history of the checkout, if any.
  public let latest: Version?
  public let version: Version
  /// The version the next development iteration starts, unless `next-version` is `disabled`, or for a build of a prerelease channel, the release it leads to.
  public let next: Version
  public let tag: String
  public let date: String
  public let notes: String
  /// The prerelease channel this is a build of, or nil for a release.
  public var channel: String? = nil
  /// The commit that an earlier run already tagged as this build of the channel, which this run finishes instead of tagging again.
  public var earlierBuild: String? = nil
  /// The release commit that an earlier run tagged and pushed without finishing the release, which this run finishes.
  public var unfinished: String? = nil
  /// The tip of the remote branch, when the checkout is behind it, at the commit that the unfinished release was made from.
  var behind: String? = nil
  /// The URL of the pull request that brings the release to its branch, once it is there.
  public internal(set) var pullRequest: String? = nil
}

/// Releases a package: date the changelog, update references, validate, commit, tag, push, announce, start the next version, verify.
public struct ReleaseWorkflow: Sendable {
  public private(set) var root: URL
  public let configuration: Configuration
  public let runner: CommandRunner
  public let host: ReleaseHost?
  public let index: PackageIndex?
  /// Writes the notes when the changelog format is not a file, such as `github-release-notes`.
  public let releaseNotes: ReleaseNotesProvider?
  /// Fetches the files of `download`.
  public let fetcher: Fetcher?
  /// Attests the assets before the tag, when asked.
  public let attester: Attester?
  /// Publishes the container images, after the GitHub Release.
  public let containers: ContainerPublishing?
  public let rules: RepositoryRulesChecking?
  public let report: Reporter
  /// Code that runs around the steps of a release.
  public let hooks: LifecycleHooks
  /// Gets the URL of the pull request of a release as soon as it is known, since the run can still fail after it.
  var pullRequestReporter: Reporter = { _ in }
  /// Whether the source commit was chosen, so that a tag-only release made from another commit is refused instead of finished.
  var requiresSource = false

  public init(
    root: URL, configuration: Configuration, runner: CommandRunner, host: ReleaseHost?, index: PackageIndex? = nil,
    releaseNotes: ReleaseNotesProvider? = nil, fetcher: Fetcher? = nil, attester: Attester? = nil,
    containers: ContainerPublishing? = nil, rules: RepositoryRulesChecking? = nil, hooks: LifecycleHooks = LifecycleHooks(),
    report: @escaping Reporter = { _ in }
  ) {
    self.fetcher = fetcher
    self.attester = attester
    self.containers = containers
    self.rules = rules
    self.root = root
    self.configuration = configuration
    self.runner = runner
    self.host = host
    self.index = index
    self.releaseNotes = releaseNotes
    self.report = report
    self.hooks = hooks
  }

  var git: Git { Git(runner: runner, root: root) }

  /// Checks the checkout and decides the release, or the build of a prerelease channel, without changing anything. An exact version
  /// that names a build of a configured channel, such as `1.3.0-next.14`, is a build of that channel.
  public func plan(bump: Bump?, date: String, channel: String? = nil) throws -> ReleasePlan {
    if let channel = channel ?? configuration.channel(of: bump) { return try planBuild(channel: channel, bump: bump, date: date) }
    if configuration.branchUpdates == .none { return try planTagOnly(bump: bump, date: date) }
    let throughPullRequest = configuration.branchUpdates == .pullRequest
    if throughPullRequest {
      if let rerun = try pullRequestRerun(bump: bump, date: date) { return rerun }
    } else if let unfinished = try unfinishedRelease(bump: bump, date: date) {
      return unfinished
    }
    let section = try nextSection()
    if let section, section.entries.isEmpty {
      throw ReleaseError("The next section of \(configuration.changelog) has no entries.")
    }
    let (branch, maintenance) = try releaseBranch()
    let source = try git.head()
    let tip: String
    if throughPullRequest {
      // The branch can move on, also before a rerun of a release that stopped before its tag, since nothing is pushed to it.
      tip = try fetchTip(of: branch, containing: source)
    } else if let pushed = try git.remoteBranchTip(remote: configuration.remote, branch: branch) {
      tip = pushed
    } else {
      throw ReleaseError("\(configuration.remote) has no branch \(branch).")
    }
    guard throughPullRequest || source == tip else {
      if let rerun = try rerunFromSource(bump: bump, date: date, branch: branch, maintenance: maintenance) { return rerun }
      throw ReleaseError("The checkout is not at the tip of \(configuration.remote)/\(branch). Push or pull first.")
    }

    // A new version follows the releases in the history of the branch, so that a maintenance branch can release an older line.
    try requireHistory()
    let remoteTags = try git.remoteTags(remote: configuration.remote)
    let latestRelease = try latestRelease(in: tip, remoteTags: remoteTags)
    let latest = latestRelease?.version
    try checkMerged(latestRelease, into: branch, tip: tip)
    if throughPullRequest {
      try checkFollows(latestRelease, source: source, section: section)
    }
    // Bumps and the semantic baseline start from the highest final release, so major, minor, and patch never skip the version a
    // prerelease leads to, while the new version must still be greater than every release in the history, prereleases included.
    let latestFinal =
      latest?.isPrerelease == true ? try self.latestRelease(in: source, remoteTags: remoteTags) { !$0.version.isPrerelease } : latestRelease
    let semantic = try semanticCommits(after: latestFinal, upTo: source)
    let version = try chooseVersion(
      bump: bump, section: section, latest: latestFinal?.version, prereleased: latest != nil && latestFinal == nil, semantic: semantic)
    let tag = try newTag(for: version, after: latest, remoteTags: remoteTags)
    if throughPullRequest { try checkPullRequestBranch(tag: tag, version: version) }
    if section?.style == .unreleased, try readChangelog().hasRelease(of: version) {
      throw ReleaseError("\(configuration.changelog) already has a released \(version) section.")
    }
    try checkReferences(releasedReferences(for: version), version: version)
    // The next version can have another shape, such as 1.3.0-beta.1 after 1.3.0-beta, and is written after the push.
    if configuration.nextVersion != .disabled {
      try checkReferences(configuration.versionReferences, version: version.nextDevelopment)
    }
    try checkPublishing(configuration.destinations)
    // A floating tag that someone else set stops the release before anything changes.
    _ = try floatingTagMoves(version, commit: nil)

    let notes: String
    if let section {
      notes = Changelog.notes(for: section)
    } else if let semantic {
      notes = semanticNotes(semantic)
    } else {
      // Asked once, after every check passed, so that the release and its recovery use exactly this text.
      notes = try generatedNotes(version: version, tag: tag, commit: source, previousTag: latestRelease?.tag)
    }

    return ReleasePlan(
      branch: branch, maintenance: maintenance, latest: latest, version: version, next: version.nextDevelopment, tag: tag, date: date,
      notes: notes)
  }

  /// The branch of the checkout, which must be clean and on a release branch, and whether it is one other than the main one.
  func releaseBranch() throws -> (branch: String, maintenance: Bool) {
    let changes = try git.changes()
    guard changes.isEmpty else {
      throw ReleaseError(CleanCheckout.message("The checkout has uncommitted changes", changes: changes))
    }
    let main = try configuration.defaultBranch ?? git.defaultBranch(remote: configuration.remote)
    let allowed = configuration.branches ?? [main]
    let branch = try git.currentBranch()
    guard allowed.contains(branch) else {
      throw ReleaseError("Releases are made from \(allowed.joined(separator: ", ")), but the checkout is on \(branch).")
    }
    return (branch, branch != main)
  }

  func semanticNotes(_ semantic: (baseline: String?, commits: [ParsedCommit])) -> String {
    let written = ConventionalCommits.notes(for: semantic.commits)
    // An explicit version can release history without changes, which still needs notes.
    return written.isEmpty ? "No changes since \(semantic.baseline ?? "the start of the history")." : written
  }

  func generatedNotes(version: Version, tag: String, commit: String, previousTag: String?) throws -> String {
    guard let releaseNotes else {
      throw ReleaseError(
        "The \(configuration.changelogFormat.rawValue) changelog format is configured but there is nothing to generate the notes.")
    }
    let notes = try releaseNotes.notes(for: ReleaseNotesRequest(version: version, tag: tag, commit: commit, previousTag: previousTag))
    guard !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw ReleaseError("The generated release notes for \(tag) are empty.")
    }
    return notes
  }

  /// Checks everything a release needs that can be checked before preparing it, without changing anything: what `plan` checks,
  /// push access, and the repository rules. A failure runs the `onFailure` hooks and `failure-command` only when asked, as the preflight phase of a release does.
  @discardableResult
  public func preflight(bump: Bump?, date: String, channel: String? = nil, runsFailureCommand: Bool = false) throws -> ReleasePlan {
    let channel = channel ?? configuration.channel(of: bump)
    let progress = Progress(channel: channel)
    do {
      let plan = try plan(bump: bump, date: date, channel: channel)
      progress.plan = plan
      try checkAccess(plan)
      if plan.channel == nil, plan.unfinished == nil, configuration.publishes(to: .container), let containers {
        try containers.preview(plan.version)
      }
      report("Preflight passed for \(plan.version) as tag \(plan.tag) from \(plan.branch). Nothing was changed.")
      return plan
    } catch {
      if runsFailureCommand { announceFailure(error, progress: progress) }
      throw error
    }
  }

  /// Asks the remote to accept the push of a release, which sends nothing, so that missing permissions fail before anything
  /// changes. GitHub authorizes the connection itself, so a read-only token fails here.
  private func checkAccess(_ plan: ReleasePlan) throws {
    // A branch is pushed only with a release commit or a next version on it. A channel build pushes none.
    let pushesBranch: Bool
    var pullRequestBranch: String?
    if plan.channel != nil {
      pushesBranch = false
    } else if configuration.branchUpdates == .pullRequest {
      pushesBranch = false
      let branch = Self.pullRequestBranch(tag: plan.tag)
      if let commit = plan.unfinished {
        let lacks = try lacksPullRequest(
          TaggedRelease(version: plan.version, tag: plan.tag, commit: commit), head: git.head(), branch: plan.branch)
        if try lacks && git.remoteBranchTip(remote: configuration.remote, branch: branch) == nil { pullRequestBranch = branch }
      } else if try nextSection() != nil || !releasedReferences(for: plan.version).isEmpty || !hooks.isEmpty {
        pullRequestBranch = branch
      }
    } else if let tip = plan.behind, let commit = plan.unfinished {
      pushesBranch = try missingAtTip(plan, commit: commit, tip: tip)?.nextVersion ?? false
    } else if let commit = plan.unfinished {
      pushesBranch =
        try missing((plan.version, plan.tag, commit), head: try git.head(), maintenance: plan.maintenance, branch: plan.branch)?.nextVersion
        ?? false
    } else if configuration.branchUpdates == .none {
      pushesBranch = false
    } else {
      pushesBranch = try nextSection() != nil || !releasedReferences(for: plan.version).isEmpty
    }
    let branch = pushesBranch ? plan.branch : nil
    // A finished tag is not created again, and neither is the tag of an earlier build of the channel.
    let tag = plan.unfinished == nil && plan.earlierBuild == nil ? plan.tag : nil
    // A checkout that is behind has nothing to push from `HEAD`, so the branch's own tip is offered.
    var refspecs = branch.map { ["\(plan.behind ?? "HEAD"):refs/heads/\($0)"] } ?? []
    if branch == nil, let tag { refspecs.append("HEAD:refs/tags/\(tag)") }
    if let pullRequestBranch { refspecs.append("HEAD:refs/heads/\(pullRequestBranch)") }
    if !refspecs.isEmpty {
      do {
        try git.run(["push", "--dry-run", "--no-verify", "--quiet", configuration.remote] + refspecs)
      } catch {
        let message = (error as? ReleaseError)?.message ?? error.localizedDescription
        throw ReleaseError("Cannot push to \(configuration.remote). The release needs write access. \(message)")
      }
      report("Verified push access to \(branch ?? pullRequestBranch ?? tag ?? plan.tag).")
    }
    if let pullRequestBranch { for line in try rules?.check(pullRequestBranch: pullRequestBranch) ?? [] { report(line) } }
    if plan.channel == nil {
      let floating = try floatingTagMoves(plan.version, commit: plan.unfinished).moves.map(\.name)
      if !floating.isEmpty { for line in try rules?.check(floatingTags: floating) ?? [] { report(line) } }
    }
    if branch == nil, tag == nil { return }
    for line in try rules?.check(branch: branch, tag: tag) ?? [] { report(line) }
  }

  // MARK: Floating tags

  /// The floating tags that a release has to create or move, and why others are left alone. Without a commit, the release is
  /// still to be made. A tag never moves backwards, past a later release of its line.
  func floatingTagMoves(
    _ version: Version, commit: String?
  ) throws -> (moves: [(name: String, expected: String)], skipped: [String]) {
    guard !configuration.floatingTags.isEmpty, !version.isPrerelease else { return ([], []) }
    let tags = try git.remoteTagRefs(remote: configuration.remote)
    let releases: [(version: Version, commit: String)] = tags.compactMap { name, ref in
      guard name.hasPrefix(configuration.tagPrefix), let release = Version(String(name.dropFirst(configuration.tagPrefix.count))),
        !release.isPrerelease, !isChannelBuild(release)
      else { return nil }
      return (release, ref.commit)
    }
    var moves: [(name: String, expected: String)] = []
    var skipped: [String] = []
    for kind in configuration.floatingTags {
      let name = kind == .major ? "v\(version.major)" : "v\(version.major).\(version.minor)"
      let line = releases.filter {
        $0.version.major == version.major && (kind == .major || $0.version.minor == version.minor)
      }
      if line.contains(where: { $0.version > version }) { continue }
      // Swift Package Manager reads v1.2 as version 1.2.0 unless there is a release tag for 1.2.0, which wins.
      if kind == .minor,
        !["", "v"].contains(configuration.tagPrefix) || (version.patch != 0 && !line.contains { $0.version.patch == 0 })
      {
        skipped.append(
          "Warning: \(name) is not moved, since Swift Package Manager would read it as \(version.major).\(version.minor).0, which has no release tag."
        )
        continue
      }
      let current = tags[name]
      if let current {
        if current.commit == commit { continue }
        guard line.contains(where: { $0.commit == current.commit }) else {
          throw ReleaseError(
            "The tag \(name) points at a commit without a release tag of its line. Check it, and delete it to let spr move it.")
        }
      }
      moves.append((name, current?.object ?? ""))
    }
    return (moves, skipped)
  }

  private func moveFloatingTags(_ version: Version, commit: String) throws {
    let (moves, skipped) = try floatingTagMoves(version, commit: commit)
    for line in skipped { report(line) }
    guard !moves.isEmpty else { return }
    try git.moveRemoteTags(remote: configuration.remote, commit: commit, tags: moves)
    report("Moved \(moves.map(\.name).joined(separator: " and ")) to \(version).")
  }

  private func describeFloatingTags(_ version: Version, commit: String?) throws {
    let (moves, skipped) = try floatingTagMoves(version, commit: commit)
    for line in skipped { report(line) }
    if !moves.isEmpty { report("\(moves.map(\.name).joined(separator: " and ")) would be moved to \(version).") }
  }

  // MARK: Finishing an earlier release

  /// A release that an earlier run tagged and pushed and did not finish, or nil when there is none to finish. An exact version
  /// finds its tag anywhere in the history of the branch. Otherwise only the checked out commit counts, or its parent when the
  /// checkout is the next development commit, so that a release followed by other work is never picked up by accident. Nothing is
  /// taken from a saved state: what the release still lacks is read from the remote, the host and the files.
  private func unfinishedRelease(bump: Bump?, date: String) throws -> ReleasePlan? {
    guard try git.changes().isEmpty else { return nil }
    let main = try configuration.defaultBranch ?? git.defaultBranch(remote: configuration.remote)
    let branch = try git.currentBranch()
    let head = try git.head()
    guard (configuration.branches ?? [main]).contains(branch),
      try git.remoteBranchTip(remote: configuration.remote, branch: branch) == head
    else { return nil }

    var releases: [(version: Version, tag: String, commit: String)] = []
    for (tag, commit) in try git.remoteTags(remote: configuration.remote) where tag.hasPrefix(configuration.tagPrefix) {
      if let version = Version(String(tag.dropFirst(configuration.tagPrefix.count))), !isChannelBuild(version) {
        releases.append((version, tag, commit))
      }
    }

    var positions = [head]
    if try git.subject(of: head).hasPrefix(Self.nextIterationSubject), let parent = try git.parent(of: head) {
      positions.append(parent)
    }
    // Only a tag that `spr` made has the notes to finish its release with, so no other tag counts.
    let atCheckout = releases.filter { positions.contains($0.commit) }.sorted { $0.version > $1.version }
    var candidate: (release: (version: Version, tag: String, commit: String), notes: String)?
    for release in atCheckout {
      if let notes = try releaseTagNotes(tag: release.tag, version: release.version) {
        candidate = (release, notes)
        break
      }
    }
    if case .exact(let version)? = bump, candidate?.release.version != version {
      guard let named = releases.first(where: { $0.version == version }) else {
        if let unfinished = candidate?.release,
          try missing(unfinished, head: head, maintenance: branch != main, branch: branch)?.blocksOthers == true
        {
          throw ReleaseError(
            "\(unfinished.tag) is tagged, but its release is not finished. Run spr release \(unfinished.version) to finish it first.")
        }
        return nil
      }
      // Only a release of the branch can be finished from it. The commit of a tag-only release is not in the history.
      let tagged = TaggedRelease(version: named.version, tag: named.tag, commit: named.commit)
      try fetchTags([tagged])
      guard try belongs(tagged, to: head),
        let notes = try releaseTagNotes(tag: named.tag, version: named.version)
      else { return nil }
      candidate = (named, notes)
    }
    guard let candidate, let lacking = try missing(candidate.release, head: head, maintenance: branch != main, branch: branch) else {
      return nil
    }
    // Wrong flags alone do not take over a run that asks for another release.
    if !lacking.blocksOthers, let bump, bump != .exact(candidate.release.version) { return nil }
    try checkPublishing(configuration.destinations)
    let release = candidate.release
    return ReleasePlan(
      branch: branch, maintenance: branch != main, latest: try latestVersion(mergedInto: "HEAD"), version: release.version,
      next: release.version.nextDevelopment, tag: release.tag, date: date, notes: candidate.notes, unfinished: release.commit)
  }

  /// The release of a rerun from the commit it was made from, once its release commit is pushed: the branch has a release that
  /// `spr` tagged on a child of the checked out commit. Nil for a checkout that is behind for another reason, or a run that asks
  /// for another release.
  private func rerunFromSource(bump: Bump?, date: String, branch: String, maintenance: Bool) throws -> ReleasePlan? {
    let head = try git.head()
    let tip = try git.fetchCommit(remote: configuration.remote, ref: "refs/heads/\(branch)")
    guard try git.isAncestor(head, of: tip) else { return nil }
    var releases: [(version: Version, tag: String, commit: String)] = []
    for (tag, commit) in try git.remoteTags(remote: configuration.remote) where tag.hasPrefix(configuration.tagPrefix) {
      guard let version = Version(String(tag.dropFirst(configuration.tagPrefix.count))), !isChannelBuild(version),
        try git.hasCommit(commit), try git.parent(of: commit) == head, try git.isAncestor(commit, of: tip),
        try git.subject(of: commit) == "Release \(version)"
      else { continue }
      releases.append((version, tag, commit))
    }
    for release in releases.sorted(by: { $0.version > $1.version }) {
      if case .exact(let version)? = bump, version != release.version { continue }
      guard let notes = try releaseTagNotes(tag: release.tag, version: release.version) else { continue }
      // A fast-forward leaves submodules where they are, so the release would be built with other contents than it was tagged with.
      // Each line starts with the two modes, and 160000 is the mode of a submodule.
      let diff = ["diff", "--raw", "--no-renames", "--ignore-submodules=none", head, tip]
      let modes = try git.run(diff).split(separator: "\n").map { $0.prefix(15) }
      guard !modes.contains(where: { $0.contains("160000") }) else {
        // Assets are built at the release commit, which a checkout with other submodule contents cannot do.
        let advice =
          configuration.assets.isEmpty
          ? "If the release lacks anything, check out \(branch) and run spr release \(release.version)."
          : "spr cannot build its assets again, so make anything that the release lacks by hand."
        throw ReleaseError(
          "This commit was already released as \(release.tag), but a submodule changed on \(branch) since. " + advice)
      }
      try checkPublishing(configuration.destinations)
      return ReleasePlan(
        branch: branch, maintenance: maintenance, latest: try latestVersion(mergedInto: "HEAD"), version: release.version,
        next: release.version.nextDevelopment, tag: release.tag, date: date, notes: notes, unfinished: release.commit, behind: tip)
    }
    return nil
  }

  /// What the release of a rerun from its source commit lacks, read at the tip of its branch in a temporary worktree, so that
  /// the checkout stays as it is.
  private func missingAtTip(_ plan: ReleasePlan, commit: String, tip: String) throws -> Missing? {
    // Only files of the repository itself are read, so submodules are not fetched.
    try inTemporaryWorktree(submodules: false) { copy in
      try copy.git.detach(at: tip)
      return try copy.missing((plan.version, plan.tag, commit), head: tip, maintenance: plan.maintenance, branch: plan.branch)
    }
  }

  /// Moves a checkout that is behind the release it was rerun for up to its branch, and finishes what the release lacks. Nothing
  /// else is released, whatever landed since. A dry run is already in a temporary worktree, and only moves that.
  private func catchUp(_ plan: ReleasePlan, commit: String, tip: String, dryRun: Bool, progress: Progress) throws -> ReleasePlan {
    report("This commit was already released as \(plan.tag).")
    guard try git.remoteBranchTip(remote: configuration.remote, branch: plan.branch) == tip else {
      throw ReleaseError("\(configuration.remote)/\(plan.branch) moved during this run. Run it again.")
    }
    if dryRun {
      try git.detach(at: tip)
      report("\(plan.branch) would be fast-forwarded to \(tip.prefix(7)).")
    } else {
      try git.run(["-c", "core.hooksPath=/dev/null", "merge", "--ff-only", "--quiet", tip])
      report("Fast-forwarded \(plan.branch) to \(tip.prefix(7)).")
    }
    let changes = try git.changes()
    guard changes.isEmpty else {
      throw ReleaseError(CleanCheckout.message("The checkout has uncommitted changes", changes: changes))
    }
    if try missing((plan.version, plan.tag, commit), head: tip, maintenance: plan.maintenance, branch: plan.branch) != nil {
      return try performFinish(plan: plan, commit: commit, dryRun: dryRun, progress: progress)
    }
    return try reportFinished(plan, commit: commit, dryRun: dryRun, progress: progress)
  }

  /// Verifies a release that a rerun found complete.
  private func reportFinished(_ plan: ReleasePlan, commit: String, dryRun: Bool, progress: Progress) throws -> ReleasePlan {
    progress.releaseCommit = commit
    if !dryRun { try step(.verify, plan: plan, dryRun: false) { try verify(plan: plan, releaseCommit: commit) } }
    var plan = plan
    if configuration.branchUpdates == .pullRequest { plan.pullRequest = try existingPullRequest(plan) }
    report("Released \(plan.version), and nothing of it is left to finish.")
    if configuration.publishes(to: .container) {
      report("Run spr containers \(plan.version) to publish any container image that a registry lacks.")
    }
    if dryRun { report("Dry run: nothing was changed.") }
    return plan
  }

  /// What a tagged release still lacks.
  struct Missing: Equatable {
    var release = false
    /// The GitHub Release is marked wrongly as a prerelease, or as the latest release.
    var flags = false
    var assets = false
    var nextVersion = false
    var floatingTags = false
    /// The pull request with the release commit and the next version, which has never been opened.
    var pullRequest = false

    /// Whether another release has to wait for this one. Wrong flags alone do not stop it.
    var blocksOthers: Bool { release || assets || nextVersion || floatingTags || pullRequest }
  }

  /// What the release at a tag lacks, or nil when it has everything that can be checked.
  func missing(_ release: (version: Version, tag: String, commit: String), head: String, maintenance: Bool, branch: String) throws
    -> Missing?
  {
    var missing = Missing()
    if configuration.publishes(to: .github), let host {
      missing.release = try !host.releaseExists(tag: release.tag)
      if !missing.release { missing.flags = try wrongFlags(release.version, tag: release.tag, maintenance: maintenance, host: host) != nil }
    }
    if !configuration.assets.isEmpty, let host {
      // The inventory is uploaded last, so a release that has it has every asset.
      missing.assets =
        try missing.release
        || !host.assetNames(tag: release.tag).contains(
          AssetInventory.fileName(name: try assetInventoryName(), version: release.version.description))
    }
    if configuration.branchUpdates == .pullRequest {
      missing.pullRequest = try lacksPullRequest(
        TaggedRelease(version: release.version, tag: release.tag, commit: release.commit), head: head, branch: branch)
    } else {
      missing.nextVersion = try lacksNextVersion(release.version, commit: release.commit, head: head)
    }
    missing.floatingTags = try !floatingTagMoves(release.version, commit: release.commit).moves.isEmpty
    return missing == Missing() ? nil : missing
  }

  /// The tags of later final releases, newest first. The tags of the remote count, since this checkout may lack one.
  private func laterTags(_ version: Version) throws -> [String] {
    try git.remoteTags(remote: configuration.remote).keys.compactMap { tag -> (version: Version, tag: String)? in
      guard tag.hasPrefix(configuration.tagPrefix), let other = Version(String(tag.dropFirst(configuration.tagPrefix.count))),
        !other.isPrerelease, !isChannelBuild(other), other > version
      else { return nil }
      return (other, tag)
    }.sorted { $0.version > $1.version }.map(\.tag)
  }

  private func isPrerelease(_ version: Version) -> Bool { version.isPrerelease || isChannelBuild(version) }

  /// The flags a new release of a version has. A patch to an older version and a prerelease must not take the latest release.
  private func flags(_ version: Version, maintenance: Bool) throws -> ReleaseFlags {
    let latest = try !maintenance && !version.isPrerelease && laterTags(version).isEmpty
    return ReleaseFlags(latest: latest, prerelease: isPrerelease(version))
  }

  /// The flags an existing release should have and the newest later release that is published, or nil when its flags are right
  /// or cannot be read.
  private func wrongFlags(_ version: Version, tag: String, maintenance: Bool, host: ReleaseHost) throws -> (
    current: ReleaseFlags, wanted: ReleaseFlags, newest: String?
  )? {
    guard let current = try host.releaseFlags(tag: tag) else { return nil }
    let later = try laterTags(version)
    // A later release without a published GitHub Release, or marked as a prerelease, was withdrawn or is not finished.
    let newest = try later.first { try host.releaseExists(tag: $0) && host.releaseFlags(tag: $0)?.prerelease == false }
    var latest = !isPrerelease(version) && newest == nil
    // The branch of this run need not be the one the release was made from, and a withdrawn release cannot take the mark, so
    // only a published later release takes it away.
    if latest, maintenance || !later.isEmpty { latest = current.latest }
    // Another package of the repository, with another tag prefix, keeps the mark it has.
    if latest, !current.latest, let other = try host.latestReleaseTag(), !isOwnTag(other) { latest = false }
    let wanted = ReleaseFlags(latest: latest, prerelease: isPrerelease(version))
    return current == wanted ? nil : (current, wanted, newest)
  }

  private func isOwnTag(_ tag: String) -> Bool {
    tag.hasPrefix(configuration.tagPrefix) && Version(String(tag.dropFirst(configuration.tagPrefix.count))) != nil
  }

  private func correctFlags(_ version: Version, tag: String, maintenance: Bool, host: ReleaseHost) throws {
    guard let wrong = try wrongFlags(version, tag: tag, maintenance: maintenance, host: host) else { return }
    try host.updateRelease(tag: tag, latest: wrong.wanted.latest, prerelease: wrong.wanted.prerelease)
    // GitHub may keep showing a release as the latest until another one is marked.
    if wrong.current.latest, !wrong.wanted.prerelease, let newest = wrong.newest {
      try host.updateRelease(tag: newest, latest: true, prerelease: false)
    }
    if try host.releaseFlags(tag: tag) == wrong.wanted {
      report("Corrected the flags of the GitHub Release \(tag).")
    } else {
      report("Warning: the flags of the GitHub Release \(tag) are still wrong. Correct them on GitHub.")
    }
  }

  /// The error of a release that failed after its tag was pushed. A hook can fail when nothing of the release is missing, and then
  /// there is nothing to run again for.
  private func unfinished(_ plan: ReleasePlan, commit: String, message: String, adding: String = "") -> ReleaseError {
    do {
      if try missing((plan.version, plan.tag, commit), head: try git.head(), maintenance: plan.maintenance, branch: plan.branch) == nil {
        return ReleaseError("\(message) Released \(plan.version), and nothing of it is left to finish.\(adding)")
      }
    } catch {
      // What is missing cannot be read now, so a rerun will tell.
    }
    return ReleaseError("\(message) The tag \(plan.tag) is pushed, so run spr release \(plan.version) to finish the release.\(adding)")
  }

  /// Whether the next development version of a release still has to be started. That is on top of the release commit, or on top of
  /// the commits that landed after it when nothing there has moved on from the release.
  func lacksNextVersion(_ version: Version, commit: String, head: String) throws -> Bool {
    // Only a release that committed something is followed by a commit, except one through a pull request, which can hold only that.
    guard configuration.nextVersion != .disabled,
      try configuration.branchUpdates == .pullRequest || git.subject(of: commit) == "Release \(version)"
    else { return false }
    // A tag-only release starts none, also after the setting changes.
    guard try git.trailer(Self.branchUpdatesTrailer, of: commit) == nil else { return false }
    // Whether each reference has the released version, and whether any of them would change for the next one.
    let released = try !referencesChange(configuration.versionReferences, to: version)
    let behind = try referencesChange(configuration.versionReferences, to: version.nextDevelopment)
    let section = try releasedSection(commit: commit) != nil && (try? nextSection()) == nil
    if commit == head { return behind || section }
    // After later commits, a newer release, or a version that was set by hand, leaves nothing to start.
    guard try latestVersion(mergedInto: "HEAD").map({ $0 <= version }) ?? true else { return false }
    return (released && behind) || section
  }

  /// The section that a release commit released, read from the changelog of its parent, or nil when it released none.
  private func releasedSection(commit: String) throws -> Changelog.Section? {
    guard configuration.workflow == .numeric, configuration.changelogFormat != .githubReleaseNotes,
      let parent = try git.parent(of: commit)
    else { return nil }
    let text = try git.run(["show", "\(parent):./\(configuration.changelog)"])
    return try? Changelog(text, format: configuration.changelogFormat).nextSection()
  }

  /// The notes in the annotated tag of a release, or nil when the tag is not one that `spr` made.
  func releaseTagNotes(tag: String, version: Version) throws -> String? {
    var object = "refs/tags/\(tag)"
    if try !git.localTagExists(tag) {
      try git.run(["fetch", "--quiet", "--no-tags", "--refmap=", configuration.remote, object])
      object = "FETCH_HEAD"
    }
    let subject = "Release \(version)\n\n"
    guard let message = try git.tagMessage(object), message.hasPrefix(subject) else { return nil }
    return String(message.dropFirst(subject.count))
  }

  /// Finishes a release whose tag is pushed: the assets are built again from the tagged commit, and only what is missing is made.
  private func performFinish(plan: ReleasePlan, commit: String, dryRun: Bool, progress: Progress) throws -> ReleasePlan {
    let head = try git.head()
    guard let missing = try missing((plan.version, plan.tag, commit), head: head, maintenance: plan.maintenance, branch: plan.branch) else {
      report("This commit was already released as \(plan.tag).")
      return try reportFinished(plan, commit: commit, dryRun: dryRun, progress: progress)
    }
    report(
      "An earlier run tagged \(plan.tag) at \(commit.prefix(7)) and did not finish its release, so this run finishes it.")
    if dryRun {
      if missing.release { report("The GitHub Release \(plan.tag) would be created, with the notes of its tag.") }
      if missing.assets {
        if commit != head { try git.detach(at: commit) }
        let source = try sourceCommit(of: commit, version: plan.version)
        if let retained = try step(
          .build, plan: plan, dryRun: true, source: source, { try buildAssets(plan: plan, releaseCommit: commit, source: source) })
        {
          defer { try? FileManager.default.removeItem(at: retained.directory) }
          try checkHead(commit)
          try checkAndAttest(retained, plan: plan, dryRun: true)
        }
        report("The assets would be built again from the tagged commit, and the missing ones attached.")
      }
      if missing.flags { report("The flags of the GitHub Release \(plan.tag) would be corrected.") }
      if missing.floatingTags { try describeFloatingTags(plan.version, commit: commit) }
      if missing.nextVersion { report("\(plan.next) would be started.") }
      if missing.pullRequest {
        report("A pull request from \(Self.pullRequestBranch(tag: plan.tag)) would be opened to \(plan.branch).")
      }
      report("Dry run: nothing was changed.")
      report(plan.notes)
      return plan
    }
    progress.releaseCommit = commit

    var retained: RetainedAssets?
    // Kept after a failure, so that missing assets can be attached by hand.
    var keep = false
    defer { if let retained, !keep { try? FileManager.default.removeItem(at: retained.directory) } }
    do {
      if missing.assets {
        if commit != head { try git.detach(at: commit) }
        do {
          let source = try sourceCommit(of: commit, version: plan.version)
          retained = try step(.build, plan: plan, dryRun: false, source: source) {
            try buildAssets(plan: plan, releaseCommit: commit, source: source)
          }
          try checkHead(commit)
        } catch {
          if commit != head { checkOutAgain(plan.branch) }
          throw error
        }
        if commit != head { try git.checkout(plan.branch) }
        if let retained { try checkAndAttest(retained, plan: plan, dryRun: false) }
      }
      let hosts = missing.release || missing.assets || missing.flags
      if hosts, configuration.publishes(to: .github) { try runHooks(hooks.before(.host), .host, plan: plan, dryRun: false) }
      if configuration.publishes(to: .github), let host {
        if missing.release {
          let latest = try flags(plan.version, maintenance: plan.maintenance).latest
          try host.createRelease(
            tag: plan.tag, title: plan.tag, notes: plan.notes, latest: latest, prerelease: plan.version.isPrerelease)
          report("Created the GitHub Release \(plan.tag).")
        } else {
          report("The GitHub Release \(plan.tag) already exists.")
          try correctFlags(plan.version, tag: plan.tag, maintenance: plan.maintenance, host: host)
        }
      }
      if let retained, let host {
        try retained.verify()
        let uploaded = try host.attachAssets(tag: plan.tag, assets: retained.all, from: retained.directory)
        report("Attached \(retained.all.count) assets to the GitHub Release \(plan.tag), \(uploaded.count) uploaded.")
      }
      if hosts, configuration.publishes(to: .github) { try runHooks(hooks.after(.host), .host, plan: plan, dryRun: false) }
      if missing.floatingTags { try moveFloatingTags(plan.version, commit: commit) }
      if missing.nextVersion { try startNextVersion(plan: plan, like: try releasedSection(commit: commit)) }
      try step(.verify, plan: plan, dryRun: false) { try verify(plan: plan, releaseCommit: commit) }
    } catch {
      if let retained {
        keep = true
        report("The retained assets are in \(retained.directory.path).")
      }
      let message = (error as? ReleaseError)?.message ?? error.localizedDescription
      throw unfinished(plan, commit: commit, message: message)
    }
    var failures: [String] = []
    if configuration.publishes(to: .container), let containers {
      if let retained {
        do {
          try retained.verify()
          try step(.publish, plan: plan, dryRun: false) {
            try containers.publish(plan.version, directory: retained.directory, assets: imageCandidates(retained))
          }
        } catch {
          failures.append(Self.unpublished(error, version: plan.version))
        }
      } else {
        report("Run spr containers \(plan.version) to publish any container image that a registry lacks.")
      }
    }
    var plan = plan
    if configuration.branchUpdates == .pullRequest {
      do {
        plan.pullRequest =
          missing.pullRequest ? try openMissingPullRequest(plan, releaseCommit: commit) : try existingPullRequest(plan)
      } catch {
        failures.append(Self.unopened(error, version: plan.version))
      }
    }
    try checkPublished(plan.version, failures: failures)
    waitForPackageIndex(plan: plan, progress: progress)
    report("Released \(plan.version).")
    return plan
  }

  /// Opens the pull request of a release that an earlier run published, with the next version made again from the release commit.
  private func openMissingPullRequest(_ plan: ReleasePlan, releaseCommit: String) throws -> String? {
    let source = try sourceCommit(of: releaseCommit, version: plan.version)
    try git.detach(at: releaseCommit)
    defer { checkOutAgain(plan.branch) }
    try startNextVersion(plan: plan, like: releaseCommit == source ? nil : try releasedSection(commit: releaseCommit))
    return try openPullRequest(plan, releaseCommit: releaseCommit, source: source)
  }

  private func checkOutAgain(_ branch: String) {
    do {
      try git.checkout(branch)
    } catch {
      report("Warning: could not check out \(branch) again: \((error as? ReleaseError)?.message ?? error.localizedDescription)")
    }
  }

  /// The checks of what a release or a channel build needs to tag and publish, which change nothing.
  func checkPublishing(_ destinations: [Configuration.Destination]) throws {
    // The release commit and the annotated tag both record who made them.
    guard try git.hasIdentity() else {
      throw ReleaseError("Git does not know who is releasing. Set user.name and user.email.")
    }
    if destinations.contains(.container) && containers == nil {
      throw ReleaseError("\(Configuration.fileName) has containers but there is nothing to publish them.")
    }
    if destinations.contains(.github) && host == nil {
      throw ReleaseError("The github destination is configured but there is no host to create the release.")
    }
    if !configuration.assets.isEmpty {
      _ = try assetInventoryName()
      if case .generate = configuration.sbom { try SBOMGenerator(runner: runner, root: root).check() }
    }
    if let attester {
      guard !configuration.assets.isEmpty else {
        throw ReleaseError(
          "Attestations cover release assets, and \(Configuration.fileName) has none. Swift Package Manager resolves the release from its tag, so there is no package archive to attest."
        )
      }
      try checkSBOM(attester.kinds)
      try attester.prepare()
    }
    if !configuration.download.isEmpty {
      guard fetcher != nil else { throw ReleaseError("\(Configuration.fileName) has downloads but there is nothing to fetch them.") }
      // Checked again before downloading, but a directory that cannot be used is better found before anything changes.
      try Downloads.check(configuration.download, root: root, runner: runner)
    }
  }

  /// What a release has done so far, for the `success-command` and `failure-command` commands.
  private final class Progress {
    /// The channel that was asked for, which is known before there is a plan.
    let channel: String?
    var plan: ReleasePlan?
    var releaseCommit: String?
    /// What `SPR_VERIFICATION` says.
    var verification = "verified"

    init(channel: String?) { self.channel = channel }
  }

  /// Plans the release and, unless this is a dry run, performs it, then runs `success-command` or `failure-command`.
  /// With a channel, or the exact version of a build, it releases the next build of that prerelease channel instead.
  @discardableResult
  public func run(bump: Bump?, date: String, dryRun: Bool, channel: String? = nil) throws -> ReleasePlan {
    let channel = channel ?? configuration.channel(of: bump)
    // A dry run changes nothing, so there is nothing to report to the callbacks.
    if dryRun { return try perform(bump: bump, date: date, dryRun: true, channel: channel, progress: Progress(channel: channel)) }
    let progress = Progress(channel: channel)
    let plan: ReleasePlan
    do {
      plan = try perform(bump: bump, date: date, dryRun: false, channel: channel, progress: progress)
    } catch {
      announceFailure(error, progress: progress)
      throw error
    }
    do {
      for hook in hooks.successHooks { try hook(plan) }
    } catch {
      let message = (error as? ReleaseError)?.message ?? error.localizedDescription
      throw ReleaseError("Released \(plan.version), but a success hook failed: \(message)")
    }
    if let command = configuration.successCommand {
      do {
        try runCallback(command, status: "success", progress: progress, error: nil)
      } catch {
        let message = (error as? ReleaseError)?.message ?? error.localizedDescription
        throw ReleaseError("Released \(plan.version), but the success command failed: \(message)")
      }
    }
    return plan
  }

  /// Runs the failure hooks and `failure-command`. Their own failures are only reported.
  private func announceFailure(_ error: Error, progress: Progress) {
    for hook in hooks.failureHooks {
      do {
        try hook(error, progress.plan)
      } catch {
        report("Warning: a failure hook failed: \((error as? ReleaseError)?.message ?? error.localizedDescription)")
      }
    }
    if let command = configuration.failureCommand {
      do {
        let message = (error as? ReleaseError)?.message ?? error.localizedDescription
        try runCallback(command, status: "failure", progress: progress, error: message)
      } catch {
        // The release already failed, and its error is the one that matters.
        report("Warning: the failure command failed: \((error as? ReleaseError)?.message ?? error.localizedDescription)")
      }
    }
  }

  /// Runs a callback in the root with the release status and what is known about the release as `SPR_` variables. Every variable
  /// is set, empty when it is not known, so that a value from the environment `spr` runs in cannot pass for one.
  private func runCallback(_ command: [String], status: String, progress: Progress, error: String?) throws {
    let environment = [
      "SPR_STATUS": status,
      "SPR_RELEASE_VERSION": progress.plan?.version.description ?? "",
      "SPR_TAG": progress.plan?.tag ?? "",
      "SPR_NEXT_VERSION": nextDevelopmentVersion(progress.plan),
      "SPR_CHANNEL": progress.channel ?? "",
      "SPR_RELEASE_COMMIT": progress.releaseCommit ?? "",
      "SPR_ERROR": error ?? "",
      "SPR_VERIFICATION": status == "success" ? progress.verification : "",
    ]
    report("Running \(command.joined(separator: " ")).")
    try runner.output(command[0], Array(command.dropFirst()), in: root, environment: environment)
  }

  /// The next development version of a release, empty for a channel build, which starts none, or when `next-version` is `disabled`.
  private func nextDevelopmentVersion(_ plan: ReleasePlan?) -> String {
    guard let plan, plan.channel == nil, configuration.nextVersion != .disabled else { return "" }
    return plan.next.description
  }

  private func perform(bump: Bump?, date: String, dryRun: Bool, channel: String?, progress: Progress) throws -> ReleasePlan {
    let plan = try plan(bump: bump, date: date, channel: channel)
    progress.plan = plan
    try checkAccess(plan)
    if dryRun { return try inTemporaryWorktree { try $0.carryOut(plan, dryRun: true, progress: progress) } }
    return try carryOut(plan, dryRun: false, progress: progress)
  }

  /// Runs a dry run in a temporary worktree of the checked out commit, so that nothing it writes, commits, or downloads touches
  /// the checkout or a later release.
  private func inTemporaryWorktree<Result>(submodules: Bool = true, _ body: (ReleaseWorkflow) throws -> Result) throws -> Result {
    let prefix = try git.run(["rev-parse", "--show-prefix"])
    let top = URL(fileURLWithPath: try git.run(["rev-parse", "--show-toplevel"]))
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("spr-dry-run-\(UUID().uuidString)")
    // The same directory name, since Swift Package Manager names a package that is a path dependency after its directory.
    let worktree = temporary.appendingPathComponent(top.lastPathComponent)
    defer {
      _ = try? git.run(["worktree", "remove", "--force", worktree.path])
      try? FileManager.default.removeItem(at: temporary)
    }
    try git.run(["-c", "core.hooksPath=/dev/null", "worktree", "add", "--quiet", "--detach", worktree.path, "HEAD"])
    if submodules, FileManager.default.fileExists(atPath: worktree.appendingPathComponent(".gitmodules").path) {
      try Git(runner: runner, root: worktree).run(["submodule", "update", "--init", "--recursive", "--quiet"])
    }
    var copy = self
    copy.root = prefix.isEmpty ? worktree : worktree.appendingPathComponent(prefix, isDirectory: true)
    return try body(copy)
  }

  private func carryOut(_ plan: ReleasePlan, dryRun: Bool, progress: Progress) throws -> ReleasePlan {
    if plan.channel != nil { return try performBuild(plan: plan, dryRun: dryRun, progress: progress) }
    if let commit = plan.unfinished, let tip = plan.behind {
      return try catchUp(plan, commit: commit, tip: tip, dryRun: dryRun, progress: progress)
    }
    if let commit = plan.unfinished { return try performFinish(plan: plan, commit: commit, dryRun: dryRun, progress: progress) }
    report("Releasing \(plan.version) as tag \(plan.tag) from \(plan.branch)" + (plan.latest.map { ", after \($0)." } ?? "."))
    if plan.version.isPrerelease, configuration.publishes(to: .github) {
      report("\(plan.version) is a prerelease, so its GitHub Release is marked as one, and not as the latest release.")
    }
    let tagOnly = configuration.branchUpdates == .none
    let offBranch = configuration.branchUpdates != .push
    if tagOnly { report("Only the tag is pushed, and \(plan.branch) stays as it is.") }
    if configuration.branchUpdates == .pullRequest {
      report("Only the tag is pushed, and a pull request brings the release to \(plan.branch).")
    }
    let section = tagOnly ? nil : try nextSection()
    if section == nil, !dryRun, !tagOnly || configuration.workflow == .semantic || configuration.changelogFormat == .githubReleaseNotes {
      // Printed before anything changes, so a release that stops later can be finished with the same notes.
      report("Generated the release notes:")
      report(plan.notes)
    }

    // Prepare the release commit.
    var changed = section == nil ? [] : [configuration.changelog]
    let before = hooks.isEmpty ? nil : try git.changes()
    let start = try git.head()
    // A release commit that is not pushed to the branch is made on none, so checking out the branch again puts its files back.
    if offBranch, !dryRun { try git.detach() }
    defer { if offBranch, !dryRun { checkOutAgain(plan.branch) } }
    do {
      try step(.prepare, plan: plan, dryRun: dryRun, source: start) {
        if let section {
          try write(
            readChangelog().releasing(
              section, version: plan.version, date: plan.date, tagPrefix: configuration.tagPrefix
            ).text, to: configuration.changelog)
        }
        try setReferences(releasedReferences(for: plan.version), to: plan.version, changed: &changed)
      }
      if let before, hooks.surrounds(.prepare) { changed += try hookEdits(since: before, besides: changed) }
      // The files can have the version already, and then the source commit itself is the release.
      if offBranch { changed = try changed.filter { try git.hasChanges($0) } }
      try checkSourceCommit(start, changed: changed, since: before)
      if !changed.isEmpty { report("Updated \(changed.joined(separator: ", ")).") }
      try step(.validate, plan: plan, dryRun: dryRun, source: start) { try runValidate(changed: changed, version: plan.version) }
      if !changed.isEmpty { try runHooks(hooks.before(.commit), .commit, plan: plan, dryRun: dryRun, source: start) }
    } catch {
      // Nothing has been committed, so put the files back as they were.
      undoEdits(changed, since: before)
      throw error
    }

    // Without a changelog or references, nothing changes, so the checked out commit is the release.
    do {
      if !changed.isEmpty { try commitRelease(changed, version: plan.version, dryRun: dryRun, branchUpdates: configuration.branchUpdates) }
    } catch {
      undoEdits(changed, since: before)
      throw error
    }
    let releaseCommit = try git.head()
    var retained: RetainedAssets?
    var tagged = false
    do {
      if !changed.isEmpty { try runHooks(hooks.after(.commit), .commit, plan: plan, dryRun: dryRun, source: start) }
      let builds = !configuration.assets.isEmpty
      if builds { try runHooks(hooks.before(.build), .build, plan: plan, dryRun: dryRun, source: start) }
      try checkSourceCommit(start, since: before)
      retained = try buildAssets(plan: plan, releaseCommit: releaseCommit, source: start)
      if let retained { try checkAndAttest(retained, plan: plan, dryRun: dryRun) }
      if builds { try runHooks(hooks.after(.build), .build, plan: plan, dryRun: dryRun, source: start) }
      // A dry run finds it too, though it makes no tag.
      try checkHead(releaseCommit)
      // The tag keeps the notes, so a release that stops after the push can be finished with the text it would have published.
      if !dryRun {
        try runHooks(hooks.before(.tag), .tag, plan: plan, dryRun: false)
        try checkSourceCommit(start, since: before)
        try checkHead(releaseCommit)
        try git.tag(plan.tag, message: Self.tagMessage(plan))
        tagged = true
        try runHooks(hooks.after(.tag), .tag, plan: plan, dryRun: false)
        try runHooks(hooks.before(.push), .push, plan: plan, dryRun: false)
        try checkHead(releaseCommit)
        try checkTag(plan.tag, releaseCommit)
      }
    } catch {
      // There is no release commit to undo, only what a hook changed.
      if configuration.tagUpdates == .none, before != nil { undoEdits([], since: before) }
      if let retained { try? FileManager.default.removeItem(at: retained.directory) }
      // Nothing is tagged or pushed, so undo the release commit and the checkout can release again.
      let failure = error as? ReleaseError ?? ReleaseError(error.localizedDescription)
      if tagged { try? git.deleteLocalTag(plan.tag) }
      // The worktree of a dry run is removed with its commit.
      guard releaseCommit != start, !dryRun, configuration.tagUpdates == .commit else { throw failure }
      do {
        // A hook can leave another branch checked out, whose commits are not the release's to undo.
        if configuration.branchUpdates == .push, try git.currentBranch() != plan.branch { throw failure }
        try git.undoCommits(to: start)
      } catch {
        throw ReleaseError(
          "\(failure.message) The release commit \(releaseCommit.prefix(7)) is not pushed; reset \(plan.branch) to \(start.prefix(7)).")
      }
      throw ReleaseError("\(failure.message) Undid the release commit, which was not pushed.")
    }
    if dryRun {
      if let retained { try? FileManager.default.removeItem(at: retained.directory) }
      try describeRelease(plan, assets: retained?.all.map(\.name) ?? [])
      return plan
    }
    // Only a tagged commit is reported, since a commit that failed before the tag is undone.
    progress.releaseCommit = releaseCommit
    report(
      changed.isEmpty ? "Tagged \(releaseCommit.prefix(7)) as \(plan.tag)." : "Committed \(releaseCommit.prefix(7)) and tagged \(plan.tag)."
    )

    do {
      try push(plan: plan, releaseCommit: releaseCommit, start: start)
    } catch {
      if let retained { try? FileManager.default.removeItem(at: retained.directory) }
      throw error
    }

    // From here on the release is public, so failures say what already happened.
    do {
      report(
        offBranch
          ? "Pushed \(plan.tag) to \(configuration.remote), and no branch."
          : "Pushed \(plan.branch) and \(plan.tag) to \(configuration.remote).")
      try runHooks(hooks.after(.push), .push, plan: plan, dryRun: false)
      if configuration.publishes(to: .github), let host {
        try runHooks(hooks.before(.host), .host, plan: plan, dryRun: false)
        // A patch to an older version and a prerelease must not replace the latest release.
        try host.createRelease(
          tag: plan.tag, title: plan.tag, notes: plan.notes, latest: try flags(plan.version, maintenance: plan.maintenance).latest,
          prerelease: plan.version.isPrerelease)
        report("Created the GitHub Release \(plan.tag).")
      }
      if let retained, let host {
        try retained.verify()
        let uploaded = try host.attachAssets(tag: plan.tag, assets: retained.all, from: retained.directory)
        report("Attached \(retained.all.count) assets to the GitHub Release \(plan.tag), \(uploaded.count) uploaded.")
      }
      if configuration.publishes(to: .github), host != nil { try runHooks(hooks.after(.host), .host, plan: plan, dryRun: false) }
      try moveFloatingTags(plan.version, commit: releaseCommit)
      try startNextVersion(plan: plan, like: section)
      try step(.verify, plan: plan, dryRun: false) { try verify(plan: plan, releaseCommit: releaseCommit) }
    } catch {
      // The copies are kept, so that missing assets can be attached by hand.
      if let retained { report("The retained assets are in \(retained.directory.path).") }
      let message = (error as? ReleaseError)?.message ?? error.localizedDescription
      let images =
        configuration.publishes(to: .container)
        ? " No container image is published; once every asset is attached, run spr containers \(plan.version)." : ""
      throw unfinished(plan, commit: releaseCommit, message: message, adding: images)
    }
    // The GitHub Release is published, so a registry that fails leaves the release as it is.
    var failures: [String] = []
    if configuration.publishes(to: .container), let containers, let retained {
      do {
        try retained.verify()
        try step(.publish, plan: plan, dryRun: false) {
          try containers.publish(plan.version, directory: retained.directory, assets: imageCandidates(retained))
        }
      } catch {
        failures.append(Self.unpublished(error, version: plan.version))
      }
    }
    if let retained { try? FileManager.default.removeItem(at: retained.directory) }
    var plan = plan
    if configuration.branchUpdates == .pullRequest {
      do {
        plan.pullRequest = try openPullRequest(plan, releaseCommit: releaseCommit, source: start)
      } catch {
        failures.append(Self.unopened(error, version: plan.version))
      }
    }
    waitForPackageIndex(plan: plan, progress: progress)
    try checkPublished(plan.version, failures: failures)
    report("Released \(plan.version).")
    return plan
  }

  /// Fails a published release with what could not be done after it.
  private func checkPublished(_ version: Version, failures: [String]) throws {
    guard !failures.isEmpty else { return }
    throw ReleaseError("Released \(version), but \(failures.joined(separator: " Also, "))")
  }

  private static func unpublished(_ error: Error, version: Version) -> String {
    let message = (error as? ReleaseError)?.message ?? error.localizedDescription
    return "\(message) Run spr containers \(version) to publish what is missing."
  }

  /// Pushes the release commit and its tag together. When nothing arrived, the tag and the commit that this run made are undone,
  /// so that the release can be run again.
  private func push(plan: ReleasePlan, releaseCommit: String, start: String) throws {
    let branch = configuration.branchUpdates != .push ? [] : ["HEAD:refs/heads/\(plan.branch)"]
    do {
      try git.pushAtomically(remote: configuration.remote, refspecs: branch + ["refs/tags/\(plan.tag)"])
    } catch {
      let message = (error as? ReleaseError)?.message ?? error.localizedDescription
      let pushed: String?
      do {
        pushed = try git.remoteTag(remote: configuration.remote, tag: plan.tag)
      } catch {
        throw ReleaseError(
          "\(message) Cannot tell whether \(plan.tag) reached \(configuration.remote). If it did, run spr release \(plan.version) to finish the release."
        )
      }
      // The push can succeed and still report a failure, as when the connection drops.
      if pushed == releaseCommit { return }
      do {
        try git.deleteLocalTag(plan.tag)
        if releaseCommit != start { try git.undoCommits(to: start) }
      } catch {
        throw ReleaseError(
          "\(message) Nothing was pushed. Delete the tag \(plan.tag) and reset to \(start.prefix(7)) before running again.")
      }
      throw ReleaseError("\(message) Nothing was pushed, so the tag and the release commit were undone.")
    }
  }

  /// Publishes the images of a version that is already released, from the assets of its GitHub Release, to the registries that lack
  /// them. Only files that match the inventory of the release, which names the commit of its tag, are published.
  /// With a verifier, the inventory and each image need an attestation before any image is pushed.
  public func publishContainers(version: Version, dryRun: Bool, attestations: AttestationVerifier? = nil) throws {
    guard configuration.publishes(to: .container), let containers else {
      throw ReleaseError("spr.json does not have the container destination.")
    }
    guard let fetcher else { throw ReleaseError("Fetching the release assets needs a fetcher.") }
    guard !version.isPrerelease else {
      report("\(version) is a prerelease, so it publishes no container image.")
      return
    }
    let tag = configuration.tagPrefix + version.description
    guard let commit = try git.remoteTag(remote: configuration.remote, tag: tag) else {
      throw ReleaseError("\(configuration.remote) has no tag \(tag), so \(version) is not released.")
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-containers-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    // The commit of a tag-only release is on no branch, so a checkout can lack it.
    if try !git.hasCommit(commit) { _ = try git.fetchCommit(remote: configuration.remote, ref: "refs/tags/\(tag)") }
    let released = try releasedConfiguration(commit)
    try checkImagePatterns(of: released, tag: tag)
    // The release attached the SBOM that its own configuration names, which can have changed since.
    let sbomName = attestations?.kinds.contains(.sbom) == true ? released.sbom?.fileName : nil
    guard sbomName != nil || attestations?.kinds.contains(.sbom) != true else {
      throw ReleaseError("\(Configuration.fileName) at the tag \(tag) has no sbom, so \(version) has no SBOM attestation to check.")
    }
    let (matching, sbom) = try releasedImages(
      version: version, tag: tag, commit: commit, sbom: sbomName, fetcher: fetcher, attestations: attestations, into: directory)
    let images = released.withoutSBOM(matching)
    if let attestations {
      let subjects = try containers.attestationSubjects(version, directory: directory, assets: images)
      try attestations.verify(subjects, sbom: sbom)
      if !subjects.isEmpty { report("Checked the attestations of \(subjects.map(\.name).joined(separator: ", ")).") }
    }
    if dryRun {
      try containers.check(version, directory: directory, assets: images)
      report("Dry run: nothing was changed.")
    } else {
      try containers.publish(version, directory: directory, assets: images)
      report("Published the container images of \(version).")
    }
  }

  func releasedConfiguration(_ commit: String) throws -> Configuration {
    let text = try git.run(["show", "\(commit):./\(Configuration.fileName)"])
    return try JSONDecoder().decode(Configuration.self, from: Data(text.utf8))
  }

  /// A registry that lacks a released version must get the images the release chose, since its version tag is never replaced. So
  /// an entry that the release had keeps its `images` patterns. An entry added since has none to keep.
  private func checkImagePatterns(of released: Configuration, tag: String) throws {
    for target in configuration.containers {
      if let earlier = released.containers.first(where: { $0.name.lowercased() == target.name.lowercased() }),
        earlier.images != target.images
      {
        throw ReleaseError(
          "\(Configuration.fileName) at \(tag) has other images patterns for \(target.name), so restore them to publish it.")
      }
    }
  }

  /// The `sbom` kind signs the SBOM of the configuration.
  private func checkSBOM(_ kinds: [Attestation]) throws {
    guard !kinds.contains(.sbom) || configuration.sbom != nil else {
      throw ReleaseError(
        "The sbom attestation needs the sbom key in \(Configuration.fileName), which names or generates the SBOM of the release.")
    }
  }

  /// Writes the images that the inventory of the release lists into the directory, and returns their names. With a verifier, the
  /// inventory needs an attestation before anything in it is used, since whoever can edit the release can replace it. With the name
  /// of an SBOM, the release must list and have that too, and it is returned.
  private func releasedImages(
    version: Version, tag: String, commit: String, sbom sbomName: String?, fetcher: Fetcher, attestations: AttestationVerifier?,
    into directory: URL
  ) throws -> (images: [String], sbom: SBOM?) {
    guard let name = AssetInventory.packageName(remoteURL: try git.remoteURL(configuration.remote)) else {
      throw ReleaseError("The URL of \(configuration.remote) names no package.")
    }
    let inventoryName = AssetInventory.fileName(name: name, version: version.description)
    var downloaded: Data?
    var document: Data?
    try fetcher.releaseAssets(
      tag: tag, matching: { $0 == inventoryName || $0 == sbomName },
      each: { if $0.name == inventoryName { downloaded = $0.data } else { document = $0.data } })
    var sbom: SBOM?
    if let sbomName {
      guard let document else {
        throw ReleaseError("The release \(tag) does not have the SBOM \(sbomName), which \(Configuration.fileName) at the tag names.")
      }
      let file = directory.appendingPathComponent(sbomName)
      try document.write(to: file)
      // Only its type is used until the inventory is checked.
      sbom = try SBOM(contentsOf: file)
    }
    if let attestations, let downloaded {
      try downloaded.write(to: directory.appendingPathComponent(inventoryName))
      let asset = ReleaseAsset(name: inventoryName, size: downloaded.count, sha256: SHA256.hex(downloaded))
      try attestations.verify([AttestationSubject(asset: asset, in: directory)], sbom: sbom)
      report("Checked the attestations of \(inventoryName).")
    }
    guard let downloaded, let inventory = try? JSONDecoder().decode(AssetInventory.self, from: downloaded) else {
      throw ReleaseError("The release \(tag) has no readable \(inventoryName), so its assets cannot be verified.")
    }
    guard inventory.version == version.description, inventory.commit == commit else {
      throw ReleaseError("\(inventoryName) is not for \(version) at the commit \(commit.prefix(7)) of \(tag).")
    }
    let images = try inventory.assets.filter { asset in try configuration.containers.contains { try $0.matches(asset.name) } }
    if let sbomName, let document {
      guard let asset = inventory.assets.first(where: { $0.name == sbomName }) else {
        throw ReleaseError("\(inventoryName) does not list the SBOM \(sbomName).")
      }
      guard document.count == asset.size, SHA256.hex(document) == asset.sha256 else {
        throw ReleaseError("The SBOM \(sbomName) of the release \(tag) is not the file that \(inventoryName) lists.")
      }
    }
    var listed: [String: ReleaseAsset] = [:]
    for image in images {
      // The names become paths, so only names that `spr` would have attached are accepted.
      guard ReleaseAssets.isAssetName(image.name), listed.updateValue(image, forKey: image.name) == nil else {
        throw ReleaseError("\(inventoryName) lists an asset name that spr does not attach.")
      }
    }
    var written: Set<String> = []
    let write = { (file: FetchedFile) throws in
      guard let asset = listed[file.name], file.data.count == asset.size, SHA256.hex(file.data) == asset.sha256 else {
        throw ReleaseError("The asset \(file.name) of the release \(tag) is not the file that \(inventoryName) lists.")
      }
      try file.data.write(to: directory.appendingPathComponent(asset.name))
      written.insert(asset.name)
    }
    try fetcher.releaseAssets(tag: tag, matching: { listed[$0] != nil }, each: write)
    if let missing = images.first(where: { !written.contains($0.name) }) {
      throw ReleaseError("The release \(tag) does not have the asset \(missing.name), which \(inventoryName) lists.")
    }
    return (images.map(\.name), sbom)
  }

  /// Runs the `validation` commands after the release edits, and checks that they left everything else, and the edits, as they were,
  /// since the release commit holds only the edits.
  /// The hooks up to the build get the time of the source commit, as the build and package commands do.
  private func runHooks(_ list: [ReleaseHook], _ step: ReleaseStep, plan: ReleasePlan, dryRun: Bool, source: String? = nil) throws {
    guard !list.isEmpty else { return }
    let date = try source.flatMap { try sourceDate(of: $0)[Self.sourceDateVariable] }
    for hook in list {
      try hook(
        ReleaseHookContext(
          step: step, plan: plan, root: root, runner: runner, dryRun: dryRun, sourceDateEpoch: date, report: report))
    }
  }

  private func step<Result>(
    _ step: ReleaseStep, plan: ReleasePlan, dryRun: Bool, source: String? = nil, _ body: () throws -> Result
  ) throws -> Result {
    try runHooks(hooks.before(step), step, plan: plan, dryRun: dryRun, source: source)
    let result = try body()
    try runHooks(hooks.after(step), step, plan: plan, dryRun: dryRun, source: source)
    return result
  }

  /// The files that hooks changed since `before` and that `besides` does not list, relative to the directory of the package.
  private func hookEdits(since before: [CheckoutChange], besides paths: [String]) throws -> [String] {
    let prefix = try git.run(["rev-parse", "--show-prefix"])
    return try git.changes().filter { !before.contains($0) }.compactMap { change in
      guard change.path.hasPrefix(prefix) else {
        throw ReleaseError("A hook changed \(change.path), which is outside the directory of the package.")
      }
      let path = String(change.path.dropFirst(prefix.count))
      return paths.contains(path) ? nil : path
    }
  }

  /// Puts back the files of a release that is not committed: those in `paths` and, when hooks ran, everything they changed since
  /// `before`, including outside the directory of the package. A new file that a hook made is left, and reported.
  private func undoEdits(_ paths: [String], since before: [CheckoutChange]?) {
    guard let before else {
      try? git.restore(paths)
      return
    }
    for change in (try? git.changes()) ?? [] where !before.contains(change) {
      let path = ":(top)\(change.path)"
      _ = try? git.run(["reset", "--quiet", "--", path])
      do {
        try git.restore([path])
      } catch {
        report("Left the new file \(change.path).")
      }
    }
  }

  /// Checks that the tag can point at the source commit, when it has to: nothing changed a file or made a commit.
  private func checkSourceCommit(_ source: String, changed: [String] = [], since before: [CheckoutChange]?) throws {
    guard configuration.tagUpdates == .none else { return }
    let edits = try before.map { try hookEdits(since: $0, besides: changed) } ?? []
    try refuseChanges(changed + edits, by: "preparing the release changed")
    guard try git.head() == source else {
      throw ReleaseError(
        "\"tag-updates\" is \"none\", which releases the source commit as it is, but a command or a hook made a commit. If the commit is still on the branch, remove it before running again."
      )
    }
  }

  /// Checks that the tag and the branch get the commit that the assets are built from.
  private func checkHead(_ commit: String) throws {
    guard try git.head() == commit else {
      // The source commit has its own message.
      try checkSourceCommit(commit, since: nil)
      throw ReleaseError(
        "A command or a hook moved HEAD from \(commit.prefix(7)), which is the commit to release. If the commit is still on the branch, remove it before running again."
      )
    }
  }

  /// Checks that the push takes the tag as the release made it.
  private func checkTag(_ tag: String, _ commit: String) throws {
    guard try git.localTagCommit(tag) == commit else {
      throw ReleaseError("A hook moved or deleted the tag \(tag), which has to be at \(commit.prefix(7)), the commit to release.")
    }
  }

  private func runValidate(changed: [String], version: Version) throws {
    guard !configuration.validation.isEmpty else { return }
    let before = try git.changes()
    // A hook may have deleted one.
    let edits = changed.map { try? read($0) }
    // Nothing is committed yet, so HEAD is the source commit.
    let environment = try sourceDate(of: "HEAD").merging(["SPR_RELEASE_VERSION": version.description]) { _, new in new }
    for command in configuration.validation {
      guard let executable = command.first else { throw ReleaseError("A validation command in \(Configuration.fileName) is empty.") }
      report("Running \(command.joined(separator: " ")).")
      try runner.output(executable, Array(command.dropFirst()), in: root, environment: environment)
    }
    var unexpected = try git.changes().filter { !before.contains($0) }
    for (path, edit) in zip(changed, edits) where (try? read(path)) != edit {
      let change = CheckoutChange(status: " M", path: path)
      if !unexpected.contains(where: { $0.path == path || $0.path.hasSuffix("/" + path) }) { unexpected.insert(change, at: 0) }
    }
    guard unexpected.isEmpty else {
      throw ReleaseError(CleanCheckout.message("The validation commands changed the checkout", changes: unexpected))
    }
  }

  private static let sourceDateVariable = "SOURCE_DATE_EPOCH"

  /// `SOURCE_DATE_EPOCH` for the build and package commands: the committer time of the source commit, so that a rerun builds with
  /// the same time.
  private func sourceDate(of commit: String) throws -> [String: String] {
    [Self.sourceDateVariable: try git.run(["log", "-1", "--format=%ct", commit, "--"])]
  }

  /// The commit a release was made from: the parent of its release commit, or the released commit when nothing had to change.
  private func sourceCommit(of releaseCommit: String, version: Version) throws -> String {
    guard try git.subject(of: releaseCommit) == "Release \(version)", let parent = try git.parent(of: releaseCommit) else {
      return releaseCommit
    }
    // A pull request that prepares a release can have the same subject, but only the commit of `spr` has the trailer.
    if let setting = (try? releasedConfiguration(releaseCommit))?.branchUpdates, setting != .push,
      try git.trailer(Self.branchUpdatesTrailer, of: releaseCommit) == nil
    {
      return releaseCommit
    }
    return parent
  }

  /// The commit of a dry run is thrown away, so it is not signed, asks for no passphrase, and runs no hook.
  ///
  /// A release that does not push its commit to the branch records the setting in a trailer, so that later runs know that the
  /// release belongs to the branch, also after the setting changes.
  private func commitRelease(
    _ paths: [String], version: Version, dryRun: Bool, branchUpdates: Configuration.BranchUpdates = .push
  ) throws {
    var message = "Release \(version)"
    if branchUpdates != .push { message += "\n\n\(Self.branchUpdatesTrailer): \(branchUpdates.rawValue)" }
    if dryRun {
      try git.commitUnsigned(paths: paths, message: message)
    } else {
      try git.commit(paths: paths, message: message)
    }
  }

  /// What a release would still do, after a dry run has prepared and checked it.
  private func describeRelease(_ plan: ReleasePlan, assets: [String]) throws {
    switch configuration.branchUpdates {
    case .push: break
    case .pullRequest:
      let branch = Self.pullRequestBranch(tag: plan.tag)
      report(
        "Only the tag \(plan.tag) would be pushed, and a pull request from \(branch) would be opened to \(plan.branch) after the release.")
    case .none: report("Only the tag \(plan.tag) would be pushed, and no branch.")
    }
    try describeFloatingTags(plan.version, commit: nil)
    if !assets.isEmpty, configuration.publishes(to: .github) {
      report("\(assets.joined(separator: ", ")) would be attached to the GitHub Release \(plan.tag).")
    }
    if attester != nil {
      report(
        configuration.publishes(to: .container) && !plan.version.isPrerelease
          ? "Before the tag, the assets, their inventory, and the container images would be attested, and the attestations checked."
          : "Before the tag, the assets and their inventory would be attested, and the attestations checked.")
    }
    if configuration.publishes(to: .container), containers != nil {
      report(
        plan.version.isPrerelease
          ? "\(plan.version) is a prerelease, so no container image would be published."
          : "After the GitHub Release, the container images would be published.")
    }
    if configuration.publishes(to: .swiftPackageIndex) {
      report("After the release, the package would be checked on the Swift Package Index and submitted if it is not listed.")
    }
    if let command = configuration.successCommand { report("After the release, \(command.joined(separator: " ")) would run.") }
    report("Dry run: nothing was changed.")
    report(plan.notes)
  }

  /// Runs the package command on the release commit, retains the matching files with their inventory, and checks the copies.
  private func buildAssets(plan: ReleasePlan, releaseCommit: String, source: String) throws -> RetainedAssets? {
    guard !configuration.assets.isEmpty else { return nil }
    try checkHead(releaseCommit)
    let identity = ["release-version": plan.version.description, "release-commit": releaseCommit]
    let date = try sourceDate(of: source)
    if let fetcher, !configuration.download.isEmpty {
      try Downloads.run(configuration.download, root: root, fetcher: fetcher, runner: runner, report: report)
    }
    if let command = configuration.packageCommand {
      try runAssetCommand(command, placeholders: identity, adding: date, name: "package-command")
      try checkHead(releaseCommit)
    }
    let paths = try ReleaseAssets.select(patterns: configuration.assets, in: root)
    let name = try assetInventoryName()
    let generated = FileManager.default.temporaryDirectory.appendingPathComponent("spr-generated-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: generated) }
    let sbom = try prepareSBOM(name: name, version: plan.version, date: date, assets: paths, into: generated)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-assets-\(UUID().uuidString)")
    do {
      let retained = try ReleaseAssets.retain(
        paths: paths, sbom: sbom, from: root, into: directory, name: name, version: plan.version.description, commit: releaseCommit)
      report("Retained the assets and \(retained.inventoryAsset.name) in \(directory.path).")
      if let command = configuration.artifactCheckCommand {
        try runAssetCommand(
          command, placeholders: identity.merging(["artifact-directory": directory.path]) { _, new in new }, adding: date,
          name: "artifact-check-command")
        try checkHead(releaseCommit)
      }
      try retained.verify()
      return retained
    } catch {
      try? FileManager.default.removeItem(at: directory)
      throw error
    }
  }

  /// Finds the SBOM that the project built, or generates one into the directory.
  private func prepareSBOM(
    name: String, version: Version, date: [String: String], assets: [String], into directory: URL
  ) throws -> (path: String, file: URL)? {
    switch configuration.sbom {
    case nil: return nil
    case .path(let configured):
      let path = try SBOM.path(configured)
      try SBOM.check(path, in: root)
      return (path, root.appendingPathComponent(path))
    case .generate(_, let entries):
      let included = entries.isEmpty ? [] : try IncludedSBOM.select(entries, in: root).map { try IncludedSBOM($0, in: root) }
      let subject = SBOMGenerator.Subject(
        name: name, version: version.description, remoteURL: try git.remoteURL(configuration.remote),
        date: date[Self.sourceDateVariable].flatMap(Int.init) ?? 0)
      let data = try SBOMGenerator(runner: runner, root: root).generate(
        subject, images: try describeImages(assets, version: version), included: included)
      let changes = try git.changes()
      guard changes.isEmpty else {
        throw ReleaseError(CleanCheckout.message("Generating the SBOM changed the checkout", changes: changes))
      }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let file = directory.appendingPathComponent(Configuration.SBOMSource.generatedName)
      try data.write(to: file)
      report("Generated \(file.lastPathComponent).")
      return (file.lastPathComponent, file)
    }
  }

  /// The names of the assets that can be images.
  private func imageCandidates(_ retained: RetainedAssets) -> [String] {
    configuration.withoutSBOM(retained.inventory.assets.map(\.name))
  }

  /// The images among the assets, with their operating systems, as the generated SBOM lists them. A file that several registries get
  /// is an image of each. A prerelease or a channel build publishes no images.
  private func describeImages(_ paths: [String], version: Version) throws -> [SBOMGenerator.Image] {
    guard !isPrerelease(version) else { return [] }
    let files = Dictionary(paths.map { (($0 as NSString).lastPathComponent, $0) }) { first, _ in first }
    let reader = ContainerArchiveReader(runner: runner)
    // An image can be large, so only its description is kept.
    var described: [String: SBOMGenerator.Image] = [:]
    return try configuration.containers.flatMap { target in
      try target.assets(among: configuration.withoutSBOM(files.keys.sorted())).compactMap { name in
        if described[name] == nil {
          let (image, system) = try ContainerImage.naming(name) {
            try reader.readWithOperatingSystem(root.appendingPathComponent(files[name] ?? name))
          }
          described[name] = SBOMGenerator.Image(name: target.name, image: image, system: system)
        }
        var image = described[name]
        image?.name = target.name
        return image
      }
    }
  }

  /// Checks the images among the retained files, and attests the files and the images, while nothing is tagged or pushed. A version
  /// tag that a registry holds with another image stops the release before anything is signed. A channel build has no images.
  private func checkAndAttest(_ retained: RetainedAssets, plan: ReleasePlan, dryRun: Bool) throws {
    var images: [AttestationSubject] = []
    if configuration.publishes(to: .container), let containers {
      let assets = imageCandidates(retained)
      try containers.check(plan.version, directory: retained.directory, assets: assets)
      if attester != nil {
        images = try containers.attestationSubjects(plan.version, directory: retained.directory, assets: assets)
      }
    }
    if !dryRun { try attest(retained, images: images) }
  }

  /// Attests the retained files with their inventory, and the images among them.
  private func attest(_ retained: RetainedAssets, images: [AttestationSubject] = []) throws {
    guard let attester else { return }
    let subjects = retained.all.map { AttestationSubject(asset: $0, in: retained.directory) } + images
    try attester.attest(subjects, sbom: retained.sbom)
    // The images are read again to publish them, so files that changed since would not be the attested ones.
    try retained.verify()
    report("Attested \(subjects.map(\.name).joined(separator: ", ")), and checked the attestations.")
  }

  /// The message of the annotated release tag: a `Release X.Y.Z` subject, an empty line, and the release notes.
  static func tagMessage(_ plan: ReleasePlan) -> String {
    var notes = plan.notes
    while notes.last?.isNewline == true { notes.removeLast() }
    return "Release \(plan.version)\n\n\(notes)\n"
  }

  /// The package name in the inventory, from the URL of the remote.
  private func assetInventoryName() throws -> String {
    guard let name = AssetInventory.packageName(remoteURL: try git.remoteURL(configuration.remote)) else {
      throw ReleaseError("Cannot name the asset inventory after the URL of \(configuration.remote).")
    }
    return name
  }

  /// Runs a project command with the release identity as placeholders and as `SPR_` variables, where `{artifact-directory}` is `SPR_ASSET_DIRECTORY`, and checks it left the checkout clean.
  private func runAssetCommand(_ command: [String], placeholders: [String: String], adding: [String: String], name: String) throws {
    let expanded = ReleaseAssets.expand(command, placeholders: placeholders)
    let variables = [
      "artifact-directory": "SPR_ASSET_DIRECTORY", "release-version": "SPR_RELEASE_VERSION", "release-commit": "SPR_RELEASE_COMMIT",
    ]
    let identity = Dictionary(uniqueKeysWithValues: placeholders.compactMap { name, value in variables[name].map { ($0, value) } })
    let environment = identity.merging(adding) { _, new in new }
    report("Running \(expanded.joined(separator: " ")).")
    try runner.output(expanded[0], Array(expanded.dropFirst()), in: root, environment: environment)
    let changes = try git.changes()
    guard changes.isEmpty else {
      throw ReleaseError(
        CleanCheckout.message("The \(name) in \(Configuration.fileName) changed the checkout", changes: changes)
          + "\nWrite its output to an ignored directory, such as .build.")
    }
  }

  /// What `SPR_VERIFICATION` says about a release on the Swift Package Index.
  private enum Verification: String {
    /// The page shows the release, or there is no index to show it.
    case verified
    /// The page did not show it in time.
    case notVisible = "not-visible"
    /// The page was not looked at, or cannot show it yet.
    case pending
  }

  /// Submits the package to the index, and waits for the page of a listed package to show the release, when the page shows it: it
  /// names the latest release, and a prerelease after that one, so an earlier version does not appear there.
  private func waitForPackageIndex(plan: ReleasePlan, progress: Progress) {
    guard configuration.publishes(to: .swiftPackageIndex) else { return }
    var awaited: String?
    // Swift Package Manager, and so the index, reads versions from tags with no prefix or with v.
    if !["", "v"].contains(configuration.tagPrefix) {
      report("The Swift Package Index reads no version from the tag \(plan.tag), so it is not checked for it.")
    } else if let newest = try? newestOnIndex(prerelease: plan.version.isPrerelease), newest <= plan.version {
      awaited = plan.tag
    } else {
      report("The Swift Package Index page shows the newest versions, so it is not checked for \(plan.version).")
    }
    progress.verification = submitToPackageIndex(configuration.destinations, awaiting: awaited).rawValue
  }

  /// The highest version on the remote that the page would show instead: among releases for a release, among all for a prerelease.
  private func newestOnIndex(prerelease: Bool) throws -> Version? {
    try git.remoteTags(remote: configuration.remote).keys.compactMap { name -> Version? in
      guard name.hasPrefix(configuration.tagPrefix), let version = Version(String(name.dropFirst(configuration.tagPrefix.count))),
        prerelease || !version.isPrerelease, !isChannelBuild(version)
      else { return nil }
      return version
    }.max()
  }

  /// Makes sure the package is listed. The release is already public, so a problem here is reported, never thrown.
  @discardableResult
  private func submitToPackageIndex(_ destinations: [Configuration.Destination], awaiting tag: String? = nil) -> Verification {
    guard destinations.contains(.swiftPackageIndex) else { return .verified }
    guard let index else {
      report("Warning: the swift-package-index destination is configured but there is no client for it.")
      return .pending
    }
    do {
      guard let repository = PackageRepository(remoteURL: try git.remoteURL(configuration.remote)) else {
        report("Warning: \(configuration.remote) is not a GitHub repository, so it cannot be submitted to the Swift Package Index.")
        return .pending
      }
      switch try index.status(of: repository) {
      case .indexed:
        report("The Swift Package Index lists \(repository.pageURL) and picks up new tags by itself.")
        if let tag { return wait(for: tag, of: repository, on: index) }
      case .listed:
        report("The Swift Package Index package list has \(repository.cloneURL), and its page appears after the next index run.")
      case .submitted(let url):
        report("A request to list \(repository.cloneURL) is already open: \(url)")
      case .unknown:
        let submission: PackageSubmission
        do {
          submission = try index.submit(repository)
        } catch let error as ReleaseError {
          report("Warning: could not ask the Swift Package Index to list \(repository.cloneURL): \(error.message)")
          report("List it once by hand, with the form filled in: \(repository.submissionURL)")
          return .pending
        }
        if submission.acknowledged {
          report("Asked the Swift Package Index to list \(repository.cloneURL): \(submission.url)")
        } else {
          report(
            "Warning: opened \(submission.url) to list \(repository.cloneURL), but the index's automated check has not replied yet. Check that issue."
          )
        }
      }
    } catch let error as ReleaseError {
      report("Warning: the Swift Package Index step failed: \(error.message)")
    } catch {
      report("Warning: the Swift Package Index step failed: \(error.localizedDescription)")
    }
    return .pending
  }

  /// The longest a release waits, well under the time that the reusable workflow gives its job.
  private static let longestWait: TimeInterval = 30 * 60

  private func wait(for tag: String, of repository: PackageRepository, on index: PackageIndex) -> Verification {
    let attempts = configuration.verificationAttempts
    let deadline = Date().addingTimeInterval(Self.longestWait)
    var looks = 0
    for attempt in 1...attempts {
      // A look that fails counts as one that did not find the tag, since the release is already public.
      looks = attempt
      if (try? index.shows(tag: tag, of: repository)) == true {
        report("The Swift Package Index shows \(tag).")
        return .verified
      }
      if Date() >= deadline { break }
      if attempt < attempts { Thread.sleep(forTimeInterval: TimeInterval(configuration.verificationDelaySeconds)) }
    }
    report(
      "Warning: the Swift Package Index did not show \(tag) after \(looks == 1 ? "1 look" : "\(looks) looks"). The release is published, and the index picks up the tag later."
    )
    return .notVisible
  }

  static let nextIterationSubject = "Preparing next development iteration, "

  /// Commits the next development version on top of the release, and pushes it unless a pull request brings it to the branch.
  private func startNextVersion(plan: ReleasePlan, like section: Changelog.Section?) throws {
    guard configuration.nextVersion != .disabled else { return }
    // Off the branch, what is left of a failure would keep the branch from being checked out again.
    let before = hooks.isEmpty && configuration.branchUpdates == .push ? nil : try git.changes()
    var paths = section == nil ? [] : [configuration.changelog]
    let released = try git.head()
    do {
      try runHooks(hooks.before(.next), .next, plan: plan, dryRun: false)
      if let section {
        try write(readChangelog().addingNextSection(like: section, version: plan.next).text, to: configuration.changelog)
      }
      try setReferences(configuration.versionReferences, to: plan.next, changed: &paths)
      if let before, hooks.surrounds(.next) { paths += try hookEdits(since: before, besides: paths) }
      // With no file that carries the version, the next version exists only as the next tag.
      guard !paths.isEmpty else { return try runHooks(hooks.after(.next), .next, plan: plan, dryRun: false) }
      try git.commit(paths: paths, message: "\(Self.nextIterationSubject)\(plan.next).")
    } catch {
      if before != nil { undoEdits(paths, since: before) }
      throw error
    }
    if configuration.branchUpdates == .push {
      do {
        try git.run(["push", "--quiet", configuration.remote, "HEAD:refs/heads/\(plan.branch)"])
      } catch {
        // Undone, so that the checkout is back at the release commit and a rerun can push it again.
        try? git.undoCommits(to: released)
        throw error
      }
    }
    report("Started \(plan.next).")
    try runHooks(hooks.after(.next), .next, plan: plan, dryRun: false)
  }

  private func verify(plan: ReleasePlan, releaseCommit: String) throws {
    guard try git.remoteTag(remote: configuration.remote, tag: plan.tag) == releaseCommit else {
      throw ReleaseError("The tag \(plan.tag) on \(configuration.remote) does not point at the release commit.")
    }
    // Other work can land on the branch during a release that does not push to it.
    let branch = configuration.branchUpdates == .push
    guard try !branch || git.remoteBranchTip(remote: configuration.remote, branch: plan.branch) == git.head() else {
      throw ReleaseError("\(configuration.remote)/\(plan.branch) does not point at the last commit of the release.")
    }
    if configuration.publishes(to: .github), let host, try !host.releaseExists(tag: plan.tag) {
      throw ReleaseError("The GitHub Release \(plan.tag) does not exist.")
    }
    switch (branch, configuration.publishes(to: .github)) {
    case (true, true): report("Verified the tag, the branch, and the GitHub Release.")
    case (true, false): report("Verified the tag and the branch.")
    case (false, true): report("Verified the tag and the GitHub Release.")
    case (false, false): report("Verified the tag.")
    }
  }

  /// A shallow clone lacks releases of its history, and would let an older version through.
  func requireHistory() throws {
    // The semantic workflow checks this itself.
    guard configuration.workflow != .semantic else { return }
    guard try git.run(["rev-parse", "--is-shallow-repository"]) != "true" else {
      throw ReleaseError("The version is compared with the releases in the history of the branch, so fetch all of it, not a shallow clone.")
    }
  }

  /// The highest version among the tags that carry the configured prefix, or among those reachable from a commit when one is given.
  /// Prereleases count unless they are excluded. Builds of the configured prerelease channel never count, so that they never become
  /// the version a release must be greater than.
  public func latestVersion(mergedInto commit: String? = nil, includingPrereleases: Bool = true) throws -> Version? {
    try git.tags(mergedInto: commit).compactMap { name -> Version? in
      guard name.hasPrefix(configuration.tagPrefix), let version = Version(String(name.dropFirst(configuration.tagPrefix.count))),
        includingPrereleases || !version.isPrerelease, !isChannelBuild(version)
      else { return nil }
      return version
    }.max()
  }

  /// Whether a version is a build of the configured prerelease channel.
  func isChannelBuild(_ version: Version) -> Bool { configuration.channel(of: .exact(version)) != nil }

  /// The commits since the highest release tag in the history of the source commit, for the semantic workflow, or nil for another.
  func semanticCommits(after latest: TaggedRelease?, upTo tip: String) throws -> (baseline: String?, commits: [ParsedCommit])? {
    guard configuration.workflow == .semantic else { return nil }
    guard try !git.isShallow() else {
      throw ReleaseError("The semantic workflow reads the history since the last release, so fetch all of it, not a shallow clone.")
    }
    let commits = try git.commits(after: latest?.commit, upTo: tip).filter { !Self.isReleaseCommit($0, tagPrefix: configuration.tagPrefix) }
    return (latest?.tag, try ConventionalCommits.parse(commits))
  }

  /// The references a release sets: the version references, and the release references unless it is a prerelease, since they point
  /// at the latest release, which a prerelease is not.
  func releasedReferences(for version: Version) -> [Configuration.Reference] {
    configuration.versionReferences + (version.isPrerelease ? [] : configuration.releaseReferences)
  }

  /// Chooses the version from the bump, the changelog heading, or the commits. `latest` is the highest final release, and
  /// `prereleased` says that there are only prereleases.
  func chooseVersion(
    bump: Bump?, section: Changelog.Section?, latest: Version?, prereleased: Bool,
    semantic: (baseline: String?, commits: [ParsedCommit])?
  ) throws -> Version {
    if let semantic, case .exact(let version)? = bump, version.isPrerelease {
      throw ReleaseError(
        "The semantic workflow releases final versions only, so give a version without a prerelease, such as \(version.final)."
      )
    }
    if bump == nil, let semantic {
      guard let type = ConventionalCommits.releaseType(of: semantic.commits) else {
        let bumps = configuration.branchUpdates == .none ? "" : "major, minor, patch, or "
        throw ReleaseError(
          "No commit since \(semantic.baseline ?? "the start of the history") is a feat, a fix, a perf, a revert, or a breaking change, so there is nothing to release. Give \(bumps)a version to release anyway."
        )
      }
      // The first release of a package is 1.0.0, as in the semantic workflows of the sibling projects.
      return latest?.bumped(type.bump) ?? Version(major: 1, minor: 0, patch: 0)
    }
    switch bump {
    case .exact(let version)?:
      return version
    case let bump?:
      guard let latest else {
        throw ReleaseError(
          prereleased
            ? "There are only prereleases, and major, minor, and patch bump a final release. Give the version, such as 1.0.0."
            : "There is no release to bump yet. Give the first version, such as 1.0.0.")
      }
      return latest.bumped(bump)
    case nil:
      guard let section else {
        throw ReleaseError(
          "Give major, minor, patch, or a version, since the \(configuration.changelogFormat.rawValue) changelog format has no changelog heading."
        )
      }
      guard let version = section.version else {
        throw ReleaseError("Give major, minor, patch, or a version, since the changelog heading does not name one.")
      }
      return version
    }
  }

  /// The unreleased section of the changelog, or nil when the notes do not come from a changelog file.
  func nextSection() throws -> Changelog.Section? {
    // The semantic workflow writes its notes from the commits, and reads no changelog.
    guard configuration.workflow == .numeric else { return nil }
    switch configuration.changelogFormat {
    case .automatic, .intridea, .keepAChangelog: return try readChangelog().nextSection()
    case .githubReleaseNotes: return nil
    }
  }

  func readChangelog() throws -> Changelog {
    Changelog(try read(configuration.changelog), format: configuration.changelogFormat)
  }

  func read(_ path: String) throws -> String {
    let url = root.appendingPathComponent(path)
    guard let data = FileManager.default.contents(atPath: url.path) else {
      throw ReleaseError("Cannot read \(path).")
    }
    return String(decoding: data, as: UTF8.self)
  }

  func write(_ text: String, to path: String) throws {
    let url = root.appendingPathComponent(path)
    // Of the target of a symbolic link, since the link itself reads as executable, and the new file replaces it.
    let permissions = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)[.posixPermissions]
    do {
      try text.write(to: url, atomically: true, encoding: .utf8)
      // Swift 6.0 on Linux replaces the file without its executable bit, which Git tracks.
      if let permissions { try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path) }
    } catch {
      throw ReleaseError("Cannot write \(path): \(error.localizedDescription)")
    }
  }
}

// MARK: Prerelease Channels

extension ReleaseWorkflow {
  /// Checks the checkout and decides the next build of a prerelease channel without changing anything. An exact version, which an
  /// earlier job can have chosen, must be that build.
  private func planBuild(channel: String, bump: Bump?, date: String) throws -> ReleasePlan {
    guard PrereleaseChannel.isValid(channel) else {
      throw ReleaseError(
        "The prerelease channel \"\(channel)\" must be lowercase letters, digits, and hyphens, and start with a letter.")
    }
    guard let settings = configuration.channels[channel] else {
      throw ReleaseError(Self.undeclaredChannel(channel, in: configuration))
    }
    var requested: Version?
    if case .exact(let version)? = bump, configuration.channel(of: bump) == channel { requested = version }
    guard bump == nil || requested != nil else {
      throw ReleaseError("A build of the \(channel) channel takes its version from the next release, so give no bump with it.")
    }
    let changes = try git.changes()
    guard changes.isEmpty else {
      throw ReleaseError(CleanCheckout.message("The checkout has uncommitted changes", changes: changes))
    }

    let main = try configuration.defaultBranch ?? git.defaultBranch(remote: configuration.remote)
    let allowed = configuration.branches ?? [main]
    let branch = try git.currentBranch()
    guard allowed.contains(branch) else {
      throw ReleaseError(
        "Builds of the \(channel) channel are made from \(allowed.joined(separator: ", ")), but the checkout is on \(branch).")
    }
    let maintenance = branch != main
    // CI can finish after newer commits are pushed, which get builds of their own, so the source only needs to be pushed.
    let source = try git.head()
    let tip = try fetchTip(of: branch, containing: source)

    try requireHistory()
    let remoteTags = try git.remoteTags(remote: configuration.remote)
    // The builds of the channel on the remote, which numbers them.
    let builds = remoteTags.compactMap { name, commit -> TaggedRelease? in
      guard name.hasPrefix(configuration.tagPrefix), let version = Version(String(name.dropFirst(configuration.tagPrefix.count))),
        PrereleaseChannel.build(of: version, channel: channel) != nil
      else { return nil }
      return TaggedRelease(version: version, tag: name, commit: commit)
    }
    let earlier = try earlierBuild(of: source, in: builds, tip: tip)
    // With tag-only releases, a stable release changes the version of the next build. One published since a build was chosen does
    // not count, so only the releases below the chosen build do.
    let chosen = earlier == nil && configuration.branchUpdates == .none ? requested?.final : nil
    let counts = { (release: TaggedRelease) in chosen.map { release.version < $0 } ?? true }
    let latestRelease = try latestRelease(in: source, remoteTags: remoteTags, where: counts)
    let latest = latestRelease?.version
    let latestFinal =
      latest?.isPrerelease == true
      ? try self.latestRelease(in: source, remoteTags: remoteTags) { !$0.version.isPrerelease && counts($0) } : latestRelease
    // Without a next development version, the changelog has no unreleased section until someone adds one.
    let section = configuration.nextVersion == .disabled ? try? nextSection() : try nextSection()
    let semantic = try semanticCommits(after: latestFinal, upTo: source)
    // Only stable releases count, so that a manual prerelease does not block the builds, which sort beside or below it. CI can
    // finish for a commit after a release was made from a newer one on its branch, so this looks at the whole branch. Releases from
    // other branches, such as a maintenance patch, do not count.
    let newest = try self.latestRelease(in: tip, remoteTags: remoteTags) { !$0.version.isPrerelease && counts($0) }
    var datedSection: Changelog.Section?
    let release: Version
    if let earlier {
      release = earlier.version.final
    } else if configuration.branchUpdates == .none {
      (release, datedSection) = try nextTagOnlyRelease(
        section: section, latest: latest, latestFinal: latestFinal?.version, semantic: semantic, newest: newest, source: source)
      if let requested, release != chosen {
        // Name the build that comes next now.
        throw notNext(requested, next: try planBuild(channel: channel, bump: nil, date: date).version, channel: channel)
      }
      guard
        try remoteTags[configuration.tagPrefix + release.description] == nil
          || self.latestRelease(in: tip, remoteTags: remoteTags, where: { $0.version == release }) != nil
      else {
        let readsChangelog = semantic == nil && configuration.changelogFormat != .githubReleaseNotes
        throw ReleaseError(
          "The next release, \(release), is already released from another branch. Release a higher version from \(branch)\(readsChangelog ? ", or name one in the changelog heading" : "")."
        )
      }
    } else {
      release = try nextRelease(section: section, latest: latest, latestFinal: latestFinal?.version, semantic: semantic)
    }
    if configuration.branchUpdates == .pullRequest, earlier == nil, section?.version != nil {
      try checkNoOpenPullRequest(self.latestRelease(in: tip, remoteTags: remoteTags), into: branch, tip: tip, channel: channel)
    }
    if earlier == nil, let newest, release <= newest.version {
      try requireRelease(newest, inHistoryOf: source)
      throw ReleaseError("The next release, \(release), must be greater than the latest release, \(newest.version).")
    }

    let numbers = builds.filter { $0.version.final == release }.compactMap { PrereleaseChannel.build(of: $0.version, channel: channel) }
    let version = earlier?.version ?? PrereleaseChannel.version(release, channel: channel, build: (numbers.max() ?? 0) + 1)
    if let requested, requested != version { throw notNext(requested, next: version, channel: channel) }
    let tag = configuration.tagPrefix + version.description
    if earlier == nil {
      if try git.localTagExists(tag) {
        throw ReleaseError(
          "The tag \(tag) exists here but not on \(configuration.remote). Delete it, since builds are numbered from the tags on \(configuration.remote)."
        )
      }
      try checkReferences(configuration.versionReferences, version: version)
    }
    try checkPublishing(settings.destinations)

    let notes: String
    if let earlier {
      notes = try buildNotes(tag: earlier.tag, version: version)
    } else if let datedSection, let dated = datedSection.version,
      dated == release || remoteTags[configuration.tagPrefix + dated.description] == nil, !datedSection.entries.isEmpty
    {
      notes = Changelog.notes(for: datedSection)
    } else if let section {
      let since = latest.map { configuration.tagPrefix + $0.description } ?? "the start of the history"
      notes = section.entries.isEmpty ? "No changes in \(configuration.changelog) since \(since)." : Changelog.notes(for: section)
    } else if let semantic {
      let written = ConventionalCommits.notes(for: semantic.commits)
      notes = written.isEmpty ? "No changes since \(semantic.baseline ?? "the start of the history")." : written
    } else if configuration.changelogFormat != .githubReleaseNotes {
      let since = latest.map { configuration.tagPrefix + $0.description } ?? "the start of the history"
      notes = "No changes in \(configuration.changelog) since \(since)."
    } else {
      guard let releaseNotes else {
        throw ReleaseError(
          "The \(configuration.changelogFormat.rawValue) changelog format is configured but there is nothing to generate the notes.")
      }
      // The previous tag of any kind in the history of the source, an earlier build included, so that each build lists what changed
      // since the one before. The commit of a build with version references is on no branch, but its parent is in the history.
      let candidates = try git.tags().compactMap { name -> Version? in
        guard name.hasPrefix(configuration.tagPrefix), let tagged = Version(String(name.dropFirst(configuration.tagPrefix.count))),
          tagged < version
        else { return nil }
        return tagged
      }.sorted(by: >).map { configuration.tagPrefix + $0.description }
      let previous = try candidates.first { candidate in
        if try git.isAncestor("refs/tags/\(candidate)", of: source) { return true }
        guard let parent = try git.parent(of: "refs/tags/\(candidate)") else { return false }
        return try git.isAncestor(parent, of: source)
      }
      notes = try releaseNotes.notes(for: ReleaseNotesRequest(version: version, tag: tag, commit: source, previousTag: previous))
      guard !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw ReleaseError("The generated release notes for \(tag) are empty.")
      }
    }

    return ReleasePlan(
      branch: branch, maintenance: maintenance, latest: latest, version: version, next: release, tag: tag, date: date, notes: notes,
      channel: channel, earlierBuild: earlier?.commit)
  }

  /// The error for an exact version that is not the build of the source commit.
  private func notNext(_ requested: Version, next: Version, channel: String) -> ReleaseError {
    ReleaseError(
      "The build of this commit on the \(channel) channel is \(next), not \(requested). Another build or release may have been published since \(requested) was chosen."
    )
  }

  /// The build that an earlier run tagged at the source commit itself, or at the commit on top of it that sets the version
  /// references. A rerun finishes it, whatever release it leads to, instead of making another build of the same commit.
  private func earlierBuild(of source: String, in builds: [TaggedRelease], tip: String) throws -> TaggedRelease? {
    var found = builds.filter { $0.commit == source }
    if found.isEmpty, !configuration.versionReferences.isEmpty || hooks.surrounds(.prepare) {
      var parents = try git.parents(of: builds.map(\.commit))
      let lacking = builds.filter { parents[$0.commit] == nil }
      if !lacking.isEmpty {
        try fetchTags(lacking)
        parents.merge(try git.parents(of: lacking.map(\.commit))) { _, fetched in fetched }
      }
      // The next commit of the branch can have a build of its own.
      found = try builds.filter { try parents[$0.commit] == source && !git.isAncestor($0.commit, of: tip) }
    }
    return found.max { $0.version < $1.version }
  }

  /// Refuses a build of a commit that lacks a release of its branch, since its version would say that it has the release.
  private func requireRelease(_ release: TaggedRelease, inHistoryOf source: String) throws {
    guard try belongs(release, to: source) else {
      throw ReleaseError(
        "The latest release, \(release.tag), is not in the history of this commit, which is older. Builds follow releases, so build a newer commit."
      )
    }
  }

  /// The release that a build leads to when releases change no branch: the version on the branch if it is higher than its newest
  /// stable release, or else the next patch after that. Either way, the commit must have that stable release in its history. The
  /// section with a date is given when it names the version, since such a release needs its section on the branch first.
  private func nextTagOnlyRelease(
    section: Changelog.Section?, latest: Version?, latestFinal: Version?, semantic: (baseline: String?, commits: [ParsedCommit])?,
    newest: TaggedRelease?, source: String
  ) throws -> (Version, Changelog.Section?) {
    if let newest { try requireRelease(newest, inHistoryOf: source) }
    var named = section?.version?.final
    var dated: Changelog.Section?
    if semantic != nil {
      named = try nextRelease(section: nil, latest: latest, latestFinal: latestFinal, semantic: semantic)
    } else if configuration.changelogFormat != .githubReleaseNotes {
      let changelog = try readChangelog()
      if let version = try changelog.highestDatedVersion(), named.map({ version.final > $0 }) ?? true {
        named = version.final
        dated = try changelog.releasedSection(of: version)
      }
    }
    if let named, newest.map({ named > $0.version }) ?? true { return (named, dated) }
    if let newest { return (newest.version.bumped(.patch), nil) }
    return (try nextRelease(section: section, latest: latest, latestFinal: latestFinal, semantic: semantic), nil)
  }

  /// The release that a build of a channel leads to: the version the next release would have.
  private func nextRelease(
    section: Changelog.Section?, latest: Version?, latestFinal: Version?, semantic: (baseline: String?, commits: [ParsedCommit])?
  ) throws -> Version {
    if let semantic {
      // Commits that call for no release still get a build, of the next patch.
      let bump = ConventionalCommits.releaseType(of: semantic.commits)?.bump ?? .patch
      return latestFinal?.bumped(bump) ?? Version(major: 1, minor: 0, patch: 0)
    }
    if let version = section?.version { return version.final }
    // The next patch, or the release that the latest prerelease leads to.
    let candidates = [latestFinal?.bumped(.patch), latest?.isPrerelease == true ? latest?.final : nil].compactMap { $0 }
    guard let next = candidates.max() else {
      if section?.style == .unreleased {
        throw ReleaseError(
          "There is no release yet, and a \"## [Unreleased]\" heading names no version. Release the first version, then build the channel.")
      }
      throw ReleaseError(
        "There is no release yet, so name the version that the builds lead to in the changelog heading, such as ## 1.0.0 (Next).")
    }
    return next
  }

  /// The notes that an earlier run kept in the tag of a build.
  private func buildNotes(tag: String, version: Version) throws -> String {
    var object = "refs/tags/\(tag)"
    if try !git.localTagExists(tag) {
      // Fetched without a local tag, since a dry run plans too.
      try git.run(["fetch", "--quiet", "--no-tags", "--refmap=", configuration.remote, object])
      object = "FETCH_HEAD"
    }
    guard let message = try git.tagMessage(object) else {
      throw ReleaseError("The tag \(tag) is not an annotated tag, so it was not made by spr, which cannot finish it.")
    }
    let subject = "Release \(version)\n\n"
    return message.hasPrefix(subject) ? String(message.dropFirst(subject.count)) : message
  }

  /// The error for a channel that `spr.json` does not declare, which lists the ones it does.
  static func undeclaredChannel(_ channel: String, in configuration: Configuration) -> String {
    let declared = configuration.channels.keys.sorted()
    return declared.isEmpty
      ? "\(channel) is not a channel in \(Configuration.fileName), which declares none. Declare it in \"channels\" to release builds to it."
      : "\(channel) is not a channel in \(Configuration.fileName), which declares \(declared.joined(separator: ", "))."
  }

  /// Releases a build of a prerelease channel: tags the source commit, or a commit on no branch that sets the version references,
  /// pushes only the tag, and creates a GitHub prerelease. Nothing is committed to a branch, and the changelog is not changed.
  private func performBuild(plan: ReleasePlan, dryRun: Bool, progress: Progress) throws -> ReleasePlan {
    let channel = plan.channel ?? ""
    let destinations = configuration.channels[channel]?.destinations ?? []
    let source = try git.head()
    report(
      "Releasing \(plan.version), a build of the \(channel) prerelease channel for \(plan.next), as tag \(plan.tag) from \(plan.branch) at \(source.prefix(7))."
    )
    if let earlier = plan.earlierBuild {
      report("An earlier run already tagged \(plan.tag) at \(earlier.prefix(7)) for this commit, so this run finishes that build.")
    }
    if destinations.contains(.github) {
      report("Its GitHub Release is marked as a prerelease, and not as the latest release.")
    }
    let builds = plan.earlierBuild == nil
    // When the tag has to point at the source commit, a hook of any step or a command can be what changes a file or makes a commit.
    var edits = builds && (configuration.tagUpdates == .none || !configuration.versionReferences.isEmpty || hooks.surrounds(.prepare))
    var changed: [String] = []
    // The build commit is on no branch, so checking out the branch again puts its files back as they were.
    var detached = false
    defer {
      // The worktree of a dry run is removed, and cannot check out the branch that the checkout has.
      if detached, !dryRun {
        do {
          try git.checkout(plan.branch)
        } catch {
          report("Warning: could not check out \(plan.branch) again: \((error as? ReleaseError)?.message ?? error.localizedDescription)")
        }
      }
    }
    let buildCommit: String
    var retained: RetainedAssets?
    var tagged = false
    var before: [CheckoutChange]?
    do {
      if let earlier = plan.earlierBuild {
        if earlier != source {
          try git.detach(at: earlier)
          detached = true
        }
      } else if edits {
        try git.detach()
        detached = true
        before = hooks.isEmpty ? nil : try git.changes()
        try step(.prepare, plan: plan, dryRun: dryRun, source: source) {
          try setReferences(configuration.versionReferences, to: plan.version, changed: &changed)
        }
        if let before, hooks.surrounds(.prepare) { changed += try hookEdits(since: before, besides: changed) }
        if configuration.tagUpdates == .none { changed = try changed.filter { try git.hasChanges($0) } }
        try checkSourceCommit(source, changed: changed, since: before)
        edits = !changed.isEmpty
        if edits { report("Updated \(changed.joined(separator: ", ")).") }
      }
      var committed: String?
      if builds {
        try step(.validate, plan: plan, dryRun: dryRun, source: source) {
          try runValidate(changed: edits ? changed : [], version: plan.version)
        }
        if edits {
          try step(.commit, plan: plan, dryRun: dryRun, source: source) {
            try commitRelease(changed, version: plan.version, dryRun: dryRun)
            committed = try git.head()
          }
        }
      }
      buildCommit = try committed ?? git.head()
      if !configuration.assets.isEmpty { try runHooks(hooks.before(.build), .build, plan: plan, dryRun: dryRun, source: source) }
      if builds { try checkSourceCommit(source, since: before) }
      retained = try buildAssets(plan: plan, releaseCommit: buildCommit, source: source)
      if let retained, !dryRun { try attest(retained) }
      if !configuration.assets.isEmpty { try runHooks(hooks.after(.build), .build, plan: plan, dryRun: dryRun, source: source) }
      try checkHead(buildCommit)
      if builds, !dryRun {
        try runHooks(hooks.before(.tag), .tag, plan: plan, dryRun: false)
        try checkSourceCommit(source, since: before)
        try checkHead(buildCommit)
        try git.tag(plan.tag, message: Self.tagMessage(plan))
        tagged = true
        try runHooks(hooks.after(.tag), .tag, plan: plan, dryRun: false)
        try runHooks(hooks.before(.push), .push, plan: plan, dryRun: false)
        try checkHead(buildCommit)
        try checkTag(plan.tag, buildCommit)
      }
    } catch {
      if tagged { try? git.deleteLocalTag(plan.tag) }
      if let retained { try? FileManager.default.removeItem(at: retained.directory) }
      // Edits that were not committed would follow the checkout back to the branch.
      if detached { undoEdits(changed, since: before) }
      throw error
    }
    if dryRun {
      if let retained { try? FileManager.default.removeItem(at: retained.directory) }
      if plan.earlierBuild == nil {
        report(
          edits
            ? "The version references would be set to \(plan.version) in a commit on no branch, which would get the tag."
            : "The tag would point at \(source.prefix(7)).")
      }
      if let names = retained?.all.map(\.name), destinations.contains(.github) {
        report("\(names.joined(separator: ", ")) would be attached to the GitHub Release \(plan.tag).")
      }
      if attester != nil { report("Before the tag, the assets and their inventory would be attested, and the attestations checked.") }
      report("Nothing would be pushed to a branch, and the changelog would not change.")
      if let keep = configuration.channels[channel]?.keep, let host {
        // Listing is read-only, so the dry run names what would go, as of now.
        let old = try oldBuilds(of: channel, keep: keep, current: plan.tag, host: host)
        report(
          old.isEmpty
            ? "No older build of \(channel) would be deleted, since \(keep) are kept with this one."
            : "The GitHub Releases and tags of \(old.joined(separator: ", ")) would be deleted, to keep \(keep) builds of \(channel) with this one."
        )
      }
      if destinations.contains(.swiftPackageIndex) {
        report("After the build, the package would be checked on the Swift Package Index and submitted if it is not listed.")
      }
      if let command = configuration.successCommand { report("After the build, \(command.joined(separator: " ")) would run.") }
      report("Dry run: nothing was changed.")
      report(plan.notes)
      return plan
    }
    progress.releaseCommit = buildCommit

    if plan.earlierBuild == nil {
      report(
        edits
          ? "Committed \(buildCommit.prefix(7)) on no branch and tagged \(plan.tag)." : "Tagged \(buildCommit.prefix(7)) as \(plan.tag).")
      do {
        try git.run(["push", "--quiet", configuration.remote, "refs/tags/\(plan.tag)"])
      } catch {
        if let retained { try? FileManager.default.removeItem(at: retained.directory) }
        let message = (error as? ReleaseError)?.message ?? error.localizedDescription
        if try git.remoteTag(remote: configuration.remote, tag: plan.tag) != nil {
          throw ReleaseError(
            "\(message) The tag \(plan.tag) appeared on \(configuration.remote) while this build ran. Run the builds of a channel one at a time, in a concurrency group."
          )
        }
        throw ReleaseError(message)
      }
      report("Pushed \(plan.tag) to \(configuration.remote), and no branch.")
    }

    do {
      if builds { try runHooks(hooks.after(.push), .push, plan: plan, dryRun: false) }
      if destinations.contains(.github), let host {
        try runHooks(hooks.before(.host), .host, plan: plan, dryRun: false)
        if try host.releaseExists(tag: plan.tag) {
          report("The GitHub Release \(plan.tag) already exists.")
          try correctFlags(plan.version, tag: plan.tag, maintenance: plan.maintenance, host: host)
        } else {
          // A build is never the latest release, so it never replaces a final release on the repository page.
          try host.createRelease(tag: plan.tag, title: plan.tag, notes: plan.notes, latest: false, prerelease: true)
          report("Created the GitHub Release \(plan.tag).")
        }
      }
      if let retained, let host {
        try retained.verify()
        let uploaded = try host.attachAssets(tag: plan.tag, assets: retained.all, from: retained.directory)
        report("Attached \(retained.all.count) assets to the GitHub Release \(plan.tag), \(uploaded.count) uploaded.")
      }
      if destinations.contains(.github), host != nil { try runHooks(hooks.after(.host), .host, plan: plan, dryRun: false) }
      try step(.verify, plan: plan, dryRun: false) {
        guard try git.remoteTag(remote: configuration.remote, tag: plan.tag) == buildCommit else {
          throw ReleaseError("The tag \(plan.tag) on \(configuration.remote) does not point at the build commit.")
        }
      }
      if destinations.contains(.github), let host, try !host.releaseExists(tag: plan.tag) {
        throw ReleaseError("The GitHub Release \(plan.tag) does not exist.")
      }
      report(destinations.contains(.github) ? "Verified the tag and the GitHub Release." : "Verified the tag.")
    } catch {
      if let retained { report("The retained assets are in \(retained.directory.path).") }
      let message = (error as? ReleaseError)?.message ?? error.localizedDescription
      throw ReleaseError("\(message) The tag \(plan.tag) is pushed, so run the build again to finish it.")
    }
    if let retained { try? FileManager.default.removeItem(at: retained.directory) }
    progress.verification = submitToPackageIndex(destinations).rawValue
    // Last, since the build is public: a failure fails the command, as a failed success command does, and leaves the rest for the
    // next build.
    if let keep = configuration.channels[channel]?.keep, let host {
      do {
        let old = try oldBuilds(of: channel, keep: keep, current: plan.tag, host: host)
        for tag in old { try host.deleteRelease(tag: tag) }
        if !old.isEmpty {
          report("Deleted the GitHub Releases and tags of \(old.joined(separator: ", ")), to keep \(keep) builds of \(channel).")
        }
      } catch {
        let message = (error as? ReleaseError)?.message ?? error.localizedDescription
        throw ReleaseError("Released \(plan.version), but deleting older builds of \(channel) failed: \(message)")
      }
    }
    report("Released \(plan.version).")
    return plan
  }

  /// The tags of the builds of a channel to delete, oldest first: all but the current build and the newest `keep - 1` others. Only
  /// prereleases whose tag is exactly a build of the channel count. A final release, another channel, and another prerelease never
  /// do.
  private func oldBuilds(of channel: String, keep: Int, current: String, host: ReleaseHost) throws -> [String] {
    let builds = try host.publishedReleases().compactMap { release -> (version: Version, tag: String)? in
      guard release.prerelease, release.tag.hasPrefix(configuration.tagPrefix),
        let version = Version(String(release.tag.dropFirst(configuration.tagPrefix.count))),
        PrereleaseChannel.build(of: version, channel: channel) != nil
      else { return nil }
      return (version, release.tag)
    }.sorted { $0.version > $1.version }
    return builds.filter { $0.tag != current }.dropFirst(keep - 1).reversed().map(\.tag)
  }
}
