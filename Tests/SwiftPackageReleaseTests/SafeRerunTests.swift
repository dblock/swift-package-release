import Foundation
import Testing

@testable import SwiftPackageRelease

/// Running a release again after it failed past its tag.
@Suite struct SafeRerunTests {
  let date = "2026/12/15"

  /// A release that pushed its tag and failed to create the GitHub Release.
  private func unfinished(host: FakeHost) throws -> TestRepository {
    let repository = try TestRepository()
    host.failToCreate = true
    let error = thrownError { try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false) }
    #expect(error?.message == "Creating the release failed. The tag 1.3.0 is pushed, so run spr release 1.3.0 to finish the release.")
    host.failToCreate = false
    return repository
  }

  private func subjects(_ repository: TestRepository) throws -> String {
    try repository.gitRemote("log", "--format=%s", "master")
  }

  private let finished = "Preparing next development iteration, 1.3.1.\nRelease 1.3.0\nInitial commit"

  @Test(arguments: [nil, Bump.minor, Bump.exact(Version(major: 1, minor: 3, patch: 0))])
  func finishesAReleaseWhoseGitHubReleaseFailed(_ bump: Bump?) throws {
    let host = FakeHost()
    let repository = try unfinished(host: host)
    defer { repository.remove() }
    let tagged = try repository.gitRemote("rev-parse", "refs/tags/1.3.0")
    let capture = Capture()

    let plan = try repository.workflow(host: host, capture: capture).run(bump: bump, date: "2027/01/01", dryRun: false)

    #expect(plan.version == Version(major: 1, minor: 3, patch: 0))
    #expect(host.releases == [FakeHost.Release(tag: "1.3.0", title: "1.3.0", notes: "- Added a thing.")])
    #expect(try subjects(repository) == finished)
    // The tag did not move, and the changelog keeps the date of the release.
    #expect(try repository.gitRemote("rev-parse", "refs/tags/1.3.0") == tagged)
    #expect(try repository.read("CHANGELOG.md").hasPrefix("# Changelog\n\n## 1.3.1 (Next)\n\n- Your contribution here.\n"))
    #expect(try repository.read("CHANGELOG.md").contains("## 1.3.0 (2026/12/15)"))
    #expect(capture.text.contains("did not finish its release"))
    #expect(capture.text.contains("Released 1.3.0."))
  }

  /// Moves the checkout back to the commit that the release was made from, as a rerun of the same workflow run has it.
  private func checkOutSource(_ repository: TestRepository) throws {
    try repository.gitWork("reset", "--quiet", "--hard", "1.3.0^")
    try repository.gitWork("tag", "--delete", "1.3.0")
  }

  private let notAtTip = ReleaseError("The checkout is not at the tip of origin/master. Push or pull first.")

  @Test(arguments: [nil, Bump.minor, Bump.exact(Version(major: 1, minor: 3, patch: 0))], [false, true])
  func finishesAReleaseFromItsSourceCommit(_ bump: Bump?, laterWork: Bool) throws {
    let host = FakeHost()
    let repository = try unfinished(host: host)
    defer { repository.remove() }
    if laterWork {
      try repository.write("later.txt", "later")
      try repository.commit("Later work")
    }
    try checkOutSource(repository)
    let capture = Capture()

    let plan = try repository.workflow(host: host, capture: capture).run(bump: bump, date: "2027/01/01", dryRun: false)

    #expect(plan.version == Version(major: 1, minor: 3, patch: 0))
    #expect(host.releases == [FakeHost.Release(tag: "1.3.0", title: "1.3.0", notes: "- Added a thing.")])
    #expect(
      try subjects(repository)
        == (laterWork ? "Preparing next development iteration, 1.3.1.\nLater work\nRelease 1.3.0\nInitial commit" : finished))
    #expect(try repository.git.head() == repository.gitRemote("rev-parse", "master"))
    #expect(capture.text.contains("Released 1.3.0."))
  }

  /// A rerun of a finished release must not release what landed since.
  @Test func releasesNothingElseFromTheSourceCommitOfAFinishedRelease() throws {
    let host = FakeHost()
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)
    try addEntry(repository)
    let remote = try repository.gitRemote("rev-parse", "master")
    try checkOutSource(repository)
    let capture = Capture()

    let plan = try repository.workflow(host: host, capture: capture).run(bump: nil, date: date, dryRun: false)

    #expect(plan.version == Version(major: 1, minor: 3, patch: 0))
    #expect(host.releases.map(\.tag) == ["1.3.0"])
    #expect(try repository.gitRemote("rev-parse", "master") == remote)
    #expect(capture.text.contains("nothing of it is left to finish"))
  }

  @Test func changesNothingFromTheSourceCommitInAPreflightOrADryRun() throws {
    let host = FakeHost()
    let repository = try unfinished(host: host)
    defer { repository.remove() }
    try checkOutSource(repository)
    let head = try repository.git.head()
    let remote = try repository.gitRemote("rev-parse", "master")
    let capture = Capture()
    let workflow = try repository.workflow(host: host, capture: capture)

    #expect(try workflow.preflight(bump: nil, date: date).tag == "1.3.0")
    #expect(try workflow.run(bump: nil, date: date, dryRun: true).tag == "1.3.0")

    #expect(try repository.git.head() == head)
    #expect(try repository.gitRemote("rev-parse", "master") == remote)
    #expect(host.releases.isEmpty)
    #expect(capture.text.contains("The GitHub Release 1.3.0 would be created, with the notes of its tag."))
    #expect(capture.text.contains("1.3.1 would be started."))
    #expect(capture.text.contains("Dry run: nothing was changed."))
    #expect(try repository.git.currentBranch() == "master")
  }

  /// A fast-forward would leave a submodule that later work moved or removed as it was.
  @Test(arguments: ["moved", "removed", "ignored"])
  func refusesToFastForwardOverAChangedSubmodule(change: String) throws {
    let host = FakeHost()
    let repository = try TestRepository()
    let library = try TestRepository()
    defer {
      repository.remove()
      library.remove()
    }
    try repository.gitWork("-c", "protocol.file.allow=always", "submodule", "add", "--quiet", library.remote.path, "library")
    try repository.commit("Add a submodule")
    host.failToCreate = true
    #expect(thrownError { try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false) } != nil)
    host.failToCreate = false
    if change == "removed" {
      try repository.gitWork("rm", "--quiet", "library")
    } else {
      try library.write("b.txt", "b")
      try library.commit("Change")
      try repository.git(in: repository.work.appendingPathComponent("library"), "pull", "--quiet", "origin", "master")
    }
    try repository.commit("Change the submodule")
    try repository.gitWork("reset", "--quiet", "--hard", "1.3.0^")
    try repository.gitWork("submodule", "update", "--quiet")
    try repository.gitWork("tag", "--delete", "1.3.0")
    // Git then leaves the submodule out of a diff, unless told otherwise.
    if change == "ignored" { try repository.gitWork("config", "diff.ignoreSubmodules", "all") }
    let head = try repository.git.head()

    let message =
      "This commit was already released as 1.3.0, but a submodule changed on master since. "
      + "If the release lacks anything, check out master and run spr release 1.3.0."
    #expect(thrownError { try repository.workflow(host: host).plan(bump: nil, date: date) }?.message == message)
    #expect(try repository.git.head() == head)
  }

  @Test func refusesAnotherVersionFromTheSourceCommit() throws {
    let repository = try unfinished(host: FakeHost())
    defer { repository.remove() }
    try checkOutSource(repository)

    let other = Bump.exact(Version(major: 2, minor: 0, patch: 0))
    #expect(throws: notAtTip) { try repository.workflow().plan(bump: other, date: date) }
  }

  /// A release tag on the checked out commit, or before it, does not show that a release was made from it.
  @Test func refusesAStaleCheckoutAfterAnEarlierRelease() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.write("a.txt", "a")
    try repository.commit("Merged since")
    try repository.gitWork("reset", "--quiet", "--hard", "1.2.0")

    #expect(throws: notAtTip) { try repository.workflow().plan(bump: nil, date: date) }
  }

  private func addEntry(_ repository: TestRepository) throws {
    let changelog = try repository.read("CHANGELOG.md")
    try repository.write("CHANGELOG.md", changelog.replacingOccurrences(of: "- Your contribution", with: "- More.\n- Your contribution"))
    try repository.commit("Later work")
  }

  /// A finished release whose GitHub Release is then marked wrongly.
  private func marked(latest: Bool, prerelease: Bool, host: FakeHost) throws -> TestRepository {
    let repository = try TestRepository()
    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)
    try host.updateRelease(tag: "1.3.0", latest: latest, prerelease: prerelease)
    host.updated = []
    return repository
  }

  @Test(arguments: [nil, Bump.exact(Version(major: 1, minor: 3, patch: 0))], [(false, false), (false, true)])
  func correctsTheFlagsOfAnExistingGitHubRelease(_ bump: Bump?, _ flags: (latest: Bool, prerelease: Bool)) throws {
    let host = FakeHost()
    let repository = try marked(latest: flags.latest, prerelease: flags.prerelease, host: host)
    defer { repository.remove() }
    let head = try repository.git.head()
    let capture = Capture()

    try repository.workflow(host: host, capture: capture).run(bump: bump, date: date, dryRun: false)

    #expect(try host.releaseFlags(tag: "1.3.0") == ReleaseFlags(latest: true, prerelease: false))
    #expect(try repository.git.head() == head)
    #expect(capture.text.contains("Corrected the flags of the GitHub Release 1.3.0."))
  }

  /// Someone edited the notes on GitHub after the release or the build.
  @Test(arguments: [nil, "next"])
  func keepsTheEditedNotesOfAnExistingGitHubRelease(_ channel: String?) throws {
    let host = FakeHost()
    let repository = try TestRepository(configuration: #"{ "channels": { "next": {} } }"#)
    defer { repository.remove() }
    let tag = try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false, channel: channel).tag
    let isBuild = channel != nil
    host.removeReleases()
    try host.createRelease(tag: tag, title: tag, notes: "Edited.", latest: isBuild, prerelease: !isBuild)

    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false, channel: channel)

    #expect(host.updated == [tag])
    #expect(host.releases == [FakeHost.Release(tag: tag, title: tag, notes: "Edited.", latest: !isBuild, prerelease: isBuild)])
  }

  @Test func namesTheFlagsItWouldCorrectInADryRun() throws {
    let host = FakeHost()
    let repository = try marked(latest: false, prerelease: true, host: host)
    defer { repository.remove() }
    let capture = Capture()

    try repository.workflow(host: host, capture: capture).run(bump: nil, date: date, dryRun: true)

    #expect(host.updated.isEmpty)
    #expect(capture.text.contains("The flags of the GitHub Release 1.3.0 would be corrected."))
  }

  /// The branch of a rerun need not be the one the release was made from.
  @Test func keepsTheLatestMarkOnARerunFromAMaintenanceBranch() throws {
    let host = FakeHost()
    let repository = try TestRepository(configuration: #"{ "branches": ["master", "1-3-stable"] }"#)
    defer { repository.remove() }
    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)
    try repository.gitWork("switch", "--quiet", "--create", "1-3-stable")
    try repository.gitWork("push", "--quiet", "origin", "1-3-stable")
    host.updated = []

    // Nothing is left to do, so the run plans a new release, which has no entries.
    _ = thrownError { try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false) }

    #expect(host.updated.isEmpty)
    #expect(try host.releaseFlags(tag: "1.3.0") == ReleaseFlags(latest: true, prerelease: false))
  }

  @Test func leavesTheLatestMarkOfAnotherPackage() throws {
    let host = FakeHost()
    let repository = try marked(latest: false, prerelease: false, host: host)
    defer { repository.remove() }
    try host.createRelease(tag: "other-2.0.0", title: "other", notes: "", latest: true, prerelease: false)

    _ = thrownError { try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false) }

    #expect(host.updated.isEmpty)
    #expect(try host.latestReleaseTag() == "other-2.0.0")
  }

  @Test func keepsTheLatestMarkWhenTheNewerReleaseIsWithdrawn() throws {
    let host = FakeHost()
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)
    try addEntry(repository)
    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)
    try host.updateRelease(tag: "1.3.1", latest: false, prerelease: true)
    try host.updateRelease(tag: "1.3.0", latest: true, prerelease: false)
    host.updated = []

    _ = thrownError {
      try repository.workflow(host: host).run(bump: .exact(Version(major: 1, minor: 3, patch: 0)), date: date, dryRun: false)
    }

    #expect(host.updated.isEmpty)
    #expect(try host.releaseFlags(tag: "1.3.0") == ReleaseFlags(latest: true, prerelease: false))
  }

  @Test func givesTheLatestMarkBackToTheNewestRelease() throws {
    let host = FakeHost()
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)
    try addEntry(repository)
    try repository.workflow(host: host).run(bump: .minor, date: date, dryRun: false)
    try host.updateRelease(tag: "1.3.0", latest: true, prerelease: false)

    try repository.workflow(host: host).run(bump: .exact(Version("1.3.0")!), date: date, dryRun: false)

    #expect(host.releases.filter(\.latest).map(\.tag) == ["1.4.0"])
  }

  @Test func doesNotLetWrongFlagsTakeOverAnotherRelease() throws {
    let host = FakeHost()
    let repository = try marked(latest: false, prerelease: false, host: host)
    defer { repository.remove() }
    try addEntry(repository)

    let plan = try repository.workflow(host: host).run(bump: .minor, date: date, dryRun: true)

    #expect(plan.unfinished == nil)
    #expect(host.updated.isEmpty)
  }

  /// A release on the default branch is compared with its own history, so a higher release of another branch does not stop it,
  /// and stays the latest.
  @Test func releasesBelowAReleaseOfAnotherBranch() throws {
    let host = FakeHost()
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.gitWork("switch", "--quiet", "--create", "2-x")
    try repository.write("two.txt", "2\n")
    try repository.commit("Work on 2.0", push: false)
    try repository.gitWork("tag", "2.0.0")
    try repository.gitWork("push", "--quiet", "origin", "2.0.0")
    try repository.gitWork("switch", "--quiet", "master")

    let plan = try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)

    #expect(plan.version == Version(major: 1, minor: 3, patch: 0))
    #expect(host.releases.map(\.latest) == [false])
  }

  @Test func refusesAShallowCloneWithoutItsHistory() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.write("other.txt", "later\n")
    try repository.commit("Later work")
    let shallow = repository.directory.appendingPathComponent("shallow")
    try repository.gitWork("clone", "--quiet", "--depth=1", "file://\(repository.remote.path)", shallow.path)
    let workflow = ReleaseWorkflow(
      root: shallow, configuration: try Configuration.load(from: shallow), runner: ProcessRunner(), host: FakeHost())

    let error = thrownError { try workflow.plan(bump: nil, date: date) }

    #expect(
      error?.message
        == "The version is compared with the releases in the history of the branch, so fetch all of it, not a shallow clone.")
  }

  /// The package command sees the time of the source commit, also when a rerun builds from the tag.
  @Test func buildsWithTheTimeOfTheSourceCommit() throws {
    let host = FakeHost()
    let repository = try TestRepository(
      configuration:
        #"{ "assets": ["out/*"], "validation": [["sh", "-c", "echo $SOURCE_DATE_EPOCH >> .epochs"]], "package-command": ["sh", "-c", "mkdir -p out && echo $SOURCE_DATE_EPOCH > out/asset && echo $SOURCE_DATE_EPOCH >> .epochs"], "artifact-check-command": ["sh", "-c", "echo $SOURCE_DATE_EPOCH >> .epochs"] }"#
    )
    defer { repository.remove() }
    try repository.write(".gitignore", "out/\n.epochs\n")
    try repository.gitWork("add", ".gitignore")
    try ProcessRunner().output(
      "git", ["commit", "--quiet", "--message", "Ignore the output"], in: repository.work,
      environment: ["GIT_COMMITTER_DATE": "2020-01-01T00:00:00Z"])
    try repository.gitWork("push", "--quiet", "origin", "master")
    host.failToCreate = true
    _ = thrownError { try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false) }
    host.failToCreate = false

    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)

    // Validation, the package command and the artifact check of the release, then the last two of the rerun.
    #expect(try repository.read(".epochs") == String(repeating: "1577836800\n", count: 5))
  }

  @Test func changesNothingInADryRun() throws {
    let host = FakeHost()
    let repository = try unfinished(host: host)
    defer { repository.remove() }
    let head = try repository.git.head()
    let capture = Capture()

    try repository.workflow(host: host, capture: capture).run(bump: nil, date: date, dryRun: true)

    #expect(host.releases.isEmpty)
    #expect(try repository.git.head() == head)
    #expect(try repository.git.isClean())
    #expect(capture.text.contains("The GitHub Release 1.3.0 would be created, with the notes of its tag."))
    #expect(capture.text.contains("1.3.1 would be started."))
    #expect(capture.text.contains("Dry run: nothing was changed."))
  }

  @Test func refusesAnotherVersionUntilTheReleaseIsFinished() throws {
    let host = FakeHost()
    let repository = try unfinished(host: host)
    defer { repository.remove() }

    let error = thrownError { try repository.workflow(host: host).run(bump: .exact(Version("2.0.0")!), date: date, dryRun: false) }

    #expect(error?.message == "1.3.0 is tagged, but its release is not finished. Run spr release 1.3.0 to finish it first.")
    #expect(host.releases.isEmpty)
  }

  @Test func finishesAnExactVersionAfterLaterCommits() throws {
    let host = FakeHost()
    let repository = try unfinished(host: host)
    defer { repository.remove() }
    try repository.write("other.txt", "later\n")
    try repository.commit("Later work")

    try repository.workflow(host: host).run(bump: .exact(Version("1.3.0")!), date: date, dryRun: false)

    #expect(host.releases.map(\.tag) == ["1.3.0"])
    #expect(try subjects(repository).hasPrefix("Preparing next development iteration, 1.3.1.\nLater work\nRelease 1.3.0\n"))
  }

  @Test func startsTheNextVersionAfterCommitsThatArrivedDuringTheRelease() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let host = FakeHost()
    let runner = SelectiveRunner(failing: { $0.starts(with: ["git", "push", "--quiet"]) })
    #expect(throws: ReleaseError.self) { try repository.workflow(host: host, runner: runner).run(bump: nil, date: date, dryRun: false) }
    try repository.write("other.txt", "merged\n")
    try repository.commit("Merged during the release")

    try repository.workflow(host: host).run(bump: .exact(Version("1.3.0")!), date: date, dryRun: false)

    #expect(try subjects(repository).hasPrefix("Preparing next development iteration, 1.3.1.\nMerged during the release\n"))
    #expect(try repository.read("CHANGELOG.md").contains("## 1.3.1 (Next)"))
  }

  @Test func keepsAnOlderVersionFromBecomingTheLatest() throws {
    let host = FakeHost()
    let repository = try unfinished(host: host)
    defer { repository.remove() }
    try repository.write("other.txt", "later\n")
    try repository.commit("Later work")
    try repository.git.run(["tag", "2.0.0"])
    try repository.git.run(["push", "--quiet", "origin", "refs/tags/2.0.0"])

    try repository.workflow(host: host).run(bump: .exact(Version("1.3.0")!), date: date, dryRun: false)

    #expect(host.releases.map(\.latest) == [false])
  }

  @Test func createsAMissingGitHubReleaseAfterTheNextVersionStarted() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let host = FakeHost()
    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)
    host.removeReleases()

    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)

    #expect(host.releases.map(\.tag) == ["1.3.0"])
    #expect(try subjects(repository) == finished)
  }

  @Test func leavesAFinishedReleaseAlone() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let host = FakeHost()
    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)

    let error = thrownError { try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false) }

    #expect(error?.message == "The next section of CHANGELOG.md has no entries.")
    #expect(host.releases.count == 1)
  }

  @Test func startsTheNextVersionThatAFailedPushLeftOut() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let host = FakeHost()
    let runner = SelectiveRunner(failing: { $0.starts(with: ["git", "push", "--quiet"]) })
    let error = thrownError { try repository.workflow(host: host, runner: runner).run(bump: nil, date: date, dryRun: false) }
    #expect(error?.message.hasSuffix("so run spr release 1.3.0 to finish the release.") == true)
    // The commit that was not pushed is undone.
    #expect(try repository.git.head() == repository.gitRemote("rev-parse", "master"))

    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)

    #expect(try subjects(repository) == finished)
    #expect(host.releases.count == 1)
  }

  @Test func releasesAgainAfterAPushThatSentNothing() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let runner = SelectiveRunner(failing: { $0.starts(with: ["git", "push"]) && !$0.contains("--dry-run") })
    #expect(throws: ReleaseError.self) { try repository.workflow(runner: runner).run(bump: nil, date: date, dryRun: false) }
    #expect(try !repository.git.localTagExists("1.3.0"))
    #expect(try repository.git.head() == repository.gitRemote("rev-parse", "master"))

    try repository.workflow().run(bump: nil, date: date, dryRun: false)

    #expect(try subjects(repository) == finished)
  }

  @Test func attachesTheAssetsThatAreMissing() throws {
    let repository = try TestRepository(
      files: [".gitignore": ".build/\n"],
      configuration: #"""
        { "package-command": ["sh", "-c", "mkdir -p .build && echo {release-version} > .build/a.zip"],
          "artifact-check-command": ["true"], "assets": [".build/*.zip"] }
        """#)
    defer { repository.remove() }
    let host = FakeHost()
    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)
    let name = try #require(host.assets["1.3.0"]?.keys.first { $0.hasSuffix(".assets.json") })
    // As a release that stopped before the inventory, its last upload, and after the next development commit.
    host.assets["1.3.0"]?[name] = nil
    let head = try repository.git.head()

    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)

    #expect(host.assets["1.3.0"]?.keys.sorted() == ["a.zip", name].sorted())
    #expect(host.uploads.filter { $0 == "a.zip" }.count == 1)
    #expect(try repository.git.currentBranch() == "master")
    #expect(try repository.git.head() == head)
  }
}
