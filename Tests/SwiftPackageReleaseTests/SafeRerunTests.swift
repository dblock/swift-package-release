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
