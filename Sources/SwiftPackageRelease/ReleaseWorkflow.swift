import Foundation

public typealias Reporter = @Sendable (String) -> Void

/// Everything decided about a release before anything is changed.
public struct ReleasePlan: Equatable, Sendable {
  public let branch: String
  /// Whether the branch is a listed branch other than the main release branch, such as a patch branch of an older version.
  public let maintenance: Bool
  /// The highest version tag that exists, if any. On a maintenance branch, the highest one in the history of the checkout.
  public let latest: Version?
  public let version: Version
  public let next: Version
  public let tag: String
  public let date: String
  public let notes: String
}

/// Releases a package: date the changelog, update references, validate, commit, tag, push, announce, start the next version, verify.
public struct ReleaseWorkflow: Sendable {
  public let root: URL
  public let configuration: Configuration
  public let runner: CommandRunner
  public let host: ReleaseHost?
  public let index: PackageIndex?
  public let report: Reporter

  public init(
    root: URL, configuration: Configuration, runner: CommandRunner, host: ReleaseHost?, index: PackageIndex? = nil,
    report: @escaping Reporter = { _ in }
  ) {
    self.root = root
    self.configuration = configuration
    self.runner = runner
    self.host = host
    self.index = index
    self.report = report
  }

  private var git: Git { Git(runner: runner, root: root) }

  /// Checks the checkout and decides the release without changing anything.
  public func plan(bump: Bump?, date: String) throws -> ReleasePlan {
    let changelog = try readChangelog()
    let section = try changelog.nextSection()
    guard !section.entries.isEmpty else {
      throw ReleaseError("The next section of \(configuration.changelog) has no entries.")
    }
    guard try git.isClean() else {
      throw ReleaseError("The checkout has uncommitted changes.")
    }

    let main = try configuration.branch ?? git.defaultBranch(remote: configuration.remote)
    let allowed = configuration.branches ?? [main]
    let branch = try git.currentBranch()
    guard allowed.contains(branch) else {
      throw ReleaseError("Releases are made from \(allowed.joined(separator: ", ")), but the checkout is on \(branch).")
    }
    let maintenance = branch != main
    guard let tip = try git.remoteBranchTip(remote: configuration.remote, branch: branch) else {
      throw ReleaseError("\(configuration.remote) has no branch \(branch).")
    }
    guard try git.head() == tip else {
      throw ReleaseError("The checkout is not at the tip of \(configuration.remote)/\(branch). Push or pull first.")
    }

    // A maintenance branch continues an older version, so only the tags in its own history count.
    let latest = try latestVersion(mergedInto: maintenance ? "HEAD" : nil)
    let version = try chooseVersion(bump: bump, section: section, latest: latest)
    if let latest, version <= latest {
      throw ReleaseError("Version \(version) must be greater than the latest release, \(latest).")
    }
    let tag = configuration.tagPrefix + version.description
    if try git.localTagExists(tag) || git.remoteTag(remote: configuration.remote, tag: tag) != nil {
      throw ReleaseError("The tag \(tag) already exists.")
    }
    for reference in configuration.versionReferences + configuration.releaseReferences {
      _ = try References.updated(try read(reference.file), for: reference, version: version)
    }
    if configuration.publishes(to: .github) && host == nil {
      throw ReleaseError("The github destination is configured but there is no host to create the release.")
    }

    return ReleasePlan(
      branch: branch, maintenance: maintenance, latest: latest, version: version, next: version.bumped(.patch), tag: tag, date: date,
      notes: Changelog.notes(for: section))
  }

  /// Plans the release and, unless this is a dry run, performs it.
  @discardableResult
  public func run(bump: Bump?, date: String, dryRun: Bool) throws -> ReleasePlan {
    let plan = try plan(bump: bump, date: date)
    report("Releasing \(plan.version) as tag \(plan.tag) from \(plan.branch)" + (plan.latest.map { ", after \($0)." } ?? "."))
    if dryRun {
      if configuration.publishes(to: .swiftPackageIndex) {
        report("After the release, the package would be checked on the Swift Package Index and submitted if it is not listed.")
      }
      report("Dry run: nothing was changed.")
      report(plan.notes)
      return plan
    }

    let changelog = try readChangelog()
    let section = try changelog.nextSection()
    let referenceFiles = Set((configuration.versionReferences + configuration.releaseReferences).map(\.file))
    let changed = [configuration.changelog] + referenceFiles.sorted()

    // Prepare the release commit.
    do {
      try write(changelog.releasing(section, version: plan.version, date: plan.date).text, to: configuration.changelog)
      for reference in configuration.versionReferences + configuration.releaseReferences {
        try write(References.updated(try read(reference.file), for: reference, version: plan.version), to: reference.file)
      }
      report("Updated \(changed.joined(separator: ", ")).")
      for command in configuration.validate {
        guard let executable = command.first else { throw ReleaseError("A validate command in \(Configuration.fileName) is empty.") }
        report("Running \(command.joined(separator: " ")).")
        try runner.output(executable, Array(command.dropFirst()), in: root)
      }
    } catch {
      // Nothing has been committed, so put the files back as they were.
      try? git.restore(changed)
      throw error
    }

    try git.commit(paths: changed, message: "Release \(plan.version)")
    let releaseCommit = try git.head()
    try git.tag(plan.tag)
    report("Committed \(releaseCommit.prefix(7)) and tagged \(plan.tag).")

    // From here on the release is public, so failures say what already happened.
    do {
      try git.pushAtomically(remote: configuration.remote, refspecs: ["HEAD:refs/heads/\(plan.branch)", "refs/tags/\(plan.tag)"])
      report("Pushed \(plan.branch) and \(plan.tag) to \(configuration.remote).")
      if configuration.publishes(to: .github), let host {
        // A patch to an older version must not replace the latest release.
        try host.createRelease(tag: plan.tag, title: plan.tag, notes: plan.notes, latest: !plan.maintenance)
        report("Created the GitHub Release \(plan.tag).")
      }
      try startNextVersion(plan: plan, like: section)
      try verify(plan: plan, releaseCommit: releaseCommit)
    } catch let error as ReleaseError {
      throw ReleaseError("\(error.message) The release commit may already be pushed, see RELEASING for recovery.")
    }
    submitToPackageIndex()
    report("Released \(plan.version).")
    return plan
  }

  /// Makes sure the package is listed. The release is already public, so a problem here is reported, never thrown.
  private func submitToPackageIndex() {
    guard configuration.publishes(to: .swiftPackageIndex) else { return }
    guard let index else {
      report("Warning: the swift-package-index destination is configured but there is no client for it.")
      return
    }
    do {
      guard let repository = PackageRepository(remoteURL: try git.remoteURL(configuration.remote)) else {
        report("Warning: \(configuration.remote) is not a GitHub repository, so it cannot be submitted to the Swift Package Index.")
        return
      }
      switch try index.status(of: repository) {
      case .indexed:
        report("The Swift Package Index lists \(repository.pageURL) and picks up new tags by itself.")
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
          return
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
  }

  private func startNextVersion(plan: ReleasePlan, like section: Changelog.Section) throws {
    let changelog = try readChangelog().addingNextSection(like: section, version: plan.next)
    try write(changelog.text, to: configuration.changelog)
    for reference in configuration.versionReferences {
      try write(References.updated(try read(reference.file), for: reference, version: plan.next), to: reference.file)
    }
    let paths = [configuration.changelog] + Set(configuration.versionReferences.map(\.file)).sorted()
    try git.commit(paths: paths, message: "Preparing next development iteration, \(plan.next).")
    try git.run(["push", "--quiet", configuration.remote, "HEAD:refs/heads/\(plan.branch)"])
    report("Started \(plan.next).")
  }

  private func verify(plan: ReleasePlan, releaseCommit: String) throws {
    guard try git.remoteTag(remote: configuration.remote, tag: plan.tag) == releaseCommit else {
      throw ReleaseError("The tag \(plan.tag) on \(configuration.remote) does not point at the release commit.")
    }
    guard try git.remoteBranchTip(remote: configuration.remote, branch: plan.branch) == git.head() else {
      throw ReleaseError("\(configuration.remote)/\(plan.branch) does not point at the next development commit.")
    }
    if configuration.publishes(to: .github), let host, try !host.releaseExists(tag: plan.tag) {
      throw ReleaseError("The GitHub Release \(plan.tag) does not exist.")
    }
    report(
      configuration.publishes(to: .github) ? "Verified the tag, the branch, and the GitHub Release." : "Verified the tag and the branch.")
  }

  /// The highest version among the tags that carry the configured prefix, or among those reachable from a commit when one is given.
  public func latestVersion(mergedInto commit: String? = nil) throws -> Version? {
    try git.tags(mergedInto: commit).compactMap { name -> Version? in
      guard name.hasPrefix(configuration.tagPrefix) else { return nil }
      return Version(String(name.dropFirst(configuration.tagPrefix.count)))
    }.max()
  }

  private func chooseVersion(bump: Bump?, section: Changelog.Section, latest: Version?) throws -> Version {
    switch bump {
    case .exact(let version)?:
      return version
    case let bump?:
      guard let latest else {
        throw ReleaseError("There is no release to bump yet. Give the first version, such as 1.0.0.")
      }
      return latest.bumped(bump)
    case nil:
      guard let version = section.version else {
        throw ReleaseError("Give major, minor, patch, or a version, since the changelog heading does not name one.")
      }
      return version
    }
  }

  private func readChangelog() throws -> Changelog {
    Changelog(try read(configuration.changelog))
  }

  private func read(_ path: String) throws -> String {
    let url = root.appendingPathComponent(path)
    guard let data = FileManager.default.contents(atPath: url.path) else {
      throw ReleaseError("Cannot read \(path).")
    }
    return String(decoding: data, as: UTF8.self)
  }

  private func write(_ text: String, to path: String) throws {
    do {
      try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    } catch {
      throw ReleaseError("Cannot write \(path): \(error.localizedDescription)")
    }
  }
}
