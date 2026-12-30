import Foundation

// MARK: Tag-Only Releases

extension ReleaseWorkflow {
  /// Checks the checkout and decides a release that pushes only its tag, without changing anything. The branch does not tell which
  /// version is released, and may move on, so the version is given or, with the semantic workflow, chosen from the commits.
  func planTagOnly(bump: Bump?, date: String) throws -> ReleasePlan {
    let exact = try tagOnlyVersion(bump)
    let (branch, maintenance) = try releaseBranch()
    let source = try git.head()
    let tip = try fetchTip(of: branch, containing: source)
    try requireHistory()

    let remoteTags = try git.remoteTags(remote: configuration.remote)
    let latest = try latestRelease(in: tip, remoteTags: remoteTags)
    if let earlier = try earlierRelease(
      of: exact, source: source, tip: tip, remoteTags: remoteTags, branch: branch, maintenance: maintenance)
    {
      guard let notes = try releaseTagNotes(tag: earlier.tag, version: earlier.version) else {
        throw ReleaseError("The tag \(earlier.tag) already exists, and was not made by spr, which cannot finish its release.")
      }
      try checkPublishing(configuration.destinations)
      return ReleasePlan(
        branch: branch, maintenance: maintenance, latest: latest?.version, version: earlier.version,
        next: earlier.version.nextDevelopment, tag: earlier.tag, date: date, notes: notes, unfinished: earlier.commit)
    }

    // Another version of the same commit is not what this one is compared with, or it would have no changes.
    let earlier: (TaggedRelease) throws -> Bool = { release in
      guard let commit = remoteTags[release.tag] else { return true }
      return try !wasReleased(TaggedRelease(version: release.version, tag: release.tag, commit: commit), from: source)
    }
    let baseline = try latestRelease(in: source, remoteTags: remoteTags) { try !$0.version.isPrerelease && earlier($0) }
    let semantic = try semanticCommits(after: baseline, upTo: source)
    let version = try chooseVersion(bump: bump, section: nil, latest: baseline?.version, prereleased: false, semantic: semantic)
    let tag = try newTag(for: version, after: latest?.version, remoteTags: remoteTags)
    try checkReferences(releasedReferences(for: version), version: version)
    try checkPublishing(configuration.destinations)
    // A floating tag that someone else set stops the release before anything changes.
    _ = try floatingTagMoves(version, commit: nil)

    let notes: String
    if let semantic {
      notes = semanticNotes(semantic)
    } else if configuration.changelogFormat == .githubReleaseNotes {
      let previous = try latestRelease(in: source, remoteTags: remoteTags, where: earlier)
      notes = try generatedNotes(version: version, tag: tag, commit: source, previousTag: previous?.tag)
    } else {
      notes = try releasedNotes(of: version)
    }
    return ReleasePlan(
      branch: branch, maintenance: maintenance, latest: latest?.version, version: version, next: version.nextDevelopment, tag: tag,
      date: date, notes: notes)
  }

  /// The version that a tag-only release is given, or nil when the semantic workflow chooses it.
  private func tagOnlyVersion(_ bump: Bump?) throws -> Version? {
    switch bump {
    case .exact(let version)?: return version
    case let bump?:
      throw ReleaseError(
        "A tag-only release cannot take \(bump), since another run would release another version. Give the exact version, such as 1.2.3.")
    case nil:
      guard configuration.workflow == .semantic else {
        throw ReleaseError("A tag-only release needs the exact version to release, such as 1.2.3, since it changes no branch.")
      }
      return nil
    }
  }

  /// The release that this run finishes, or nil for a new one. Several versions can be released from one commit, so a given
  /// version finds only its own tag. Without one, it is the highest release made from the checked out commit, which is a stable one
  /// unless prereleases count.
  func earlierRelease(
    of version: Version?, source: String, tip: String, remoteTags: [String: String], branch: String, maintenance: Bool,
    prereleases: Bool = false
  ) throws -> TaggedRelease? {
    if let version {
      let tag = configuration.tagPrefix + version.description
      guard let commit = remoteTags[tag], let release = release(tag: tag, commit: commit) else { return nil }
      try fetchTags([release])
      if try wasReleased(release, from: source) { return release }
      if requiresSource {
        // Only a release that spr made from this branch can be finished from its commit.
        guard try releaseTagNotes(tag: tag, version: version) != nil, try belongs(release, to: tip) else {
          throw ReleaseError(
            "The tag \(tag) already exists at commit \(commit), and spr cannot finish it as a release of \(branch). Release another version."
          )
        }
        let other = try offBranchSource(of: release) ?? commit
        // A run at that commit reads its settings, which can differ from the ones here.
        let advice: String
        if isTagOnly(at: other) {
          advice = "Give that commit to finish its release, or release another version."
        } else if try missing((version, tag, commit), head: source, maintenance: maintenance, branch: branch) != nil {
          advice = "Give no commit to finish its release, or release another version."
        } else {
          advice = "Release another version."
        }
        throw ReleaseError("Version \(version) is already released from commit \(other), not from \(source). \(advice)")
      }
      // From another commit, a release is finished only when it lacks something. Otherwise this commit needs another version.
      guard try belongs(release, to: tip),
        try missing((version, tag, commit), head: source, maintenance: maintenance, branch: branch) != nil
      else {
        return nil
      }
      return release
    }
    let releases = remoteTags.compactMap { release(tag: $0.key, commit: $0.value) }.filter { prereleases || !$0.version.isPrerelease }
    try fetchTags(releases)
    return try releases.sorted { $0.version > $1.version }.first { try wasReleased($0, from: source) }
  }

  /// Whether a run at another commit makes a tag-only release with the same tags. Without readable settings there, it makes none.
  private func isTagOnly(at commit: String) -> Bool {
    guard let settings = try? releasedConfiguration(commit) else { return false }
    return settings.branchUpdates == .none && settings.tagPrefix == configuration.tagPrefix
  }

  /// Whether a release was made from this commit.
  private func wasReleased(_ release: TaggedRelease, from source: String) throws -> Bool {
    if release.commit == source { return true }
    return try offBranchSource(of: release) == source
  }

  /// The notes in the changelog, which must have the section of the version already, since the release does not change the branch.
  private func releasedNotes(of version: Version) throws -> String {
    guard let section = try readChangelog().releasedSection(of: version) else {
      throw ReleaseError(
        "\(configuration.changelog) has no section with the version \(version) and a date. A tag-only release does not change the branch, so add the section first."
      )
    }
    guard !section.entries.isEmpty else { throw ReleaseError("The section of \(version) in \(configuration.changelog) has no entries.") }
    return Changelog.notes(for: section)
  }
}
