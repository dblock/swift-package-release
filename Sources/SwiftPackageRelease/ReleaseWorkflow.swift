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
  /// Writes the notes when the changelog format is not a file, such as `github-release-notes`.
  public let releaseNotes: ReleaseNotesProvider?
  /// Fetches the files of `download`.
  public let fetcher: Fetcher?
  /// Attests the assets before the tag, when asked.
  public let attester: Attester?
  public let report: Reporter

  public init(
    root: URL, configuration: Configuration, runner: CommandRunner, host: ReleaseHost?, index: PackageIndex? = nil,
    releaseNotes: ReleaseNotesProvider? = nil, fetcher: Fetcher? = nil, attester: Attester? = nil,
    report: @escaping Reporter = { _ in }
  ) {
    self.fetcher = fetcher
    self.attester = attester
    self.root = root
    self.configuration = configuration
    self.runner = runner
    self.host = host
    self.index = index
    self.releaseNotes = releaseNotes
    self.report = report
  }

  private var git: Git { Git(runner: runner, root: root) }

  /// Checks the checkout and decides the release without changing anything.
  public func plan(bump: Bump?, date: String) throws -> ReleasePlan {
    let section = try nextSection()
    if let section, section.entries.isEmpty {
      throw ReleaseError("The next section of \(configuration.changelog) has no entries.")
    }
    let changes = try git.changes()
    guard changes.isEmpty else {
      throw ReleaseError(CleanCheckout.message("The checkout has uncommitted changes", changes: changes))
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

    // A maintenance branch continues an older version, so only the tags in its own history count. The semantic workflow reads the
    // commits since a release in the history, so it compares with that release too.
    let semanticWorkflow = configuration.workflow == .semantic
    let scope = maintenance || semanticWorkflow ? "HEAD" : nil
    let latest = try latestVersion(mergedInto: scope)
    // Bumps and the semantic baseline start from the highest final release, so major, minor, and patch never skip the version a
    // prerelease leads to, while the new version must still be greater than every release, prereleases included.
    let latestFinal = latest?.isPrerelease == true ? try latestVersion(mergedInto: scope, includingPrereleases: false) : latest
    let semantic = try semanticCommits(after: latestFinal, upTo: tip)
    let version = try chooseVersion(
      bump: bump, section: section, latest: latestFinal, prereleased: latest != nil && latestFinal == nil, semantic: semantic)
    if let latest, version <= latest {
      throw ReleaseError("Version \(version) must be greater than the latest release, \(latest).")
    }
    let tag = configuration.tagPrefix + version.description
    if try git.localTagExists(tag) || git.remoteTag(remote: configuration.remote, tag: tag) != nil {
      throw ReleaseError("The tag \(tag) already exists.")
    }
    for reference in releasedReferences(for: version) {
      _ = try References.updated(try read(reference.file), for: reference, version: version)
    }
    // The next version can have another shape, such as 1.3.0-beta.1 after 1.3.0-beta, and is written after the push.
    for reference in configuration.versionReferences {
      _ = try References.updated(try read(reference.file), for: reference, version: version.nextDevelopment)
    }
    // The release commit and the annotated tag both record who made them.
    guard try git.hasIdentity() else {
      throw ReleaseError("Git does not know who is releasing. Set user.name and user.email.")
    }
    if configuration.publishes(to: .github) && host == nil {
      throw ReleaseError("The github destination is configured but there is no host to create the release.")
    }
    if !configuration.assets.isEmpty { _ = try assetInventoryName() }
    if let attester {
      guard !configuration.assets.isEmpty else {
        throw ReleaseError(
          "Attestations cover release assets, and \(Configuration.fileName) has none. Swift Package Manager resolves the release from its tag, so there is no package archive to attest."
        )
      }
      try attester.prepare()
    }
    if !configuration.download.isEmpty {
      guard fetcher != nil else { throw ReleaseError("\(Configuration.fileName) has downloads but there is nothing to fetch them.") }
      // Checked again before downloading, but a directory that cannot be used is better found before anything changes.
      try Downloads.check(configuration.download, root: root, runner: runner)
    }

    let notes: String
    if let section {
      notes = Changelog.notes(for: section)
    } else if let semantic {
      let written = ConventionalCommits.notes(for: semantic.commits)
      // An explicit version can release history without changes, which still needs notes.
      notes = written.isEmpty ? "No changes since \(semantic.baseline ?? "the start of the history")." : written
    } else {
      // Asked once, after every check passed, so that the release and its recovery use exactly this text.
      guard let releaseNotes else {
        throw ReleaseError(
          "The \(configuration.changelogFormat.rawValue) changelog format is configured but there is nothing to generate the notes.")
      }
      let previous = try (maintenance ? latest : latestVersion(mergedInto: "HEAD")).map { configuration.tagPrefix + $0.description }
      notes = try releaseNotes.notes(for: ReleaseNotesRequest(version: version, tag: tag, commit: tip, previousTag: previous))
      guard !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw ReleaseError("The generated release notes for \(tag) are empty.")
      }
    }

    return ReleasePlan(
      branch: branch, maintenance: maintenance, latest: latest, version: version, next: version.nextDevelopment, tag: tag, date: date,
      notes: notes)
  }

  /// What a release has done so far, for the `success` and `failure` commands.
  private final class Progress {
    var plan: ReleasePlan?
    var releaseCommit: String?
  }

  /// Plans the release and, unless this is a dry run, performs it, then runs the `success` or the `failure` command.
  @discardableResult
  public func run(bump: Bump?, date: String, dryRun: Bool) throws -> ReleasePlan {
    // A dry run changes nothing, so there is nothing to report to the callbacks.
    if dryRun { return try perform(bump: bump, date: date, dryRun: true, progress: Progress()) }
    let progress = Progress()
    let plan: ReleasePlan
    do {
      plan = try perform(bump: bump, date: date, dryRun: false, progress: progress)
    } catch {
      if let command = configuration.failure {
        do {
          let message = (error as? ReleaseError)?.message ?? error.localizedDescription
          try runCallback(command, status: "failure", progress: progress, error: message)
        } catch {
          // The release already failed, and its error is the one that matters.
          report("Warning: the failure command failed: \((error as? ReleaseError)?.message ?? error.localizedDescription)")
        }
      }
      throw error
    }
    if let command = configuration.success {
      do {
        try runCallback(command, status: "success", progress: progress, error: nil)
      } catch {
        let message = (error as? ReleaseError)?.message ?? error.localizedDescription
        throw ReleaseError("Released \(plan.version), but the success command failed: \(message)")
      }
    }
    return plan
  }

  /// Runs a callback in the root with the release status and what is known about the release as `SPR_` variables. Every variable
  /// is set, empty when it is not known, so that a value from the environment `spr` runs in cannot pass for one.
  private func runCallback(_ command: [String], status: String, progress: Progress, error: String?) throws {
    let environment = [
      "SPR_STATUS": status,
      "SPR_RELEASE_VERSION": progress.plan?.version.description ?? "",
      "SPR_RELEASE_TAG": progress.plan?.tag ?? "",
      "SPR_RELEASE_COMMIT": progress.releaseCommit ?? "",
      "SPR_ERROR": error ?? "",
    ]
    report("Running \(command.joined(separator: " ")).")
    try runner.output(command[0], Array(command.dropFirst()), in: root, environment: environment)
  }

  private func perform(bump: Bump?, date: String, dryRun: Bool, progress: Progress) throws -> ReleasePlan {
    let plan = try plan(bump: bump, date: date)
    progress.plan = plan
    report("Releasing \(plan.version) as tag \(plan.tag) from \(plan.branch)" + (plan.latest.map { ", after \($0)." } ?? "."))
    if plan.version.isPrerelease, configuration.publishes(to: .github) {
      report("\(plan.version) is a prerelease, so its GitHub Release is marked as one, and not as the latest release.")
    }
    if dryRun {
      if !configuration.assets.isEmpty {
        report(
          "After the release commit, the package command would run, and the files that \(configuration.assets.joined(separator: ", ")) match would be checked and attached to the GitHub Release."
        )
      }
      if attester != nil {
        report("Before the tag, the assets and their inventory would be attested, and the attestations checked.")
      }
      if configuration.publishes(to: .swiftPackageIndex) {
        report("After the release, the package would be checked on the Swift Package Index and submitted if it is not listed.")
      }
      if let command = configuration.success {
        report("After the release, \(command.joined(separator: " ")) would run.")
      }
      report("Dry run: nothing was changed.")
      report(plan.notes)
      return plan
    }

    let section = try nextSection()
    if section == nil {
      // Printed before anything changes, so a release that stops later can be finished with the same notes.
      report("Generated the release notes:")
      report(plan.notes)
    }
    let referenceFiles = Set(releasedReferences(for: plan.version).map(\.file))
    let changed = (section == nil ? [] : [configuration.changelog]) + referenceFiles.sorted()

    // Prepare the release commit.
    do {
      if let section {
        try write(readChangelog().releasing(section, version: plan.version, date: plan.date).text, to: configuration.changelog)
      }
      for reference in releasedReferences(for: plan.version) {
        try write(References.updated(try read(reference.file), for: reference, version: plan.version), to: reference.file)
      }
      if !changed.isEmpty { report("Updated \(changed.joined(separator: ", ")).") }
      // The release commit holds only the release edits, so the commands must leave everything else, and the edits, as they were.
      let before = configuration.validate.isEmpty ? [] : try git.changes()
      let edits = configuration.validate.isEmpty ? [] : try changed.map { try read($0) }
      for command in configuration.validate {
        guard let executable = command.first else { throw ReleaseError("A validate command in \(Configuration.fileName) is empty.") }
        report("Running \(command.joined(separator: " ")).")
        try runner.output(executable, Array(command.dropFirst()), in: root)
      }
      if !configuration.validate.isEmpty {
        var unexpected = try git.changes().filter { !before.contains($0) }
        for (path, edit) in zip(changed, edits) where (try? read(path)) != edit {
          let change = CheckoutChange(status: " M", path: path)
          if !unexpected.contains(where: { $0.path == path || $0.path.hasSuffix("/" + path) }) { unexpected.insert(change, at: 0) }
        }
        guard unexpected.isEmpty else {
          throw ReleaseError(CleanCheckout.message("The validate commands changed the checkout", changes: unexpected))
        }
      }
    } catch {
      // Nothing has been committed, so put the files back as they were.
      try? git.restore(changed)
      throw error
    }

    let start = try git.head()
    // Without a changelog or references, nothing changes, so the checked out commit is the release.
    if !changed.isEmpty { try git.commit(paths: changed, message: "Release \(plan.version)") }
    let releaseCommit = try git.head()
    var retained: RetainedAssets?
    do {
      retained = try buildAssets(plan: plan, releaseCommit: releaseCommit)
      if let attester, let retained {
        try attester.attest(retained.all.map { retained.directory.appendingPathComponent($0.name) })
        try retained.verify()
        report("Attested \(retained.all.map(\.name).joined(separator: ", ")), and checked the attestations.")
      }
      // The tag keeps the notes, so a release that stops after the push can be finished with the text it would have published.
      try git.tag(plan.tag, message: Self.tagMessage(plan))
    } catch {
      if let retained { try? FileManager.default.removeItem(at: retained.directory) }
      // Nothing is tagged or pushed, so undo the release commit and the checkout can release again.
      let failure = error as? ReleaseError ?? ReleaseError(error.localizedDescription)
      guard releaseCommit != start else { throw failure }
      do {
        try git.undoCommits(to: start)
      } catch {
        throw ReleaseError("\(failure.message) The release commit \(releaseCommit.prefix(7)) is not pushed; reset to \(start.prefix(7)).")
      }
      throw ReleaseError("\(failure.message) Undid the release commit, which was not pushed.")
    }
    // Only a tagged commit is reported, since a commit that failed before the tag is undone.
    progress.releaseCommit = releaseCommit
    report(
      changed.isEmpty ? "Tagged \(releaseCommit.prefix(7)) as \(plan.tag)." : "Committed \(releaseCommit.prefix(7)) and tagged \(plan.tag)."
    )

    // From here on the release is public, so failures say what already happened.
    do {
      try git.pushAtomically(remote: configuration.remote, refspecs: ["HEAD:refs/heads/\(plan.branch)", "refs/tags/\(plan.tag)"])
      report("Pushed \(plan.branch) and \(plan.tag) to \(configuration.remote).")
      if configuration.publishes(to: .github), let host {
        // A patch to an older version and a prerelease must not replace the latest release.
        try host.createRelease(
          tag: plan.tag, title: plan.tag, notes: plan.notes, latest: !plan.maintenance && !plan.version.isPrerelease,
          prerelease: plan.version.isPrerelease)
        report("Created the GitHub Release \(plan.tag).")
      }
      if let retained, let host {
        try retained.verify()
        let uploaded = try host.attachAssets(tag: plan.tag, assets: retained.all, from: retained.directory)
        report("Attached \(retained.all.count) assets to the GitHub Release \(plan.tag), \(uploaded.count) uploaded.")
      }
      try startNextVersion(plan: plan, like: section)
      try verify(plan: plan, releaseCommit: releaseCommit)
    } catch {
      // The copies are kept, so that missing assets can be attached by hand.
      if let retained { report("The retained assets are in \(retained.directory.path).") }
      let message = (error as? ReleaseError)?.message ?? error.localizedDescription
      throw ReleaseError("\(message) The release commit may already be pushed, see RELEASING for recovery.")
    }
    if let retained { try? FileManager.default.removeItem(at: retained.directory) }
    submitToPackageIndex()
    report("Released \(plan.version).")
    return plan
  }

  /// Runs the package command on the release commit, retains the matching files with their inventory, and checks the copies.
  private func buildAssets(plan: ReleasePlan, releaseCommit: String) throws -> RetainedAssets? {
    guard !configuration.assets.isEmpty else { return nil }
    let identity = ["release-version": plan.version.description, "release-commit": releaseCommit]
    if let fetcher, !configuration.download.isEmpty {
      try Downloads.run(configuration.download, root: root, fetcher: fetcher, runner: runner, report: report)
    }
    if let command = configuration.packageCommand {
      try runAssetCommand(command, placeholders: identity, name: "packageCommand")
    }
    let paths = try ReleaseAssets.select(patterns: configuration.assets, in: root)
    let name = try assetInventoryName()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-assets-\(UUID().uuidString)")
    do {
      let retained = try ReleaseAssets.retain(
        paths: paths, from: root, into: directory, name: name, version: plan.version.description, commit: releaseCommit)
      report("Retained the assets and \(retained.inventoryAsset.name) in \(directory.path).")
      if let command = configuration.artifactCheckCommand {
        try runAssetCommand(
          command, placeholders: identity.merging(["artifact-directory": directory.path]) { _, new in new }, name: "artifactCheckCommand")
      }
      try retained.verify()
      return retained
    } catch {
      try? FileManager.default.removeItem(at: directory)
      throw error
    }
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

  /// Runs a project command with the release identity as placeholders and as `SPR_` variables, and checks it left the checkout clean.
  private func runAssetCommand(_ command: [String], placeholders: [String: String], name: String) throws {
    let expanded = ReleaseAssets.expand(command, placeholders: placeholders)
    let environment = Dictionary(
      uniqueKeysWithValues: placeholders.map { ("SPR_" + $0.key.uppercased().replacingOccurrences(of: "-", with: "_"), $0.value) })
    report("Running \(expanded.joined(separator: " ")).")
    try runner.output(expanded[0], Array(expanded.dropFirst()), in: root, environment: environment)
    let changes = try git.changes()
    guard changes.isEmpty else {
      throw ReleaseError(
        CleanCheckout.message("The \(name) in \(Configuration.fileName) changed the checkout", changes: changes)
          + "\nWrite its output to an ignored directory, such as .build.")
    }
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

  private func startNextVersion(plan: ReleasePlan, like section: Changelog.Section?) throws {
    if let section {
      try write(readChangelog().addingNextSection(like: section, version: plan.next).text, to: configuration.changelog)
    }
    for reference in configuration.versionReferences {
      try write(References.updated(try read(reference.file), for: reference, version: plan.next), to: reference.file)
    }
    let paths = (section == nil ? [] : [configuration.changelog]) + Set(configuration.versionReferences.map(\.file)).sorted()
    // With no file that carries the version, the next version exists only as the next tag.
    guard !paths.isEmpty else { return }
    try git.commit(paths: paths, message: "Preparing next development iteration, \(plan.next).")
    try git.run(["push", "--quiet", configuration.remote, "HEAD:refs/heads/\(plan.branch)"])
    report("Started \(plan.next).")
  }

  private func verify(plan: ReleasePlan, releaseCommit: String) throws {
    guard try git.remoteTag(remote: configuration.remote, tag: plan.tag) == releaseCommit else {
      throw ReleaseError("The tag \(plan.tag) on \(configuration.remote) does not point at the release commit.")
    }
    guard try git.remoteBranchTip(remote: configuration.remote, branch: plan.branch) == git.head() else {
      throw ReleaseError("\(configuration.remote)/\(plan.branch) does not point at the last commit of the release.")
    }
    if configuration.publishes(to: .github), let host, try !host.releaseExists(tag: plan.tag) {
      throw ReleaseError("The GitHub Release \(plan.tag) does not exist.")
    }
    report(
      configuration.publishes(to: .github) ? "Verified the tag, the branch, and the GitHub Release." : "Verified the tag and the branch.")
  }

  /// The highest version among the tags that carry the configured prefix, or among those reachable from a commit when one is given.
  /// Prereleases count unless they are excluded.
  public func latestVersion(mergedInto commit: String? = nil, includingPrereleases: Bool = true) throws -> Version? {
    try git.tags(mergedInto: commit).compactMap { name -> Version? in
      guard name.hasPrefix(configuration.tagPrefix), let version = Version(String(name.dropFirst(configuration.tagPrefix.count))),
        includingPrereleases || !version.isPrerelease
      else { return nil }
      return version
    }.max()
  }

  /// The commits since the highest release tag in the history of the source commit, for the semantic workflow, or nil for another.
  private func semanticCommits(after latest: Version?, upTo tip: String) throws -> (baseline: String?, commits: [ParsedCommit])? {
    guard configuration.workflow == .semantic else { return nil }
    guard try !git.isShallow() else {
      throw ReleaseError("The semantic workflow reads the history since the last release, so fetch all of it, not a shallow clone.")
    }
    let baseline = latest.map { configuration.tagPrefix + $0.description }
    let commits = try git.commits(after: baseline.map { "refs/tags/\($0)" }, upTo: tip)
    return (baseline, try ConventionalCommits.parse(commits))
  }

  /// The references a release sets: the version references, and the release references unless it is a prerelease, since they point
  /// at the latest release, which a prerelease is not.
  private func releasedReferences(for version: Version) -> [Configuration.Reference] {
    configuration.versionReferences + (version.isPrerelease ? [] : configuration.releaseReferences)
  }

  /// Chooses the version from the bump, the changelog heading, or the commits. `latest` is the highest final release, and
  /// `prereleased` says that there are only prereleases.
  private func chooseVersion(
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
        throw ReleaseError(
          "No commit since \(semantic.baseline ?? "the start of the history") is a feat, a fix, a perf, a revert, or a breaking change, so there is nothing to release. Give major, minor, patch, or a version to release anyway."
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
  private func nextSection() throws -> Changelog.Section? {
    // The semantic workflow writes its notes from the commits, and reads no changelog.
    guard configuration.workflow == .standard else { return nil }
    switch configuration.changelogFormat {
    case .intridea: return try readChangelog().nextSection()
    case .githubReleaseNotes: return nil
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
