import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct PrereleaseTests {
  let date = "2026/12/15"

  static func changelog(_ heading: String) -> String {
    """
    # Changelog

    ## \(heading) (Next)

    - Added a thing.
    - Your contribution here.

    ## 1.2.0 (2026/01/01)

    - Old thing.

    """
  }

  private func repository(heading: String = "1.3.0-rc.1", tags: [String] = ["1.2.0"], configuration: String? = nil) throws
    -> TestRepository
  {
    try TestRepository(
      changelog: Self.changelog(heading), files: ReleaseWorkflowTests.files,
      configuration: configuration ?? ReleaseWorkflowTests.configuration, tags: tags)
  }

  @Test func releasesAPrereleaseFromTheChangelogHeading() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    let capture = Capture()
    let plan = try repository.workflow(host: host, capture: capture).run(bump: nil, date: date, dryRun: false)

    #expect(plan.version.description == "1.3.0-rc.1")
    #expect(plan.next.description == "1.3.0-rc.2")
    #expect(plan.tag == "1.3.0-rc.1")
    #expect(try repository.gitRemote("rev-list", "-n", "1", "1.3.0-rc.1") == repository.gitRemote("rev-parse", "master~1"))
    #expect(
      try repository.gitRemote("log", "--format=%s", "-2", "master")
        == "Preparing next development iteration, 1.3.0-rc.2.\nRelease 1.3.0-rc.1")
    // The prerelease has its own heading, and the next section continues after it.
    #expect(
      try repository.read("CHANGELOG.md").hasPrefix(
        "# Changelog\n\n## 1.3.0-rc.2 (Next)\n\n- Your contribution here.\n\n## 1.3.0-rc.1 (2026/12/15)\n\n- Added a thing.\n"))
    #expect(try repository.gitRemote("show", "1.3.0-rc.1:X.podspec") == "s.version = \"1.3.0-rc.1\"")
    #expect(try repository.read("X.podspec") == "s.version = \"1.3.0-rc.2\"\n")
    // Release references point at the latest release, which a prerelease is not.
    #expect(try repository.read("README.md").contains("from: \"1.2.0\""))
    // A prerelease is marked as one and never becomes the latest release.
    #expect(
      host.releases == [
        FakeHost.Release(tag: "1.3.0-rc.1", title: "1.3.0-rc.1", notes: "- Added a thing.", latest: false, prerelease: true)
      ])
    #expect(capture.text.contains("1.3.0-rc.1 is a prerelease, so its GitHub Release is marked as one, and not as the latest release."))
  }

  @Test func releasesTheFinalVersionAfterAPrerelease() throws {
    let repository = try repository(heading: "1.3.0", tags: ["1.2.0", "1.3.0-rc.1"])
    defer { repository.remove() }
    let host = FakeHost()
    let capture = Capture()
    let plan = try repository.workflow(host: host, capture: capture).run(bump: nil, date: date, dryRun: false)
    #expect(plan.latest?.description == "1.3.0-rc.1")
    #expect(plan.version.description == "1.3.0")
    #expect(plan.next.description == "1.3.1")
    #expect(host.releases == [FakeHost.Release(tag: "1.3.0", title: "1.3.0", notes: "- Added a thing.")])
    #expect(!capture.text.contains("is a prerelease"))
  }

  @Test func releasesTheNextPrerelease() throws {
    let repository = try repository(heading: "1.3.0-rc.2", tags: ["1.2.0", "1.3.0-rc.1"])
    defer { repository.remove() }
    let plan = try repository.workflow().plan(bump: nil, date: date)
    #expect(plan.version.description == "1.3.0-rc.2")
  }

  @Test func takesAPrereleaseArgument() throws {
    let repository = try repository(heading: "1.3.0")
    defer { repository.remove() }
    let plan = try repository.workflow().plan(bump: Bump(argument: "1.3.0-beta.1"), date: date)
    #expect(plan.version.description == "1.3.0-beta.1")
    #expect(plan.next.description == "1.3.0-beta.2")
  }

  @Test func requiresAPrereleaseGreaterThanTheLatest() throws {
    let repository = try repository(heading: "1.3.0-rc.1", tags: ["1.2.0", "1.3.0-rc.2"])
    defer { repository.remove() }
    #expect(
      thrownError { _ = try repository.workflow().plan(bump: nil, date: date) }?.message
        == "Version 1.3.0-rc.1 must be greater than the latest release, 1.3.0-rc.2.")
  }

  @Test(arguments: [(Bump.minor, "1.3.0"), (Bump.major, "2.0.0")])
  func bumpsTheLatestFinalRelease(_ bump: Bump, _ expected: String) throws {
    let repository = try repository(tags: ["1.2.0", "1.3.0-rc.1"])
    defer { repository.remove() }
    let plan = try repository.workflow().plan(bump: bump, date: date)
    #expect(plan.latest?.description == "1.3.0-rc.1")
    #expect(plan.version.description == expected)
  }

  @Test func refusesABumpBelowAPrerelease() throws {
    let repository = try repository(tags: ["1.2.0", "1.3.0-rc.1"])
    defer { repository.remove() }
    #expect(
      thrownError { _ = try repository.workflow().plan(bump: .patch, date: date) }?.message
        == "Version 1.2.1 must be greater than the latest release, 1.3.0-rc.1.")
  }

  @Test func refusesABumpWithOnlyPrereleases() throws {
    let repository = try repository(tags: ["1.0.0-rc.1"])
    defer { repository.remove() }
    #expect(
      thrownError { _ = try repository.workflow().plan(bump: .minor, date: date) }?.message
        == "There are only prereleases, and major, minor, and patch bump a final release. Give the version, such as 1.0.0.")
  }

  @Test func releasesAPrereleaseFirst() throws {
    let repository = try repository(tags: [])
    defer { repository.remove() }
    let plan = try repository.workflow().plan(bump: nil, date: date)
    #expect(plan.latest == nil)
    #expect(plan.version.description == "1.3.0-rc.1")
  }

  @Test func usesTheTagPrefix() throws {
    let configuration = #"{ "tag-prefix": "v" }"#
    let repository = try repository(tags: ["v1.2.0", "v1.3.0-rc.1"], configuration: configuration)
    defer { repository.remove() }
    try repository.write("CHANGELOG.md", Self.changelog("1.3.0-rc.2"))
    try repository.commit("Next prerelease")
    let host = FakeHost()
    let plan = try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)
    #expect(plan.latest?.description == "1.3.0-rc.1")
    #expect(plan.tag == "v1.3.0-rc.2")
    #expect(host.releases.map(\.prerelease) == [true])
  }

  @Test func releasesAPrereleaseFromAMaintenanceBranch() throws {
    let repository = try repository(configuration: #"{ "branches": ["master", "1-x"] }"#)
    defer { repository.remove() }
    try repository.gitWork("checkout", "--quiet", "-b", "1-x")
    try repository.gitWork("push", "--quiet", "--set-upstream", "origin", "1-x")
    let host = FakeHost()
    let plan = try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)
    #expect(plan.maintenance)
    #expect(host.releases.map { [$0.latest, $0.prerelease] } == [[false, true]])
  }

  @Test func checksTheNextPrereleaseAgainstTheReferences() throws {
    // Captures 1.3.0-beta, but not the next prerelease, 1.3.0-beta.1, which would be written after the push.
    let repository = try repository(
      heading: "1.3.0-beta",
      configuration: #"{ "version-references": [{ "file": "X.podspec", "pattern": "s\\.version = \"([0-9.]+-[a-z]+)" }] }"#)
    defer { repository.remove() }
    try repository.write("X.podspec", "s.version = \"1.3.0-alpha\"\n")
    try repository.commit("Alpha")
    let error = thrownError { _ = try repository.workflow().plan(bump: nil, date: date) }
    #expect(
      error?.message
        == #"The pattern for X.podspec does not capture all of the prerelease version 1.3.0-beta.1: s\.version = "([0-9.]+-[a-z]+)"#)
    #expect(try repository.read("CHANGELOG.md") == Self.changelog("1.3.0-beta"))
  }

  @Test func readsTheLatestVersionWithPrereleases() throws {
    let repository = try repository(tags: ["1.2.0", "1.3.0-rc.1", "1.3.0-beta.2"])
    defer { repository.remove() }
    let workflow = try repository.workflow()
    #expect(try workflow.latestVersion()?.description == "1.3.0-rc.1")
    #expect(try workflow.latestVersion(includingPrereleases: false)?.description == "1.2.0")
  }

  @Test func refusesAReferenceThatCapturesPartOfThePrerelease() throws {
    let repository = try repository(
      configuration: #"{ "version-references": [{ "file": "X.podspec", "pattern": "s\\.version = \"(\\d+\\.\\d+\\.\\d+)" }] }"#)
    defer { repository.remove() }
    let error = thrownError { _ = try repository.workflow().plan(bump: nil, date: date) }
    #expect(error?.message.hasPrefix("The pattern for X.podspec does not capture all of the prerelease version 1.3.0-rc.1:") == true)
    #expect(try repository.read("CHANGELOG.md") == Self.changelog("1.3.0-rc.1"))
  }

  @Test func aDryRunSaysItIsAPrerelease() throws {
    let repository = try repository()
    defer { repository.remove() }
    let capture = Capture()
    try repository.workflow(capture: capture).run(bump: nil, date: date, dryRun: true)
    #expect(capture.text.contains("Releasing 1.3.0-rc.1 as tag 1.3.0-rc.1 from master, after 1.2.0."))
    #expect(capture.text.contains("1.3.0-rc.1 is a prerelease"))
    #expect(try repository.read("CHANGELOG.md") == Self.changelog("1.3.0-rc.1"))
  }

  // MARK: Semantic Workflow

  private func semantic(tags: [String], messages: [String]) throws -> TestRepository {
    let repository = try TestRepository(configuration: #"{ "workflow": "semantic" }"#, tags: tags)
    for (index, message) in messages.enumerated() {
      try repository.write("file\(index).txt", message)
      try repository.commit(message)
    }
    return repository
  }

  @Test func theSemanticWorkflowRefusesAPrerelease() throws {
    let repository = try semantic(tags: ["1.2.0"], messages: ["feat: a"])
    defer { repository.remove() }
    #expect(
      thrownError { _ = try repository.workflow().plan(bump: Bump(argument: "1.3.0-rc.1"), date: date) }?.message
        == "The semantic workflow releases final versions only, so give a version without a prerelease, such as 1.3.0.")
  }

  @Test func theSemanticWorkflowStartsFromTheLatestFinalRelease() throws {
    let repository = try semantic(tags: ["1.2.0"], messages: ["feat: a"])
    defer { repository.remove() }
    try repository.gitWork("tag", "1.3.0-rc.1")
    try repository.gitWork("push", "--quiet", "origin", "1.3.0-rc.1")
    try repository.write("later.txt", "x")
    try repository.commit("fix: b")
    let plan = try repository.workflow().plan(bump: nil, date: date)
    // The feature before the prerelease still counts, so the release is the version the prerelease led to.
    #expect(plan.version.description == "1.3.0")
    #expect(plan.notes.contains("### Features"))
  }
}
