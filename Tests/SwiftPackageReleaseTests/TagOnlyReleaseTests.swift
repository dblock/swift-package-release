import Foundation
import Testing

@testable import SwiftPackageRelease

/// Releases with `branch-updates` set to `none`, which push only their tag.
@Suite struct TagOnlyReleaseTests {
  let date = "2026/12/15"

  private let changelog = """
    # Changelog

    ## 1.4.0 (Next)

    - Upcoming thing.
    - Your contribution here.

    ## 1.3.1 (2026/12/11)

    - Fixed a thing.

    ## 1.3.0 (2026/12/10)

    - Added a thing.

    ## 1.2.0 (2026/01/01)

    - Old thing.

    """

  private let readme = "Use `from: \"1.2.0\"`.\n"
  private let referencing = #"{"branch-updates": "none", "release-references": [{"file": "README.md", "pattern": "from: \"([^\"]+)\""}]}"#
  private let semantic = #"{"branch-updates": "none", "workflow": "semantic"}"#

  private func fixture(_ configuration: String? = nil, changelog: String? = nil) throws -> TestRepository {
    try TestRepository(
      changelog: changelog ?? self.changelog, files: ["README.md": readme], configuration: configuration ?? referencing)
  }

  private func exact(_ version: String) throws -> Bump { .exact(try #require(Version(version))) }

  @discardableResult
  private func release(
    _ repository: TestRepository, _ version: String?, host: FakeHost = FakeHost(), runner: CommandRunner = ProcessRunner(),
    capture: Capture = Capture(), dryRun: Bool = false
  ) throws -> ReleasePlan {
    try repository.workflow(host: host, runner: runner, capture: capture).run(
      bump: try version.map(exact), date: date, dryRun: dryRun)
  }

  private func remoteTags(_ repository: TestRepository) throws -> String { try repository.gitRemote("tag", "--list") }

  // MARK: The Release

  @Test func pushesOnlyItsTag() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let source = try repository.git.head()
    let host = FakeHost()
    let capture = Capture()

    let plan = try release(repository, "1.3.0", host: host, capture: capture)

    #expect(plan.tag == "1.3.0")
    #expect(host.releases == [FakeHost.Release(tag: "1.3.0", title: "1.3.0", notes: "- Added a thing.")])
    #expect(try repository.gitRemote("rev-parse", "master") == source)
    #expect(try repository.gitRemote("rev-parse", "1.3.0^") == source)
    #expect(try repository.gitRemote("log", "-1", "--format=%B", "1.3.0^{commit}") == "Release 1.3.0\n\nBranch-Updates: none")
    #expect(try repository.gitRemote("diff", "--name-only", "1.3.0^", "1.3.0") == "README.md")
    #expect(try repository.gitRemote("show", "1.3.0:README.md") == "Use `from: \"1.3.0\"`.")
    // The checkout is back on the branch, with its files as they were.
    #expect(try repository.git.currentBranch() == "master")
    #expect(try repository.git.head() == source)
    #expect(try repository.git.changes().isEmpty)
    #expect(try repository.read("README.md") == readme)
    #expect(capture.text.contains("Only the tag is pushed, and master stays as it is."))
    #expect(capture.text.contains("Pushed 1.3.0 to origin, and no branch."))
    #expect(capture.text.contains("Verified the tag and the GitHub Release."))
  }

  @Test func tagsTheSourceCommitWhenNothingChanges() throws {
    let repository = try fixture(#"{"branch-updates": "none"}"#)
    defer { repository.remove() }
    let source = try repository.git.head()

    try release(repository, "1.3.0")

    #expect(try repository.gitRemote("rev-parse", "1.3.0^{commit}") == source)
    #expect(try repository.gitRemote("rev-parse", "master") == source)
  }

  @Test func changesNothingInADryRun() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let source = try repository.git.head()
    let capture = Capture()

    try release(repository, "1.3.0", capture: capture, dryRun: true)

    #expect(try remoteTags(repository) == "1.2.0")
    #expect(try repository.git.head() == source)
    #expect(try repository.git.currentBranch() == "master")
    #expect(try repository.git.changes().isEmpty)
    #expect(capture.text.contains("Only the tag 1.3.0 would be pushed, and no branch."))
  }

  @Test func releasesAnOlderCommitOfAMovedBranch() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let source = try repository.git.head()
    try repository.write("later.txt", "later")
    try repository.commit("Later work")
    let tip = try repository.git.head()
    try repository.gitWork("reset", "--quiet", "--hard", source)

    try release(repository, "1.3.0")

    #expect(try repository.gitRemote("rev-parse", "1.3.0^") == source)
    #expect(try repository.gitRemote("rev-parse", "master") == tip)
  }

  @Test func releasesWhileTheBranchMoves() throws {
    let repository = try fixture(referencing.dropLast() + #", "validation": [["./move.sh"]]}"#)
    defer { repository.remove() }
    let other = try repository.clone()
    try repository.write(
      "move.sh",
      "#!/bin/sh\nset -e\ncd '\(other.path)'\ngit pull --quiet\ngit commit --quiet --allow-empty -m Later\ngit push --quiet origin master\n"
    )
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repository.work.appendingPathComponent("move.sh").path)
    try repository.commit("Add a script")
    let source = try repository.git.head()

    try release(repository, "1.3.0")

    #expect(try repository.gitRemote("rev-parse", "1.3.0^") == source)
    #expect(try repository.gitRemote("log", "-1", "--format=%s", "master") == "Later")
  }

  // MARK: The Version

  @Test func needsAnExactVersion() throws {
    let repository = try fixture()
    defer { repository.remove() }
    #expect(
      thrownError { try release(repository, nil) }
        == ReleaseError("A tag-only release needs the exact version to release, such as 1.2.3, since it changes no branch."))
    for bump in [Bump.major, .minor, .patch] {
      #expect(
        thrownError { try repository.workflow().run(bump: bump, date: date, dryRun: false) }
          == ReleaseError(
            "A tag-only release cannot take \(bump), since another run would release another version. Give the exact version, such as 1.2.3."
          ))
    }
    #expect(try remoteTags(repository) == "1.2.0")
  }

  @Test func needsADatedSection() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let source = try repository.git.head()
    for version in ["1.4.0", "1.5.0"] {
      #expect(
        thrownError { try release(repository, version) }
          == ReleaseError(
            "CHANGELOG.md has no section with the version \(version) and a date. A tag-only release does not change the branch, so add the section first."
          ))
    }
    #expect(try repository.git.head() == source)
    #expect(try repository.git.changes().isEmpty)
    #expect(try remoteTags(repository) == "1.2.0")
  }

  @Test func releasesSeveralVersionsFromOneCommit() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let source = try repository.git.head()
    let host = FakeHost()

    try release(repository, "1.3.0", host: host)
    try release(repository, "1.3.1", host: host)

    #expect(try repository.gitRemote("rev-parse", "1.3.0^") == source)
    #expect(try repository.gitRemote("rev-parse", "1.3.1^") == source)
    #expect(host.releases.map(\.notes) == ["- Added a thing.", "- Fixed a thing."])
  }

  @Test(arguments: ["none", "push"])
  func mustBeHigherThanAReleaseOfALaterCommit(_ setting: String) throws {
    let repository = try fixture()
    defer { repository.remove() }
    let source = try repository.git.head()
    try repository.write("later.txt", "later")
    try repository.commit("Later work")
    try release(repository, "1.3.1")
    // Neither release is in the checkout, so only the remote names the tag.
    try repository.gitWork("tag", "--delete", "1.3.1")
    if setting == "none" { try repository.gitWork("reset", "--quiet", "--hard", source) }
    var configuration = try Configuration.load(from: repository.work)
    configuration.branchUpdates = setting == "none" ? .none : .push

    let error = thrownError {
      try repository.workflow(configuration: configuration).run(bump: try exact("1.3.0"), date: date, dryRun: false)
    }

    #expect(error == ReleaseError("Version 1.3.0 must be greater than the latest release, 1.3.1."))
    #expect(try remoteTags(repository) == "1.2.0\n1.3.1")
  }

  @Test func ignoresAReleaseOfAnotherBranch() throws {
    let repository = try fixture()
    defer { repository.remove() }
    try repository.gitWork("switch", "--quiet", "--create", "2.x")
    try repository.gitWork("commit", "--quiet", "--allow-empty", "-m", "Release 2.0.0\n\nBranch-Updates: none")
    try repository.gitWork("commit", "--quiet", "--allow-empty", "-m", "Release 2.0.1\n\nBranch-Updates: none")
    try repository.gitWork("tag", "2.0.1")
    try repository.gitWork("push", "--quiet", "origin", "2.0.1")
    try repository.gitWork("switch", "--quiet", "master")

    try release(repository, "1.3.0")

    #expect(try remoteTags(repository) == "1.2.0\n1.3.0\n2.0.1")
  }

  // MARK: Reruns

  @Test func finishesItsReleaseAfterTheBranchMoved() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let source = try repository.git.head()
    let host = FakeHost()
    host.failToCreate = true
    #expect(thrownError { try release(repository, "1.3.0", host: host) }?.message.contains("The tag 1.3.0 is pushed") == true)
    host.failToCreate = false
    #expect(try repository.git.head() == source)
    let tagged = try repository.gitRemote("rev-parse", "1.3.0")
    try repository.write("later.txt", "later")
    try repository.commit("Later work")
    let tip = try repository.git.head()
    try repository.gitWork("reset", "--quiet", "--hard", source)
    try repository.gitWork("tag", "--delete", "1.3.0")

    try release(repository, "1.3.0", host: host)

    #expect(host.releases.map(\.tag) == ["1.3.0"])
    #expect(try repository.gitRemote("rev-parse", "1.3.0") == tagged)
    #expect(try repository.gitRemote("rev-parse", "master") == tip)
    #expect(try repository.git.head() == source)
  }

  @Test func reportsAFinishedRelease() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    try release(repository, "1.3.0", host: host)
    let capture = Capture()

    try release(repository, "1.3.0", host: host, capture: capture)

    #expect(host.releases.count == 1)
    #expect(capture.text.contains("Released 1.3.0, and nothing of it is left to finish."))
  }

  @Test func neverTakesATagOfAnotherCommit() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    try release(repository, "1.3.0", host: host)
    try repository.write("later.txt", "later")
    try repository.commit("Later work")

    let error = thrownError { try release(repository, "1.3.0", host: host) }

    #expect(error == ReleaseError("Version 1.3.0 must be greater than the latest release, 1.3.0."))
  }

  @Test func undoesItsTagWhenThePushFails() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let source = try repository.git.head()
    let hook = repository.remote.appendingPathComponent("hooks/pre-receive")
    try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "#!/bin/sh\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)

    #expect(thrownError { try release(repository, "1.3.0") } != nil)

    #expect(try repository.git.head() == source)
    #expect(try repository.git.currentBranch() == "master")
    #expect(try !repository.git.localTagExists("1.3.0"))
    try FileManager.default.removeItem(at: hook)
    try release(repository, "1.3.0")
    #expect(try remoteTags(repository) == "1.2.0\n1.3.0")
  }

  // MARK: After the Setting Changes

  @Test func belongsToTheBranchAfterTheSettingIsPush() throws {
    let repository = try fixture()
    defer { repository.remove() }
    try release(repository, "1.3.0")
    try repository.write("spr.json", "{}")
    try repository.commit("Push release commits")
    #expect(try repository.workflow().plan(bump: .patch, date: date).version == Version("1.3.1"))
    #expect(
      thrownError { _ = try repository.workflow().plan(bump: try exact("1.2.5"), date: date) }
        == ReleaseError("Version 1.2.5 must be greater than the latest release, 1.3.0."))
  }

  @Test func aCommitWithoutTheTrailerDoesNotBelongToTheBranch() throws {
    let repository = try fixture()
    defer { repository.remove() }
    try repository.gitWork("switch", "--quiet", "--detach")
    try repository.gitWork("commit", "--quiet", "--allow-empty", "-m", "Release 1.9.0")
    try repository.gitWork("tag", "1.9.0")
    try repository.gitWork("push", "--quiet", "origin", "1.9.0")
    try repository.gitWork("switch", "--quiet", "master")

    try release(repository, "1.3.0")

    #expect(try remoteTags(repository) == "1.2.0\n1.3.0\n1.9.0")
  }

  @Test func finishesATagOnlyReleaseAfterTheSettingIsPush() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let failing = FakeHost()
    failing.failToCreate = true
    #expect(thrownError { try release(repository, "1.3.0", host: failing) } != nil)
    try repository.gitWork("tag", "--delete", "1.3.0")
    try repository.write("spr.json", referencing.replacingOccurrences(of: "none", with: "push"))
    try repository.commit("Push release commits")
    let head = try repository.git.head()
    let host = FakeHost()

    try release(repository, "1.3.0", host: host)

    #expect(host.releases.map(\.notes) == ["- Added a thing."])
    #expect(try repository.gitRemote("rev-parse", "master") == head)
  }

  // MARK: Failures and Hooks

  @Test(arguments: [
    #""validation": [["false"]]"#, #""package-command": ["false"], "artifact-check-command": ["true"], "assets": ["out.txt"]"#,
  ])
  func aFailureBeforeTheTagLeavesTheCheckoutAsItWas(_ failing: String) throws {
    let repository = try fixture(referencing.dropLast() + ", \(failing)}")
    defer { repository.remove() }
    let source = try repository.git.head()

    #expect(thrownError { try release(repository, "1.3.0") } != nil)

    #expect(try repository.git.currentBranch() == "master")
    #expect(try repository.git.head() == source)
    #expect(try repository.git.changes().isEmpty)
    #expect(try repository.read("README.md") == readme)
    #expect(try remoteTags(repository) == "1.2.0")
  }

  @Test func hasTheFilesOfAHookThatGitDoesNotShow() throws {
    let repository = try fixture()
    defer { repository.remove() }
    try repository.gitWork("config", "status.showUntrackedFiles", "no")
    let hooks = LifecycleHooks().before(.prepare) { context in
      try "added".write(to: context.root.appendingPathComponent("added.txt"), atomically: true, encoding: .utf8)
    }

    try ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: FakeHost(), hooks: hooks,
      report: Capture().reporter
    ).run(bump: try exact("1.3.0"), date: date, dryRun: false)

    #expect(try repository.gitRemote("diff", "--name-only", "1.3.0^", "1.3.0") == "README.md\nadded.txt")
  }

  @Test func buildsMissingAssetsAgainWithTheSameTime() throws {
    let configuration =
      #"{"branch-updates": "none", "assets": ["time.txt"], "package-command": ["sh", "-c", "echo $SOURCE_DATE_EPOCH > time.txt"], "artifact-check-command": ["true"]}"#
    let repository = try fixture(configuration)
    defer { repository.remove() }
    try repository.write(".gitignore", "time.txt\n")
    try repository.commit("Ignore the asset")
    // A pull request that prepared the release can have the subject of a release commit.
    try repository.write("later.txt", "later")
    try repository.gitWork("add", "later.txt")
    try repository.gitWork("-c", "core.hooksPath=/dev/null", "commit", "--quiet", "-m", "Release 1.3.0")
    try repository.gitWork("push", "--quiet", "origin", "master")
    let time = try repository.gitWork("log", "-1", "--format=%ct")
    let failing = FakeHost()
    failing.failToCreate = true
    #expect(thrownError { try repository.workflow(host: failing).run(bump: try exact("1.3.0"), date: date, dryRun: false) } != nil)
    let host = FakeHost()

    try repository.workflow(host: host).run(bump: try exact("1.3.0"), date: date, dryRun: false)

    #expect(host.assets["1.3.0"]?["time.txt"] == SHA256.hex(Data((time.trimmingCharacters(in: .whitespacesAndNewlines) + "\n").utf8)))
  }

  @Test func generatedNotesIgnoreAReleaseOfTheSameCommit() throws {
    let repository = try fixture(#"{"branch-updates": "none", "changelog-format": "github-release-notes"}"#)
    defer { repository.remove() }
    try repository.write("thing.txt", "thing")
    try repository.commit("Add a thing")
    let notes = FakeNotes()
    for version in ["1.3.0-rc.1", "1.3.0"] {
      try ReleaseWorkflow(
        root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: FakeHost(),
        releaseNotes: notes, report: Capture().reporter
      ).run(bump: try exact(version), date: date, dryRun: false)
    }
    #expect(notes.requests.map(\.previousTag) == ["1.2.0", "1.2.0"])
  }

  @Test func aMaintenanceBranchReleasesItsOwnLine() throws {
    let repository = try fixture(#"{"branch-updates": "none", "branches": ["master", "1.x"]}"#)
    defer { repository.remove() }
    try repository.gitWork("branch", "1.x")
    try repository.gitWork("push", "--quiet", "origin", "1.x")
    try repository.write("next.txt", "next")
    try repository.write("CHANGELOG.md", changelog.replacingOccurrences(of: "## 1.4.0 (Next)", with: "## 2.0.0 (2026/12/12)"))
    try repository.commit("Next line")
    let host = FakeHost()
    try release(repository, "2.0.0", host: host)
    try repository.gitWork("switch", "--quiet", "1.x")

    try release(repository, "1.3.0", host: host)

    #expect(host.releases.map(\.tag) == ["2.0.0", "1.3.0"])
    #expect(host.releases.map(\.latest) == [true, false])
    #expect(try repository.git.currentBranch() == "1.x")
  }

  // MARK: Semantic Releases

  @Test func aSemanticReleaseChoosesItsVersionAndARerunFinishesIt() throws {
    let repository = try TestRepository(configuration: semantic)
    defer { repository.remove() }
    try repository.write("thing.txt", "thing")
    try repository.commit("feat: add a thing")
    let source = try repository.git.head()
    let host = FakeHost()

    #expect(try release(repository, nil, host: host).tag == "1.3.0")
    #expect(try release(repository, nil, host: host).tag == "1.3.0")

    #expect(host.releases.map(\.tag) == ["1.3.0"])
    #expect(try repository.gitRemote("rev-parse", "1.3.0^{commit}") == source)
    // Another version of the same commit has the same changes.
    #expect(try release(repository, "1.4.0", host: host).notes.contains("add a thing"))
    #expect(try release(repository, nil, host: host).tag == "1.4.0")
  }

  @Test func aSemanticReleaseFollowsATagOnlyOne() throws {
    let repository = try TestRepository(
      files: ["README.md": readme],
      configuration: referencing.dropLast() + #", "workflow": "semantic"}"#)
    defer { repository.remove() }
    try repository.write("thing.txt", "thing")
    try repository.commit("feat: add a thing")
    try release(repository, nil)
    try repository.write("thing.txt", "fixed")
    try repository.commit("fix: repair the thing")

    let plan = try repository.workflow().plan(bump: nil, date: date)

    #expect(plan.version == Version("1.3.1"))
    #expect(!plan.notes.contains("add a thing"))
  }

  // MARK: Workflow Files

  @Test func acceptsAWorkflowFileThatNamesTheVersion() throws {
    let path = ".github/workflows/build.yml"
    let configuration = ##"{"branch-updates": "none", "release-references": [{"file": "\##(path)", "pattern": "example@([0-9.]+)"}]}"##
    let repository = try TestRepository(
      changelog: changelog, files: [path: "uses: example/example@1.3.0\n"], configuration: configuration)
    defer { repository.remove() }
    let source = try repository.git.head()

    #expect(thrownError { try release(repository, "1.3.1") }?.message.contains(path) == true)
    try release(repository, "1.3.0")

    #expect(try repository.gitRemote("rev-parse", "1.3.0^{commit}") == source)
  }

  // MARK: Preflight

  private final class RecordedRules: RepositoryRulesChecking, @unchecked Sendable {
    var asked: [String] = []
    func check(branch: String?, tag: String?) throws -> [String] {
      asked.append("\(branch ?? "-") \(tag ?? "-")")
      return []
    }
  }

  @Test func preflightAsksOnlyForTheTag() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let rules = RecordedRules()
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: FakeHost(),
      rules: rules, report: capture.reporter)

    try workflow.preflight(bump: try exact("1.3.0"), date: date)

    #expect(rules.asked == ["- 1.3.0"])
    #expect(capture.text.contains("Verified push access to 1.3.0."))
    #expect(throws: ReleaseError.self) { try workflow.preflight(bump: nil, date: date) }
  }
}
