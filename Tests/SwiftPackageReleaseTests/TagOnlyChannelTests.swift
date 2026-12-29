import Foundation
import Testing

@testable import SwiftPackageRelease

/// Channel builds with `branch-updates` set to `none`, which can take their version from the releases.
@Suite struct TagOnlyChannelTests {
  let date = "2026/12/15"

  private func fixture(
    _ headings: String..., settings: String = "", tags: [String] = ["1.2.0"]
  ) throws -> TestRepository {
    let sections = headings.map { "## \($0)\n\n- Entry of \($0).\n" }.joined(separator: "\n")
    let repository = try TestRepository(
      changelog: "# Changelog\n\n" + sections, files: ["README.md": "Use `version: \"0.0.0\"`.\n"],
      configuration: #"{"branch-updates": "none", "channels": {"next": {}}\#(settings)}"#, tags: tags)
    try work(on: repository)
    return repository
  }

  private let versionReference = #", "version-references": [{"file": "README.md", "pattern": "version: \"([^\"]+)\""}]"#

  @discardableResult
  private func work(on repository: TestRepository, _ text: String = "// Work.\n") throws -> String {
    try repository.write("Sources.swift", text)
    try repository.commit("Work")
    return try repository.git.head()
  }

  private func tag(_ repository: TestRepository, _ name: String, at commit: String = "HEAD") throws {
    try repository.gitWork("tag", name, commit)
    try repository.gitWork("push", "--quiet", "origin", name)
  }

  @discardableResult
  private func build(_ repository: TestRepository, dryRun: Bool = false, host: FakeHost = FakeHost()) throws -> ReleasePlan {
    try repository.workflow(host: host).run(bump: nil, date: date, dryRun: dryRun, channel: "next")
  }

  private func plan(_ repository: TestRepository) throws -> ReleasePlan {
    try repository.workflow().plan(bump: nil, date: date, channel: "next")
  }

  // MARK: Reruns

  @Test func buildsMissingAssetsAgainWithTheTimeOfTheSource() throws {
    let command = #""package-command": ["sh", "-c", "echo $SOURCE_DATE_EPOCH > time.txt"], "artifact-check-command": ["true"]"#
    let repository = try fixture("Next", settings: versionReference + #", "assets": ["time.txt"], \#(command)"#)
    defer { repository.remove() }
    try repository.write(".gitignore", "time.txt\n")
    try repository.gitWork("add", ".gitignore")
    try repository.gitWork("-c", "core.hooksPath=/dev/null", "commit", "--quiet", "--date=2026-01-01T00:00:00Z", "-m", "Ignore the asset")
    // The commit of the build is made now, so the source needs an earlier committer time.
    try repository.gitWork("rebase", "--quiet", "--committer-date-is-author-date", "--force-rebase", "HEAD^")
    try repository.gitWork("push", "--quiet", "origin", "master")
    let time = try repository.gitWork("log", "-1", "--format=%ct").trimmingCharacters(in: .whitespacesAndNewlines)
    let failing = FakeHost()
    failing.failToCreate = true
    #expect(thrownError { try build(repository, host: failing) } != nil)
    let host = FakeHost()

    let plan = try build(repository, host: host)

    #expect(plan.earlierBuild != nil)
    #expect(host.assets["1.2.1-next.1"]?["time.txt"] == SHA256.hex(Data((time + "\n").utf8)))
  }

  // MARK: The Version

  @Test(arguments: [
    // A higher version on the branch wins, with or without a date.
    ("1.4.0 (Next)", "1.4.0-next.1"),
    ("1.4.0 (2026/12/15)", "1.4.0-next.1"),
    // Anything else gives the next patch after the last stable release.
    ("1.2.0 (Next)", "1.2.1-next.1"),
    ("0.0.0 (Next)", "1.2.1-next.1"),
    ("Next", "1.2.1-next.1"),
    ("1.2.0 (2026/01/01)", "1.2.1-next.1"),
    ("[Unreleased]", "1.2.1-next.1"),
    ("[1.4.0] - 2026-12-15", "1.4.0-next.1"),
  ])
  func choosesTheHigherVersion(_ heading: String, _ version: String) throws {
    let repository = try fixture(heading)
    defer { repository.remove() }
    #expect(try plan(repository).version.description == version)
  }

  @Test(arguments: [["1.2.0"], []])
  func aSectionWithADateWinsOverAPlaceholder(tags: [String]) throws {
    let repository = try fixture("0.0.0 (Next)", "1.4.0 (2026/12/15)", tags: tags)
    defer { repository.remove() }
    let plan = try plan(repository)
    #expect(plan.version.description == "1.4.0-next.1")
    #expect(plan.notes == "- Entry of 1.4.0 (2026/12/15).")
  }

  @Test func reportsAChangelogItCannotRead() throws {
    let repository = try fixture("2.0.0 (Next)", "[1.2.0] - 2026-01-01")
    defer { repository.remove() }
    #expect(thrownError { _ = try plan(repository) }?.message.hasPrefix("The changelog mixes") == true)
  }

  @Test func usesThePlaceholderBeforeTheFirstRelease() throws {
    let repository = try fixture("0.0.0 (Next)", tags: [])
    defer { repository.remove() }
    #expect(try plan(repository).version.description == "0.0.0-next.1")
  }

  @Test func needsAVersionBeforeTheFirstRelease() throws {
    let repository = try fixture("Next", tags: [])
    defer { repository.remove() }
    #expect(thrownError { _ = try plan(repository) }?.message.hasPrefix("There is no release yet, so name the version") == true)
  }

  @Test func takesTheNotesOfTheSectionThatNamesTheVersion() throws {
    let repository = try fixture("1.4.0 (2026/12/15)", "1.2.0 (2026/01/01)")
    defer { repository.remove() }
    #expect(try plan(repository).notes == "- Entry of 1.4.0 (2026/12/15).")
  }

  @Test func doesNotRepeatTheNotesOfTheLastRelease() throws {
    let repository = try fixture("1.2.0 (2026/01/01)")
    defer { repository.remove() }
    #expect(try plan(repository).notes == "No changes in CHANGELOG.md since 1.2.0.")
  }

  @Test func doesNotRepeatTheNotesOfAPrerelease() throws {
    let repository = try fixture("1.3.0-rc.1 (2026/12/10)")
    defer { repository.remove() }
    try tag(repository, "1.3.0-rc.1")
    try work(on: repository, "// More.\n")
    let plan = try plan(repository)
    #expect(plan.version.description == "1.3.0-next.1")
    #expect(plan.notes == "No changes in CHANGELOG.md since 1.3.0-rc.1.")
  }

  @Test func onlyStableReleasesOfTheBranchCount() throws {
    let repository = try fixture("1.2.0 (2026/01/01)")
    defer { repository.remove() }
    try tag(repository, "1.5.0-rc.1")
    // Another line of releases, whose history the branch does not have.
    try repository.gitWork("switch", "--quiet", "-c", "other")
    try repository.write("Sources.swift", "// Other.\n")
    try repository.gitWork("commit", "--quiet", "-am", "Other")
    try tag(repository, "2.0.0")
    try repository.gitWork("switch", "--quiet", "master")
    #expect(try plan(repository).version.description == "1.2.1-next.1")
  }

  @Test func followsATagOnlyRelease() throws {
    let repository = try fixture("1.3.0 (2026/12/10)", settings: versionReference)
    defer { repository.remove() }
    try repository.workflow(host: FakeHost()).run(bump: .exact(#require(Version("1.3.0"))), date: date, dryRun: false)
    try work(on: repository, "// More.\n")
    #expect(try build(repository).tag == "1.3.1-next.1")
    #expect(try repository.gitRemote("show", "1.3.1-next.1:README.md") == "Use `version: \"1.3.1-next.1\"`.")
    try work(on: repository, "// Even more.\n")
    #expect(try build(repository).tag == "1.3.1-next.2")
  }

  /// The error for a commit that is older than the last release.
  private func older(than tag: String) -> String {
    "The latest release, \(tag), is not in the history of this commit, which is older. Builds follow releases, so build a newer commit."
  }

  @Test(arguments: ["", "version-references", #", "tag-updates": "none""#])
  func refusesACommitOlderThanTheLastRelease(_ setting: String) throws {
    let repository = try fixture("0.0.0 (Next)", settings: setting == "version-references" ? versionReference : setting)
    defer { repository.remove() }
    let source = try repository.git.head()
    let changelog = try repository.read("CHANGELOG.md")
    try repository.write("CHANGELOG.md", changelog + "\n## 1.4.0 (2026/12/15)\n\n- Added a thing.\n")
    try repository.commit("Date the section", push: true)
    let released = try repository.git.head()
    let host = FakeHost()
    try repository.workflow(host: host).run(bump: .exact(#require(Version("1.4.0"))), date: date, dryRun: false)

    // The builds of the commit that was released lead to the next release, also after the branch moved on.
    try work(on: repository, "// Newer.\n")
    try repository.gitWork("reset", "--quiet", "--hard", released)
    #expect(try build(repository, host: host).tag == "1.4.1-next.1")

    // CI can finish for the commit before it only now. Its build would have a higher version without the code of the release.
    try repository.gitWork("reset", "--quiet", "--hard", source)
    #expect(thrownError { try build(repository, host: host) }?.message == older(than: "1.4.0"))
    #expect(try repository.gitRemote("tag", "--list") == "1.2.0\n1.4.0\n1.4.1-next.1")
    #expect(host.releases.map(\.tag) == ["1.4.0", "1.4.1-next.1"])
  }

  @Test func refusesAnOlderCommitThatNamesAHigherVersion() throws {
    let repository = try fixture("2.0.0 (Next)")
    defer { repository.remove() }
    let source = try repository.git.head()
    let host = FakeHost()
    let first = try build(repository, host: host)
    let released = try work(on: repository, "// Newer.\n")
    try tag(repository, "1.3.0")

    // The commit that was released has the release.
    #expect(try plan(repository).tag == "2.0.0-next.2")

    // The commit before it does not, so it only finishes the build that it has.
    try repository.gitWork("reset", "--quiet", "--hard", source)
    #expect(try build(repository, host: host).tag == first.tag)
    try repository.gitWork("push", "--quiet", "origin", "--delete", first.tag)
    try repository.gitWork("tag", "--delete", first.tag)
    #expect(thrownError { try build(repository, host: host) }?.message == older(than: "1.3.0"))
    try repository.gitWork("reset", "--quiet", "--hard", released)
    #expect(try plan(repository).tag == "2.0.0-next.1")
  }

  @Test(arguments: [
    ("", ", or name one in the changelog heading"), (#", "workflow": "semantic""#, ""),
  ])
  func refusesAVersionThatAnotherBranchReleased(_ settings: String, _ advice: String) throws {
    let repository = try fixture("0.0.0 (Next)", settings: settings)
    defer { repository.remove() }
    try repository.gitWork("switch", "--quiet", "-c", "1-2-stable")
    try repository.write("Sources.swift", "// Fix.\n")
    try repository.gitWork("commit", "--quiet", "-am", "Fix")
    try tag(repository, "1.2.1")
    try repository.gitWork("switch", "--quiet", "master")
    #expect(
      thrownError { _ = try plan(repository) }?.message
        == "The next release, 1.2.1, is already released from another branch. Release a higher version from master\(advice)."
    )
  }

  @Test func aSemanticBuildFollowsTheReleasesOfTheBranch() throws {
    let repository = try fixture("Next", settings: #", "workflow": "semantic""#)
    defer { repository.remove() }
    let source = try repository.git.head()
    try repository.write("Sources.swift", "// Feature.\n")
    try repository.commit("feat: Add a thing")
    #expect(try plan(repository).version.description == "1.3.0-next.1")
    try tag(repository, "1.3.0")
    #expect(try plan(repository).version.description == "1.3.1-next.1")
    try repository.gitWork("reset", "--quiet", "--hard", source)
    #expect(thrownError { _ = try plan(repository) }?.message == older(than: "1.3.0"))
  }

  // MARK: Exact Versions

  private func exact(_ version: String) throws -> Bump { .exact(try #require(Version(version))) }

  /// An earlier job chose the build, and a stable release was published before the build ran.
  @Test(arguments: [
    ("0.0.0 (Next)", "", "1.2.1-next.1", ["1.2.1"], "- Entry of 0.0.0 (Next)."),
    ("0.0.0 (Next)", "", "1.2.1-next.1", ["1.2.1", "1.2.2"], "- Entry of 0.0.0 (Next)."),
    ("1.4.0 (2026/12/15)", "", "1.4.0-next.1", ["1.4.0"], "- Entry of 1.4.0 (2026/12/15)."),
    ("Next", #", "workflow": "semantic""#, "1.3.0-next.1", ["1.3.0"], "### Features\n\n- Add a thing"),
  ])
  func buildsTheVersionThatWasChosenBeforeARelease(
    _ heading: String, _ settings: String, _ version: String, _ releases: [String], _ notes: String
  ) throws {
    let repository = try fixture(heading, settings: settings)
    defer { repository.remove() }
    try repository.write("Sources.swift", "// Feature.\n")
    try repository.commit("feat: Add a thing")
    let source = try repository.git.head()
    #expect(try plan(repository).version.description == version)
    try work(on: repository, "// Newer.\n")
    for release in releases { try tag(repository, release) }
    try repository.gitWork("reset", "--quiet", "--hard", source)

    let host = FakeHost()
    let build = try repository.workflow(host: host).run(bump: exact(version), date: date, dryRun: false)

    #expect(build.tag == version)
    #expect(build.channel == "next")
    #expect(build.notes.hasPrefix(notes), "\(build.notes)")
    #expect(host.releases.map(\.tag) == [version])
    #expect(try repository.workflow(host: host).plan(bump: exact(version), date: date).earlierBuild == source)
  }

  @Test func refusesAChosenVersionWithoutTheCodeOfALowerRelease() throws {
    let repository = try fixture("2.0.0 (Next)")
    defer { repository.remove() }
    let source = try repository.git.head()
    try work(on: repository, "// Newer.\n")
    try tag(repository, "1.3.0")
    try tag(repository, "2.0.0")
    try repository.gitWork("reset", "--quiet", "--hard", source)
    #expect(
      thrownError { _ = try repository.workflow().plan(bump: exact("2.0.0-next.1"), date: date) }?.message == older(than: "1.3.0"))
  }

  @Test func refusesAChosenVersionThatAnotherBranchReleased() throws {
    let repository = try fixture("0.0.0 (Next)")
    defer { repository.remove() }
    try repository.gitWork("switch", "--quiet", "-c", "1-2-stable")
    try repository.write("Sources.swift", "// Fix.\n")
    try repository.gitWork("commit", "--quiet", "-am", "Fix")
    try tag(repository, "1.2.1")
    try repository.gitWork("switch", "--quiet", "master")
    #expect(
      thrownError { _ = try repository.workflow().plan(bump: exact("1.2.1-next.1"), date: date) }?.message.hasPrefix(
        "The next release, 1.2.1, is already released from another branch.") == true)
  }

  @Test(arguments: ["1.4.1-next.2", "1.4.0-next.1", "1.3.0-next.1", "2.0.0-next.1"])
  func refusesAVersionThatWasNeverNext(_ version: String) throws {
    let repository = try fixture("1.2.0 (2026/01/01)", tags: ["1.2.0", "1.4.0"])
    defer { repository.remove() }
    #expect(
      thrownError { _ = try repository.workflow().plan(bump: exact(version), date: date) }?.message
        == "The build of this commit on the next channel is 1.4.1-next.1, not \(version). Another build or release may have been published since \(version) was chosen."
    )
  }

  // MARK: Reruns

  @Test(arguments: [false, true])
  func aRerunKeepsItsVersionAfterANewerRelease(referencing: Bool) throws {
    let repository = try fixture("0.0.0 (Next)", settings: referencing ? versionReference : "")
    defer { repository.remove() }
    let source = try repository.git.head()
    let host = FakeHost()
    let first = try build(repository, host: host)
    #expect(first.tag == "1.2.1-next.1")
    try work(on: repository, "// Newer.\n")
    try tag(repository, "1.2.1")
    #expect(try plan(repository).tag == "1.2.2-next.1")
    try repository.gitWork("reset", "--quiet", "--hard", source)

    // Another runner has neither the tag nor the commit of the build.
    try repository.gitWork("tag", "--delete", first.tag)
    let again = try build(repository, host: host)

    #expect(again.tag == first.tag)
    #expect(again.earlierBuild != nil)
    #expect(try repository.gitRemote("tag", "--list", "*-next.*") == first.tag)
    #expect(host.releases.map(\.tag) == [first.tag])
  }
}
