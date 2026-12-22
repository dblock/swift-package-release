import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct ReleaseWorkflowTests {
  static let configuration = """
    {
      "version-references": [{ "file": "X.podspec", "pattern": "s\\\\.version = \\"([^\\"]+)\\"" }],
      "release-references": [{ "file": "README.md", "pattern": "from: \\"([^\\"]+)\\"" }],
      "validation": [["true"]]
    }
    """

  static let files = [
    "X.podspec": "s.version = \"1.2.0\"\n",
    "README.md": "pod \"X\", :tag => \"1.2.0\"\n.package(from: \"1.2.0\")\n",
  ]

  let date = "2026/12/15"

  private func repository() throws -> TestRepository {
    try TestRepository(files: Self.files, configuration: Self.configuration)
  }

  // MARK: Releasing

  @Test func releasesAVersionedChangelog() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    let capture = Capture()
    let plan = try repository.workflow(host: host, capture: capture).run(bump: nil, date: date, dryRun: false)

    #expect(plan.version == Version(major: 1, minor: 3, patch: 0))
    #expect(plan.next == Version(major: 1, minor: 3, patch: 1))
    #expect(plan.tag == "1.3.0")
    #expect(plan.latest == Version(major: 1, minor: 2, patch: 0))

    // The remote has the release commit, the tag on it, and the next development commit on top.
    let releaseCommit = try repository.gitRemote("rev-parse", "master~1")
    #expect(try repository.gitRemote("rev-list", "-n", "1", "1.3.0") == releaseCommit)
    #expect(
      try repository.gitRemote("log", "--format=%s", "-3", "master")
        == "Preparing next development iteration, 1.3.1.\nRelease 1.3.0\nInitial commit")

    // The release commit is dated, has no placeholder, and pins and follows the version.
    let changelog = try repository.gitRemote("show", "1.3.0:CHANGELOG.md")
    #expect(changelog.contains("## 1.3.0 (2026/12/15)"))
    #expect(!changelog.contains("Your contribution here."))
    #expect(try repository.gitRemote("show", "1.3.0:X.podspec") == "s.version = \"1.3.0\"")
    #expect(try repository.gitRemote("show", "1.3.0:README.md").contains("from: \"1.3.0\""))

    // The next development commit starts the next version, and leaves pinned references alone.
    #expect(
      try repository.read("CHANGELOG.md").hasPrefix(
        "# Changelog\n\n## 1.3.1 (Next)\n\n- Your contribution here.\n\n## 1.3.0 (2026/12/15)\n"))
    #expect(try repository.read("X.podspec") == "s.version = \"1.3.1\"\n")
    #expect(try repository.read("README.md").contains("from: \"1.3.0\""))

    #expect(host.releases == [FakeHost.Release(tag: "1.3.0", title: "1.3.0", notes: "- Added a thing.")])
    // The tag is annotated and keeps the notes.
    #expect(try repository.gitRemote("cat-file", "-t", "1.3.0") == "tag")
    let tag = try ProcessRunner().run("git", ["cat-file", "tag", "1.3.0"], in: repository.remote).output
    #expect(tag.hasSuffix("\n\nRelease 1.3.0\n\n- Added a thing.\n"))
    #expect(try repository.git.isClean())
    let actual = try repository.git.head()
    let expected = try repository.gitRemote("rev-parse", "master")
    #expect(actual == expected)
    #expect(capture.text.contains("Released 1.3.0."))
    #expect(capture.text.contains("Verified the tag, the branch, and the GitHub Release."))
  }

  @Test func releasesAPlainChangelogWithABump() throws {
    let repository = try TestRepository(changelog: "# Changelog\n\n## Next\n\n- Fixed it.\n\n## 1.2.0 (2026/01/01)\n\n- Old.\n")
    defer { repository.remove() }
    let plan = try repository.workflow().run(bump: .minor, date: date, dryRun: false)
    #expect(plan.version == Version(major: 1, minor: 3, patch: 0))
    #expect(try repository.read("CHANGELOG.md").hasPrefix("# Changelog\n\n## Next\n\n## 1.3.0 (2026/12/15)\n\n- Fixed it.\n"))
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") != nil)
  }

  @Test(arguments: [
    (Bump.major, "2.0.0"), (Bump.minor, "1.3.0"), (Bump.patch, "1.2.1"), (Bump.exact(Version(major: 4, minor: 0, patch: 0)), "4.0.0"),
  ])
  func choosesTheVersion(_ bump: Bump, _ expected: String) throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    #expect(try repository.workflow().plan(bump: bump, date: date).version.description == expected)
  }

  @Test func writesTheTagMessageWithOneTrailingLineBreak() {
    let plan = ReleasePlan(
      branch: "master", maintenance: false, latest: nil, version: Version(major: 1, minor: 3, patch: 0),
      next: Version(major: 1, minor: 3, patch: 1), tag: "v1.3.0", date: date, notes: "## What's Changed\n\n* A thing\n\n")
    #expect(ReleaseWorkflow.tagMessage(plan) == "Release 1.3.0\n\n## What's Changed\n\n* A thing\n")
  }

  @Test func usesATagPrefix() throws {
    let repository = try TestRepository(configuration: #"{ "tag-prefix": "v" }"#, tags: ["v1.2.0", "1.9.0", "not-a-version"])
    defer { repository.remove() }
    let plan = try repository.workflow().run(bump: .patch, date: date, dryRun: false)
    #expect(plan.latest == Version(major: 1, minor: 2, patch: 0))
    #expect(plan.tag == "v1.2.1")
    #expect(try repository.git.remoteTag(remote: "origin", tag: "v1.2.1") != nil)
  }

  @Test func releasesTheFirstVersionExplicitly() throws {
    let repository = try TestRepository(tags: [])
    defer { repository.remove() }
    let plan = try repository.workflow().run(bump: .exact(Version(major: 1, minor: 3, patch: 0)), date: date, dryRun: false)
    #expect(plan.latest == nil)
    #expect(plan.tag == "1.3.0")
  }

  @Test func skipsTheGitHubReleaseWhenNotConfigured() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [] }"#)
    defer { repository.remove() }
    let host = FakeHost()
    let capture = Capture()
    try repository.workflow(host: host, capture: capture).run(bump: nil, date: date, dryRun: false)
    #expect(host.releases.isEmpty)
    #expect(capture.text.contains("Verified the tag and the branch."))
  }

  @Test func usesAConfiguredBranchAndRemote() throws {
    let repository = try TestRepository(configuration: #"{ "default-branch": "master", "remote": "origin" }"#)
    defer { repository.remove() }
    #expect(try repository.workflow().plan(bump: nil, date: date).branch == "master")
  }

  // MARK: Dry run

  @Test func aDryRunChangesNothing() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    let capture = Capture()
    let head = try repository.git.head()
    let plan = try repository.workflow(host: host, capture: capture).run(bump: nil, date: date, dryRun: true)
    #expect(plan.version == Version(major: 1, minor: 3, patch: 0))
    #expect(try repository.git.head() == head)
    #expect(try repository.git.isClean())
    #expect(try !repository.git.localTagExists("1.3.0"))
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") == nil)
    #expect(host.releases.isEmpty)
    #expect(capture.lines.last == "- Added a thing.")
    #expect(capture.text.contains("Dry run: nothing was changed."))
  }

  @Test(arguments: ["validation", "package-command"])
  func aDryRunFailsAsTheReleaseWouldAndRestoresTheCheckout(_ step: String) throws {
    let command = step == "validation" ? #"[["false"]]"# : #"["false"], "assets": ["a.zip"]"#
    let repository = try TestRepository(configuration: #"{ "\#(step)": \#(command) }"#)
    defer { repository.remove() }
    let head = try repository.git.head()

    #expect(throws: ReleaseError.self) { try repository.workflow(host: FakeHost()).run(bump: nil, date: date, dryRun: true) }

    #expect(try repository.git.head() == head)
    #expect(try repository.git.isClean())
    #expect(try repository.read("CHANGELOG.md") == TestRepository.changelog)
  }

  @Test func aDryRunSignsNothing() throws {
    let repository = try repository()
    defer { repository.remove() }
    try repository.gitWork("config", "commit.gpgsign", "true")
    try repository.gitWork("config", "gpg.program", "false")
    // A hook that publishes what it sees must not see the commit of a dry run.
    let hook = repository.work.appendingPathComponent(".git/hooks/post-commit")
    let marker = repository.directory.appendingPathComponent("hooked")
    try "#!/bin/sh\ntouch '\(marker.path)'\n".write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    let head = try repository.git.head()

    try repository.workflow(host: FakeHost()).run(bump: nil, date: date, dryRun: true)

    #expect(try repository.git.head() == head)
    #expect(try repository.git.isClean())
    #expect(!FileManager.default.fileExists(atPath: marker.path))
  }

  @Test func aDryRunFindsAPackageInASubdirectory() throws {
    let repository = try TestRepository(files: ["pkg/CHANGELOG.md": TestRepository.changelog])
    defer { repository.remove() }
    let root = repository.work.appendingPathComponent("pkg", isDirectory: true)
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: root, configuration: try Configuration.load(from: root), runner: ProcessRunner(), host: FakeHost(), report: capture.reporter)

    try workflow.run(bump: nil, date: date, dryRun: true)

    #expect(capture.text.contains("Updated CHANGELOG.md."))
    #expect(try repository.git.isClean())
    #expect(try repository.gitWork("worktree", "list").split(separator: "\n").count == 1)
  }

  // MARK: Checks

  @Test func requiresEntries() throws {
    let repository = try TestRepository(
      changelog: "# Changelog\n\n## 1.3.0 (Next)\n\n- Your contribution here.\n\n## 1.2.0 (2026/01/01)\n\n- Old.\n")
    defer { repository.remove() }
    #expect(throws: ReleaseError("The next section of CHANGELOG.md has no entries.")) {
      try repository.workflow().plan(bump: nil, date: date)
    }
  }

  @Test func releasesAKeepAChangelog() throws {
    let changelog = """
      # Changelog

      ## [Unreleased]

      - Added a thing.

      [Unreleased]: https://github.com/o/r/compare/v1.2.0...master

      """
    let repository = try TestRepository(files: ["CHANGELOG.md": changelog], configuration: #"{ "tag-prefix": "v" }"#)
    defer { repository.remove() }
    let host = FakeHost()
    _ = try repository.workflow(host: host).run(bump: .exact(Version(major: 1, minor: 3, patch: 0)), date: date, dryRun: false)

    #expect(host.releases.map(\.notes) == ["- Added a thing."])
    let released = try repository.gitRemote("show", "v1.3.0:CHANGELOG.md")
    #expect(released.contains("## [1.3.0] - 2026-12-15"))
    #expect(released.contains("[1.3.0]: https://github.com/o/r/compare/v1.2.0...v1.3.0"))
    #expect(try repository.read("CHANGELOG.md").hasPrefix("# Changelog\n\n## [Unreleased]\n\n## [1.3.0]"))
  }

  @Test func rejectsAVersionThatAKeepAChangelogAlreadyHas() throws {
    let changelog = "## [Unreleased]\n\n- One.\n\n## [2.0.0] - 2026-01-01\n\n- Old.\n"
    let repository = try TestRepository(files: ["CHANGELOG.md": changelog])
    defer { repository.remove() }
    #expect(throws: ReleaseError("CHANGELOG.md already has a released 2.0.0 section.")) {
      try repository.workflow().plan(bump: .exact(Version(major: 2, minor: 0, patch: 0)), date: date)
    }
  }

  @Test func requiresAChangelog() throws {
    let repository = try TestRepository(configuration: #"{ "changelog": "MISSING.md" }"#)
    defer { repository.remove() }
    #expect(throws: ReleaseError("Cannot read MISSING.md.")) { try repository.workflow().plan(bump: nil, date: date) }
  }

  @Test func requiresACleanCheckout() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.write("untracked.txt", "x")
    #expect(throws: ReleaseError("The checkout has uncommitted changes (1 path):\n  ?? untracked.txt")) {
      try repository.workflow().plan(bump: nil, date: date)
    }
  }

  @Test func namesTheIgnoreLinesForBuildOutput() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.write(".build/debug/spr", "x")
    #expect(
      throws: ReleaseError(
        """
        The checkout has uncommitted changes (1 path):
          ?? .build/
        Swift Package Manager wrote these into the checkout; add them to .gitignore:
          /.build/
        """)
    ) { try repository.workflow().plan(bump: nil, date: date) }
  }

  @Test func requiresTheReleaseBranch() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.gitWork("checkout", "--quiet", "-b", "feature")
    #expect(throws: ReleaseError("Releases are made from master, but the checkout is on feature.")) {
      try repository.workflow().plan(bump: nil, date: date)
    }
  }

  @Test func requiresTheBranchToExistOnTheRemote() throws {
    let repository = try TestRepository(configuration: #"{ "default-branch": "main" }"#)
    defer { repository.remove() }
    try repository.gitWork("checkout", "--quiet", "-b", "main")
    #expect(throws: ReleaseError("origin has no branch main.")) { try repository.workflow().plan(bump: nil, date: date) }
  }

  @Test func requiresTheTipOfTheRemote() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    try repository.write("a.txt", "a")
    try repository.commit("Unpushed", push: false)
    #expect(throws: ReleaseError("The checkout is not at the tip of origin/master. Push or pull first.")) {
      try repository.workflow().plan(bump: nil, date: date)
    }
  }

  @Test func requiresAVersionGreaterThanTheLatest() throws {
    let repository = try TestRepository(tags: ["1.2.0", "1.4.0"])
    defer { repository.remove() }
    #expect(throws: ReleaseError("Version 1.3.0 must be greater than the latest release, 1.4.0.")) {
      try repository.workflow().plan(bump: nil, date: date)
    }
  }

  @Test func rejectsATagThatExistsOnlyOnTheRemote() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    // Someone tags a commit that this checkout has not fetched.
    let other = try repository.clone()
    try repository.git(in: other, "tag", "1.3.0")
    try repository.git(in: other, "push", "--quiet", "origin", "1.3.0")
    #expect(throws: ReleaseError("The tag 1.3.0 already exists.")) { try repository.workflow().plan(bump: nil, date: date) }
  }

  @Test func requiresAVersionForAPlainChangelog() throws {
    let repository = try TestRepository(changelog: "# Changelog\n\n## Next\n\n- One.\n")
    defer { repository.remove() }
    #expect(throws: ReleaseError("Give major, minor, patch, or a version, since the changelog heading does not name one.")) {
      try repository.workflow().plan(bump: nil, date: date)
    }
  }

  @Test func requiresAnExplicitFirstVersion() throws {
    let repository = try TestRepository(tags: [])
    defer { repository.remove() }
    #expect(throws: ReleaseError("There is no release to bump yet. Give the first version, such as 1.0.0.")) {
      try repository.workflow().plan(bump: .minor, date: date)
    }
  }

  @Test func requiresReferencesToMatch() throws {
    let repository = try TestRepository(
      files: ["X.podspec": "nothing here\n"],
      configuration: #"{ "version-references": [{ "file": "X.podspec", "pattern": "version = \"([^\"]+)\"" }] }"#)
    defer { repository.remove() }
    #expect(throws: ReleaseError.self) { try repository.workflow().plan(bump: nil, date: date) }
  }

  @Test func requiresAGitIdentity() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let runner = SelectiveRunner(failing: { $0 == ["git", "var", "GIT_COMMITTER_IDENT"] })
    #expect(throws: ReleaseError("Git does not know who is releasing. Set user.name and user.email.")) {
      try repository.workflow(runner: runner).plan(bump: nil, date: date)
    }
  }

  @Test func requiresAHostForTheGitHubRelease() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    #expect(throws: ReleaseError("The github destination is configured but there is no host to create the release.")) {
      try repository.workflow(host: nil).plan(bump: nil, date: date)
    }
  }

  // MARK: Failures

  @Test func putsFilesBackWhenValidationFails() throws {
    let repository = try TestRepository(
      files: Self.files,
      configuration: """
        {
          "release-references": [{ "file": "README.md", "pattern": "from: \\"([^\\"]+)\\"" }],
          "validation": [["true"], ["sh", "-c", "echo broken >&2; exit 1"]]
        }
        """)
    defer { repository.remove() }
    let head = try repository.git.head()
    #expect(throws: ReleaseError.self) { try repository.workflow().run(bump: nil, date: date, dryRun: false) }
    #expect(try repository.git.head() == head)
    #expect(try repository.git.isClean())
    #expect(try !repository.git.localTagExists("1.3.0"))
  }

  @Test func rejectsValidationThatChangesTheCheckout() throws {
    let repository = try TestRepository(
      files: Self.files,
      configuration: """
        {
          "release-references": [{ "file": "README.md", "pattern": "from: \\"([^\\"]+)\\"" }],
          "validation": [["sh", "-c", "mkdir -p .build && touch .build/out Package.resolved && echo more >> X.podspec"]]
        }
        """)
    defer { repository.remove() }
    let head = try repository.git.head()
    #expect(
      throws: ReleaseError(
        """
        The validation commands changed the checkout (3 paths):
           M X.podspec
          ?? .build/
          ?? Package.resolved
        Swift Package Manager wrote these into the checkout; add them to .gitignore (or commit Package.resolved):
          /.build/
          /Package.resolved
        """)
    ) { try repository.workflow().run(bump: nil, date: date, dryRun: false) }
    // The release edits are put back, and nothing is committed or tagged.
    #expect(try repository.git.head() == head)
    #expect(try repository.git.changes().map(\.path).sorted() == [".build/", "Package.resolved", "X.podspec"])
    #expect(try !repository.git.localTagExists("1.3.0"))
  }

  @Test func acceptsValidationThatWritesIgnoredFiles() throws {
    let repository = try TestRepository(
      files: [".gitignore": "/.build/\n"], configuration: #"{ "validation": [["sh", "-c", "mkdir -p .build && touch .build/out"]] }"#)
    defer { repository.remove() }
    try repository.workflow().run(bump: nil, date: date, dryRun: false)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") != nil)
  }

  @Test func rejectsValidationThatStagesAReleaseEdit() throws {
    let repository = try TestRepository(configuration: #"{ "validation": [["git", "add", "CHANGELOG.md"]] }"#)
    defer { repository.remove() }
    let error = thrownError { try repository.workflow().run(bump: nil, date: date, dryRun: false) }
    #expect(error?.message == "The validation commands changed the checkout (1 path):\n  M  CHANGELOG.md")
    // The staged release edit is put back too, so the checkout can release again.
    #expect(try repository.git.isClean())
    #expect(try repository.read("CHANGELOG.md") == TestRepository.changelog)
  }

  @Test func rejectsValidationThatDeletesAReleaseEdit() throws {
    let repository = try TestRepository(
      files: Self.files,
      configuration: """
        {
          "release-references": [{ "file": "README.md", "pattern": "from: \\"([^\\"]+)\\"" }],
          "validation": [["rm", "README.md"]]
        }
        """)
    defer { repository.remove() }
    let error = thrownError { try repository.workflow().run(bump: nil, date: date, dryRun: false) }
    #expect(error?.message == "The validation commands changed the checkout (1 path):\n   D README.md")
    #expect(try repository.git.isClean())
  }

  @Test func rejectsValidationThatChangesAReleaseEditAgain() throws {
    let repository = try TestRepository(configuration: #"{ "validation": [["sh", "-c", "echo more >> CHANGELOG.md"]] }"#)
    defer { repository.remove() }
    let error = thrownError { try repository.workflow().run(bump: nil, date: date, dryRun: false) }
    #expect(error?.message == "The validation commands changed the checkout (1 path):\n   M CHANGELOG.md")
    #expect(try repository.git.isClean())
  }

  @Test func rejectsAnEmptyValidateCommand() throws {
    let repository = try TestRepository(configuration: #"{ "validation": [[]] }"#)
    defer { repository.remove() }
    #expect(throws: ReleaseError("A validation command in spr.json is empty.")) {
      try repository.workflow().run(bump: nil, date: date, dryRun: false)
    }
    #expect(try repository.git.isClean())
  }

  @Test func explainsAFailedPush() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let runner = SelectiveRunner(failing: { $0.starts(with: ["git", "push"]) && !$0.contains("--dry-run") })
    let error = thrownError { try repository.workflow(runner: runner).run(bump: nil, date: date, dryRun: false) }
    #expect(error?.message.hasSuffix("Nothing was pushed, so the tag and the release commit were undone.") == true)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") == nil)
  }

  @Test func explainsAFailedHostAfterThePush() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let host = FakeHost()
    host.failToCreate = true
    let error = thrownError { try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false) }
    #expect(error?.message.hasPrefix("Creating the release failed.") == true)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") != nil)
  }

  @Test func reportsAFailedNextVersionPush() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    // The atomic push of the release succeeds, and the later push of the next development commit fails.
    let runner = SelectiveRunner(failing: { $0.starts(with: ["git", "push", "--quiet"]) && !$0.contains("--atomic") })
    #expect(throws: ReleaseError.self) { try repository.workflow(runner: runner).run(bump: nil, date: date, dryRun: false) }
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") != nil)
  }

  @Test func verifiesTheGitHubRelease() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let host = FakeHost()
    host.hidesReleases = true
    #expect(throws: (any Error).self) { try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false) }
  }

  @Test func verifiesWhereTheTagLanded() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    // A runner that makes `git ls-remote` for the tag report a different commit than the one released.
    struct LyingRunner: CommandRunner {
      func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
        let result = try ProcessRunner().run(executable, arguments, in: directory)
        if arguments.first == "ls-remote", arguments.contains(where: { $0.hasPrefix("refs/tags/") }), !result.output.isEmpty {
          return CommandResult(status: 0, output: "0000000000000000000000000000000000000000\trefs/tags/1.3.0\n", error: "")
        }
        return result
      }
    }
    let error = thrownError { try repository.workflow(runner: LyingRunner()).run(bump: nil, date: date, dryRun: false) }
    #expect(error?.message.contains("does not point at the release commit") == true)
  }

  @Test func readsTheLatestVersion() throws {
    let repository = try TestRepository(tags: ["0.9.0", "1.10.0", "1.9.0", "latest"])
    defer { repository.remove() }
    #expect(try repository.workflow().latestVersion() == Version(major: 1, minor: 10, patch: 0))
    let none = try TestRepository(tags: [])
    defer { none.remove() }
    #expect(try none.workflow().latestVersion() == nil)
  }
}

@Suite struct MaintenanceBranchTests {
  let date = "2026/12/15"

  static let changelog = """
    # Changelog

    ## 1.2.1 (Next)

    - Fixed a thing.
    - Your contribution here.

    ## 1.2.0 (2026/01/01)

    - Old thing.

    """

  /// A repository whose `master` has moved on to 2.0.0, checked out on a pushed `1-2-stable` that continues 1.2.0.
  private func repository(branches: String = #"["master", "1-2-stable"]"#) throws -> TestRepository {
    let repository = try TestRepository(
      files: ["X.podspec": "s.version = \"1.2.0\"\n"],
      configuration: """
        {
          "version-references": [{ "file": "X.podspec", "pattern": "s\\\\.version = \\"([^\\"]+)\\"" }],
          "branches": \(branches)
        }
        """)
    try repository.gitWork("branch", "--quiet", "1-2-stable")
    try repository.write("feature.txt", "new")
    try repository.commit("A feature for 2.0.0")
    try repository.gitWork("tag", "2.0.0")
    try repository.gitWork("push", "--quiet", "origin", "2.0.0")
    try repository.gitWork("checkout", "--quiet", "1-2-stable")
    try repository.write("CHANGELOG.md", Self.changelog)
    try repository.gitWork("commit", "--quiet", "--all", "-m", "Fixed a thing")
    try repository.gitWork("push", "--quiet", "--set-upstream", "origin", "1-2-stable")
    return repository
  }

  @Test func releasesAPatchFromAListedBranch() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    let capture = Capture()
    let master = try repository.gitRemote("rev-parse", "master")
    let plan = try repository.workflow(host: host, capture: capture).run(bump: nil, date: date, dryRun: false)

    #expect(plan.branch == "1-2-stable")
    #expect(plan.maintenance)
    #expect(plan.latest == Version(major: 1, minor: 2, patch: 0))
    #expect(plan.version == Version(major: 1, minor: 2, patch: 1))
    #expect(plan.next == Version(major: 1, minor: 2, patch: 2))
    #expect(capture.text.contains("Releasing 1.2.1 as tag 1.2.1 from 1-2-stable, after 1.2.0."))
    #expect(capture.text.contains("Pushed 1-2-stable and 1.2.1 to origin."))

    // The release, the tag, and the next version land on the maintenance branch.
    #expect(
      try repository.gitRemote("log", "--format=%s", "-3", "1-2-stable")
        == "Preparing next development iteration, 1.2.2.\nRelease 1.2.1\nFixed a thing")
    let releaseCommit = try repository.gitRemote("rev-parse", "1-2-stable~1")
    #expect(try repository.gitRemote("rev-list", "-n", "1", "1.2.1") == releaseCommit)
    #expect(try repository.gitRemote("show", "1.2.1:X.podspec") == "s.version = \"1.2.1\"")
    #expect(try repository.gitRemote("show", "1-2-stable:X.podspec") == "s.version = \"1.2.2\"")
    #expect(try repository.gitRemote("show", "1-2-stable:CHANGELOG.md").hasPrefix("# Changelog\n\n## 1.2.2 (Next)\n"))

    // The main release branch is untouched.
    #expect(try repository.gitRemote("rev-parse", "master") == master)
    #expect(try repository.gitRemote("tag", "--list", "--merged", "master", "1.2.1").isEmpty)

    // The patch does not replace the latest GitHub Release.
    #expect(host.releases == [FakeHost.Release(tag: "1.2.1", title: "1.2.1", notes: "- Fixed a thing.", latest: false)])
    #expect(try repository.git.isClean())
  }

  @Test func bumpsTheLatestVersionOfTheBranch() throws {
    let repository = try repository()
    defer { repository.remove() }
    let plan = try repository.workflow().plan(bump: .patch, date: date)
    #expect(plan.latest == Version(major: 1, minor: 2, patch: 0))
    #expect(plan.version == Version(major: 1, minor: 2, patch: 1))
  }

  @Test func requiresAVersionGreaterThanTheLatestOfTheBranch() throws {
    let repository = try repository()
    defer { repository.remove() }
    #expect(throws: ReleaseError("Version 1.2.0 must be greater than the latest release, 1.2.0.")) {
      try repository.workflow().plan(bump: .exact(Version(major: 1, minor: 2, patch: 0)), date: date)
    }
  }

  @Test func rejectsAVersionReleasedFromAnotherBranch() throws {
    let repository = try repository()
    defer { repository.remove() }
    #expect(throws: ReleaseError("The tag 2.0.0 already exists.")) {
      try repository.workflow().plan(bump: .exact(Version(major: 2, minor: 0, patch: 0)), date: date)
    }
  }

  @Test func requiresTheTipOfTheMaintenanceBranch() throws {
    let repository = try repository()
    defer { repository.remove() }
    try repository.write("a.txt", "a")
    try repository.commit("Unpushed", push: false)
    #expect(throws: ReleaseError("The checkout is not at the tip of origin/1-2-stable. Push or pull first.")) {
      try repository.workflow().plan(bump: nil, date: date)
    }
  }

  @Test func rejectsABranchThatIsNotListed() throws {
    let repository = try repository()
    defer { repository.remove() }
    try repository.gitWork("checkout", "--quiet", "-b", "1-1-stable")
    try repository.gitWork("push", "--quiet", "--set-upstream", "origin", "1-1-stable")
    let host = FakeHost()
    #expect(throws: ReleaseError("Releases are made from master, 1-2-stable, but the checkout is on 1-1-stable.")) {
      try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)
    }
    #expect(host.releases.isEmpty)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.2.1") == nil)
  }

  @Test func doesNotTreatNamesAsPatterns() throws {
    let repository = try repository(branches: #"["master", "*-stable", "1-2"]"#)
    defer { repository.remove() }
    #expect(throws: ReleaseError("Releases are made from master, *-stable, 1-2, but the checkout is on 1-2-stable.")) {
      try repository.workflow().plan(bump: nil, date: date)
    }
  }

  @Test func theListReplacesTheMainBranch() throws {
    let repository = try repository(branches: #"["1-2-stable"]"#)
    defer { repository.remove() }
    #expect(try repository.workflow().plan(bump: nil, date: date).maintenance)
    try repository.gitWork("checkout", "--quiet", "master")
    #expect(throws: ReleaseError("Releases are made from 1-2-stable, but the checkout is on master.")) {
      try repository.workflow().plan(bump: nil, date: date)
    }
  }

  @Test func releasesFromTheMainBranchAsBefore() throws {
    let repository = try repository()
    defer { repository.remove() }
    try repository.gitWork("checkout", "--quiet", "master")
    let host = FakeHost()
    // The main branch still compares with every tag.
    #expect(throws: ReleaseError("Version 1.3.0 must be greater than the latest release, 2.0.0.")) {
      try repository.workflow(host: host).plan(bump: nil, date: date)
    }
    let plan = try repository.workflow(host: host).run(bump: .minor, date: date, dryRun: false)
    #expect(plan.branch == "master")
    #expect(!plan.maintenance)
    #expect(plan.version == Version(major: 2, minor: 1, patch: 0))
    #expect(host.releases == [FakeHost.Release(tag: "2.1.0", title: "2.1.0", notes: "- Added a thing.", latest: true)])
  }

  @Test func aConfiguredMainBranchIsNotAMaintenanceBranch() throws {
    let repository = try TestRepository(configuration: #"{ "default-branch": "stable", "branches": ["stable", "master"] }"#)
    defer { repository.remove() }
    #expect(try repository.workflow().plan(bump: nil, date: date).maintenance)
    try repository.gitWork("checkout", "--quiet", "-b", "stable")
    try repository.gitWork("push", "--quiet", "--set-upstream", "origin", "stable")
    #expect(try !repository.workflow().plan(bump: nil, date: date).maintenance)
  }
}

@Suite struct PackageIndexReleaseTests {
  let date = "2026/12/15"

  private func repository(enabled: Bool = true) throws -> TestRepository {
    let repository = try TestRepository(
      configuration: enabled ? #"{ "destinations": ["github", "swift-package-index"] }"# : #"{ "destinations": ["github"] }"#)
    try repository.pretendToBeOnGitHub()
    return repository
  }

  @Test func submitsAnUnlistedPackageAfterTheRelease() throws {
    let repository = try repository()
    defer { repository.remove() }
    let index = FakeIndex()
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: FakeHost(), index: index,
      report: capture.reporter)
    try workflow.run(bump: nil, date: date, dryRun: false)
    #expect(index.submissions == [PackageRepository(owner: "example", name: "example")])
    #expect(
      capture.text.contains(
        "Asked the Swift Package Index to list https://github.com/example/example.git: https://github.com/SwiftPackageIndex/PackageList/issues/1"
      ))
    #expect(capture.lines.last == "Released 1.3.0.")
  }

  @Test(arguments: [
    (PackageIndexStatus.indexed, "picks up new tags by itself"),
    (PackageIndexStatus.listed, "package list has https://github.com/example/example.git"),
    (
      PackageIndexStatus.submitted("https://github.com/SwiftPackageIndex/PackageList/issues/5"),
      "already open: https://github.com/SwiftPackageIndex/PackageList/issues/5"
    ),
  ])
  func doesNotSubmitAKnownPackage(_ status: PackageIndexStatus, _ expected: String) throws {
    let repository = try repository()
    defer { repository.remove() }
    let index = FakeIndex()
    index.status = status
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: FakeHost(), index: index,
      report: capture.reporter)
    try workflow.run(bump: nil, date: date, dryRun: false)
    #expect(index.submissions.isEmpty)
    #expect(capture.text.contains(expected))
  }

  @Test func warnsWhenTheIndexDoesNotReply() throws {
    let repository = try repository()
    defer { repository.remove() }
    let index = FakeIndex()
    index.acknowledged = false
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: FakeHost(), index: index,
      report: capture.reporter)
    try workflow.run(bump: nil, date: date, dryRun: false)
    #expect(capture.text.contains("Warning: opened https://github.com/SwiftPackageIndex/PackageList/issues/1"))
  }

  private func releaseWithIndexedPackage(_ index: FakeIndex, extra: String = "") throws -> (TestRepository, Capture) {
    let repository = try TestRepository(
      configuration:
        #"{ "destinations": ["github", "swift-package-index"], "verification-attempts": 3, "verification-delay-seconds": 0\#(extra) }"#)
    try repository.pretendToBeOnGitHub()
    index.status = .indexed
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: FakeHost(), index: index,
      report: capture.reporter)
    try workflow.run(bump: nil, date: date, dryRun: false)
    return (repository, capture)
  }

  @Test func waitsForTheIndexToShowTheRelease() throws {
    let index = FakeIndex()
    index.missedLooks = 2
    let (repository, capture) = try releaseWithIndexedPackage(index)
    defer { repository.remove() }
    #expect(index.looks == ["1.3.0", "1.3.0", "1.3.0"])
    #expect(capture.text.contains("The Swift Package Index shows 1.3.0."))
  }

  @Test func warnsWhenTheIndexDoesNotShowTheReleaseInTime() throws {
    let index = FakeIndex()
    index.missedLooks = 3
    let record = FileManager.default.temporaryDirectory.appendingPathComponent("spr-verification-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: record) }
    let (repository, capture) = try releaseWithIndexedPackage(
      index, extra: #", "success-command": ["sh", "-c", "echo $SPR_VERIFICATION > \"$0\"", "\#(record.path)"]"#)
    defer { repository.remove() }
    #expect(index.looks.count == 3)
    #expect(capture.text.contains("Warning: the Swift Package Index did not show 1.3.0 after 3 looks."))
    #expect(capture.text.contains("Released 1.3.0."))
    #expect(try String(contentsOf: record, encoding: .utf8) == "not-visible\n")
  }

  @Test func doesNothingWhenNotConfigured() throws {
    let repository = try repository(enabled: false)
    defer { repository.remove() }
    let index = FakeIndex()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: FakeHost(), index: index)
    try workflow.run(bump: nil, date: date, dryRun: false)
    #expect(index.submissions.isEmpty)
  }

  @Test func doesNotWaitForAVersionThatTheIndexPageDoesNotShow() throws {
    let repository = try TestRepository(
      configuration: #"{ "destinations": ["github", "swift-package-index"], "branches": ["master", "1-2-stable"] }"#)
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    // A maintenance release, while the main branch is at 2.0.0, which the page shows instead.
    try repository.gitWork("branch", "--quiet", "1-2-stable")
    try repository.write("feature.txt", "new")
    try repository.commit("A feature for 2.0.0")
    try repository.gitWork("tag", "2.0.0")
    try repository.gitWork("push", "--quiet", "origin", "2.0.0")
    try repository.gitWork("checkout", "--quiet", "1-2-stable")
    try repository.gitWork("push", "--quiet", "--set-upstream", "origin", "1-2-stable")
    let index = FakeIndex()
    index.status = .indexed
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: FakeHost(), index: index,
      report: capture.reporter)
    try workflow.run(bump: nil, date: date, dryRun: false)
    #expect(index.looks.isEmpty)
    #expect(capture.text.contains("The Swift Package Index page shows the newest versions, so it is not checked for 1.3.0."))
  }

  @Test func waitsForAReleaseThatOnlyAPrereleaseExceeds() throws {
    let repository = try TestRepository(
      configuration: #"{ "destinations": ["github", "swift-package-index"], "branches": ["master", "next"] }"#)
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    // A prerelease of the next major version, which the page shows next to the latest release.
    let later = try repository.gitWork("commit-tree", "HEAD^{tree}", "-m", "Next major")
    try repository.gitWork("push", "--quiet", "origin", "\(later):refs/tags/2.0.0-beta.1")
    let index = FakeIndex()
    index.status = .indexed
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: FakeHost(), index: index)
    try workflow.run(bump: nil, date: date, dryRun: false)
    #expect(index.looks == ["1.3.0"])
  }

  @Test(arguments: [
    (PackageIndexStatus.listed, "", "pending"), (PackageIndexStatus.unknown, "", "pending"),
    (PackageIndexStatus.indexed, #", "tag-prefix": "release-""#, "pending"),
  ])
  func saysThatTheIndexWasNotChecked(_ status: PackageIndexStatus, _ extra: String, _ expected: String) throws {
    let record = FileManager.default.temporaryDirectory.appendingPathComponent("spr-verification-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: record) }
    let repository = try TestRepository(
      configuration:
        #"{ "destinations": ["github", "swift-package-index"], "success-command": ["sh", "-c", "echo $SPR_VERIFICATION > \"$0\"", "\#(record.path)"]\#(extra) }"#,
      tags: extra.isEmpty ? ["1.2.0"] : ["release-1.2.0"])
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let index = FakeIndex()
    index.status = status
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: FakeHost(), index: index)
    try workflow.run(bump: nil, date: date, dryRun: false)
    #expect(index.looks.isEmpty)
    #expect(try String(contentsOf: record, encoding: .utf8) == "\(expected)\n")
  }

  @Test func startsNoNextVersionWhenDisabled() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [], "next-version": "disabled" }"#)
    defer { repository.remove() }
    let changelog = try repository.read("CHANGELOG.md")
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: nil)
    try workflow.run(bump: nil, date: date, dryRun: false)
    #expect(try repository.gitWork("log", "-1", "--format=%s") == "Release 1.3.0")
    #expect(try repository.gitWork("rev-parse", "origin/master") == repository.gitWork("rev-parse", "1.3.0^{commit}"))
    let released = try repository.read("CHANGELOG.md")
    #expect(released != changelog)
    #expect(!released.contains("(Next)"))
    // Running again finds nothing to finish.
    #expect(throws: ReleaseError.self) { try workflow.run(bump: nil, date: date, dryRun: false) }
    #expect(try repository.gitWork("log", "-1", "--format=%s") == "Release 1.3.0")
  }

  @Test func buildsAChannelAfterAReleaseWithoutANextVersion() throws {
    let repository = try TestRepository(
      configuration: #"{ "destinations": [], "next-version": "disabled", "channels": { "next": { "destinations": [] } } }"#)
    defer { repository.remove() }
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: nil)
    try workflow.run(bump: nil, date: date, dryRun: false)
    let plan = try workflow.run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(plan.version.description == "1.3.1-next.1")
    #expect(plan.notes == "No changes in CHANGELOG.md since 1.3.0.")
  }

  private func floatingWorkflow(_ repository: TestRepository) throws -> ReleaseWorkflow {
    ReleaseWorkflow(root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: nil)
  }

  private func commit(of tag: String, in repository: TestRepository) throws -> String {
    try repository.gitWork("ls-remote", "origin", "refs/tags/\(tag)^{}", "refs/tags/\(tag)")
      .split(separator: "\n").last.map { String($0.prefix(40)) } ?? ""
  }

  @Test func movesFloatingTagsToEachRelease() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [], "floating-tags": ["major", "minor"] }"#)
    defer { repository.remove() }
    let workflow = try floatingWorkflow(repository)
    // 1.3.0 starts both lines.
    try workflow.run(bump: nil, date: date, dryRun: false)
    let first = try commit(of: "1.3.0", in: repository)
    #expect(try repository.gitWork("ls-remote", "origin", "refs/tags/v1").hasPrefix(first))
    #expect(try repository.gitWork("ls-remote", "origin", "refs/tags/v1.3").hasPrefix(first))
    try repository.write(
      "CHANGELOG.md",
      try repository.read("CHANGELOG.md").replacingOccurrences(
        of: "- Your contribution here.", with: "- A fix."))
    try repository.gitWork("commit", "--quiet", "-am", "Fix")
    try repository.gitWork("push", "--quiet")
    try workflow.run(bump: nil, date: date, dryRun: false)
    let second = try commit(of: "1.3.1", in: repository)
    #expect(try repository.gitWork("ls-remote", "origin", "refs/tags/v1").hasPrefix(second))
    #expect(try repository.gitWork("ls-remote", "origin", "refs/tags/v1.3").hasPrefix(second))
  }

  @Test func movesNoMinorTagWithoutItsFirstRelease() throws {
    let repository = try TestRepository(
      configuration: #"{ "destinations": [], "floating-tags": ["major", "minor"] }"#, tags: ["1.2.0"])
    defer { repository.remove() }
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: nil,
      report: capture.reporter)
    try workflow.run(bump: .exact(Version(major: 2, minor: 1, patch: 3)), date: date, dryRun: false)
    #expect(try !repository.gitWork("ls-remote", "origin", "refs/tags/v2").isEmpty)
    #expect(try repository.gitWork("ls-remote", "origin", "refs/tags/v2.1").isEmpty)
    #expect(capture.text.contains("v2.1 is not moved"))
  }

  @Test func leavesAFloatingTagThatItDidNotSet() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [], "floating-tags": ["major"] }"#)
    defer { repository.remove() }
    let other = try repository.gitWork("commit-tree", "HEAD^{tree}", "-m", "Elsewhere")
    try repository.gitWork("push", "--quiet", "origin", "\(other):refs/tags/v1")
    let head = try repository.gitWork("rev-parse", "HEAD")
    #expect(throws: ReleaseError.self) { try floatingWorkflow(repository).run(bump: nil, date: date, dryRun: false) }
    #expect(try repository.gitWork("rev-parse", "HEAD") == head)
    #expect(try repository.gitWork("ls-remote", "origin", "refs/tags/v1").hasPrefix(other))
  }

  @Test func finishesMovingFloatingTags() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [], "floating-tags": ["major"] }"#)
    defer { repository.remove() }
    let workflow = try floatingWorkflow(repository)
    try workflow.run(bump: nil, date: date, dryRun: false)
    // As when the run stopped after pushing the release tag.
    try repository.gitWork("push", "--quiet", "origin", ":refs/tags/v1")
    try workflow.run(bump: .exact(Version(major: 1, minor: 3, patch: 0)), date: date, dryRun: false)
    #expect(try repository.gitWork("ls-remote", "origin", "refs/tags/v1").hasPrefix(try commit(of: "1.3.0", in: repository)))
  }

  @Test func neverFailsAPublishedRelease() throws {
    let repository = try repository()
    defer { repository.remove() }
    let index = FakeIndex()
    index.failure = ReleaseError("offline")
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: FakeHost(), index: index,
      report: capture.reporter)
    try workflow.run(bump: nil, date: date, dryRun: false)
    #expect(capture.text.contains("Warning: the Swift Package Index step failed: offline"))
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") != nil)
  }

  @Test func offersAPrefilledLinkWhenSubmittingFails() throws {
    let repository = try repository()
    defer { repository.remove() }
    let index = FakeIndex()
    index.submitFailure = ReleaseError("Resource not accessible by integration")
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: FakeHost(), index: index,
      report: capture.reporter)
    try workflow.run(bump: nil, date: date, dryRun: false)
    #expect(
      capture.text.contains(
        "Warning: could not ask the Swift Package Index to list https://github.com/example/example.git: Resource not accessible by integration"
      ))
    #expect(
      capture.text.contains(
        "List it once by hand, with the form filled in: https://github.com/SwiftPackageIndex/PackageList/issues/new?template=add_package.yml"
      ))
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") != nil)
  }

  @Test func warnsWithoutAClient() throws {
    let repository = try repository()
    defer { repository.remove() }
    let capture = Capture()
    try repository.workflow(capture: capture).run(bump: nil, date: date, dryRun: false)
    #expect(capture.text.contains("Warning: the swift-package-index destination is configured but there is no client for it."))
  }

  @Test func warnsForARemoteThatIsNotOnGitHub() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": ["github", "swift-package-index"] }"#)
    defer { repository.remove() }
    let index = FakeIndex()
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: FakeHost(), index: index,
      report: capture.reporter)
    try workflow.run(bump: nil, date: date, dryRun: false)
    #expect(index.submissions.isEmpty)
    #expect(capture.text.contains("Warning: origin is not a GitHub repository"))
  }

  @Test func aDryRunSaysWhatWouldHappen() throws {
    let repository = try repository()
    defer { repository.remove() }
    let index = FakeIndex()
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: FakeHost(), index: index,
      report: capture.reporter)
    try workflow.run(bump: nil, date: date, dryRun: true)
    #expect(index.submissions.isEmpty)
    #expect(capture.text.contains("After the release, the package would be checked on the Swift Package Index"))
  }
}

/// A release notes generator that records what it was asked, and can be told to fail or to say nothing.
final class FakeNotes: ReleaseNotesProvider, @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [ReleaseNotesRequest] = []
  var text = "## What's Changed\n* Added a thing by @dev in https://github.com/example/example/pull/2"
  var failure: ReleaseError?

  var requests: [ReleaseNotesRequest] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  func notes(for request: ReleaseNotesRequest) throws -> String {
    lock.lock()
    storage.append(request)
    lock.unlock()
    if let failure { throw failure }
    return text
  }
}

@Suite struct GitHubReleaseNotesWorkflowTests {
  let date = "2026/12/15"

  static let configuration = """
    {
      "changelog-format": "github-release-notes",
      "version-references": [{ "file": "X.podspec", "pattern": "s\\\\.version = \\"([^\\"]+)\\"" }],
      "release-references": [{ "file": "README.md", "pattern": "from: \\"([^\\"]+)\\"" }]
    }
    """

  private func repository(configuration: String = GitHubReleaseNotesWorkflowTests.configuration, tags: [String] = ["1.2.0"]) throws
    -> TestRepository
  {
    try TestRepository(files: ReleaseWorkflowTests.files, configuration: configuration, tags: tags)
  }

  private func workflow(_ repository: TestRepository, notes: FakeNotes?, host: FakeHost = FakeHost(), capture: Capture = Capture()) throws
    -> ReleaseWorkflow
  {
    ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: host,
      releaseNotes: notes, report: capture.reporter)
  }

  @Test func releasesWithGeneratedNotesAndNoChangelog() throws {
    let repository = try repository()
    defer { repository.remove() }
    let source = try repository.git.head()
    let changelog = try repository.read("CHANGELOG.md")
    let notes = FakeNotes()
    let host = FakeHost()
    let capture = Capture()
    let plan = try workflow(repository, notes: notes, host: host, capture: capture).run(bump: .minor, date: date, dryRun: false)

    #expect(plan.version == Version(major: 1, minor: 3, patch: 0))
    #expect(plan.notes == notes.text)
    // Asked once, for the new tag, from the commit that was checked out, after the previous release.
    #expect(
      notes.requests == [
        ReleaseNotesRequest(version: Version(major: 1, minor: 3, patch: 0), tag: "1.3.0", commit: source, previousTag: "1.2.0")
      ])
    // The GitHub Release has exactly the generated text, which the log shows too, for recovery.
    #expect(host.releases == [FakeHost.Release(tag: "1.3.0", title: "1.3.0", notes: notes.text)])
    // The tag keeps the generated notes, which RELEASING reads back to finish a release.
    #expect(try repository.gitRemote("tag", "--list", "--format=%(contents:body)", "1.3.0") == notes.text)
    #expect(capture.lines.contains(notes.text))

    // The release commit changes only the references, and the changelog is never touched.
    #expect(
      try repository.gitRemote("log", "--format=%s", "-3", "master")
        == "Preparing next development iteration, 1.3.1.\nRelease 1.3.0\nInitial commit")
    #expect(try repository.gitRemote("diff", "--name-only", "\(source)", "1.3.0") == "README.md\nX.podspec")
    #expect(try repository.gitRemote("diff", "--name-only", "1.3.0", "master") == "X.podspec")
    #expect(try repository.read("CHANGELOG.md") == changelog)
    #expect(try repository.read("X.podspec") == "s.version = \"1.3.1\"\n")
    #expect(capture.text.contains("Updated README.md, X.podspec."))
    #expect(try repository.git.isClean())
  }

  @Test func tagsTheCheckedOutCommitWhenNothingChanges() throws {
    let repository = try repository(configuration: #"{ "changelog-format": "github-release-notes" }"#)
    defer { repository.remove() }
    let source = try repository.git.head()
    let notes = FakeNotes()
    let host = FakeHost()
    let capture = Capture()
    try workflow(repository, notes: notes, host: host, capture: capture).run(bump: .patch, date: date, dryRun: false)
    #expect(try repository.gitRemote("rev-parse", "master") == source)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.2.1") == source)
    #expect(host.releases.map(\.notes) == [notes.text])
    #expect(notes.requests.count == 1)
    #expect(capture.text.contains("Tagged \(source.prefix(7)) as 1.2.1."))
    #expect(!capture.text.contains("Started"))
    #expect(capture.text.contains("Released 1.2.1."))
  }

  @Test func endsWithTheReleaseCommitWithoutVersionReferences() throws {
    let repository = try repository(
      configuration: """
        {
          "changelog-format": "github-release-notes",
          "release-references": [{ "file": "README.md", "pattern": "from: \\"([^\\"]+)\\"" }]
        }
        """)
    defer { repository.remove() }
    let capture = Capture()
    try workflow(repository, notes: FakeNotes(), capture: capture).run(bump: .minor, date: date, dryRun: false)
    #expect(try repository.gitRemote("log", "--format=%s", "-2", "master") == "Release 1.3.0\nInitial commit")
    #expect(try repository.gitRemote("rev-parse", "master") == repository.git.remoteTag(remote: "origin", tag: "1.3.0"))
    #expect(try repository.gitRemote("show", "1.3.0:README.md").contains("from: \"1.3.0\""))
    #expect(!capture.text.contains("Started"))
    #expect(capture.text.contains("Verified the tag, the branch, and the GitHub Release."))
  }

  @Test func releasesAPatchFromAMaintenanceBranch() throws {
    let repository = try repository(
      configuration: #"{ "changelog-format": "github-release-notes", "branches": ["master", "1-2-stable"] }"#)
    defer { repository.remove() }
    try repository.gitWork("branch", "--quiet", "1-2-stable")
    try repository.write("feature.txt", "new")
    try repository.commit("A feature for 2.0.0")
    try repository.gitWork("tag", "2.0.0")
    try repository.gitWork("push", "--quiet", "origin", "2.0.0")
    try repository.gitWork("checkout", "--quiet", "1-2-stable")
    try repository.write("fix.txt", "fixed")
    try repository.gitWork("add", "fix.txt")
    try repository.gitWork("commit", "--quiet", "-m", "Fixed a thing")
    try repository.gitWork("push", "--quiet", "--set-upstream", "origin", "1-2-stable")
    let source = try repository.git.head()
    let notes = FakeNotes()
    let host = FakeHost()
    try workflow(repository, notes: notes, host: host).run(bump: .patch, date: date, dryRun: false)
    #expect(
      notes.requests == [
        ReleaseNotesRequest(version: Version(major: 1, minor: 2, patch: 1), tag: "1.2.1", commit: source, previousTag: "1.2.0")
      ])
    #expect(host.releases == [FakeHost.Release(tag: "1.2.1", title: "1.2.1", notes: notes.text, latest: false)])
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.2.1") == source)
  }

  @Test func usesTheHighestReleaseInTheHistoryAsTheBaseline() throws {
    let repository = try repository(
      configuration: #"{ "changelog-format": "github-release-notes", "tag-prefix": "v" }"#, tags: ["v1.1.0", "v1.2.0", "v2.0.0.beta"])
    defer { repository.remove() }
    // A higher release on a branch that is not merged is not part of this history.
    try repository.gitWork("checkout", "--quiet", "-b", "elsewhere")
    try repository.write("elsewhere.txt", "x")
    try repository.gitWork("add", "elsewhere.txt")
    try repository.gitWork("commit", "--quiet", "-m", "Elsewhere")
    try repository.gitWork("tag", "v1.5.0")
    try repository.gitWork("checkout", "--quiet", "master")
    let notes = FakeNotes()
    let plan = try workflow(repository, notes: notes).plan(bump: .exact(Version(major: 2, minor: 0, patch: 0)), date: date)
    #expect(plan.latest == Version(major: 1, minor: 2, patch: 0))
    #expect(notes.requests.map(\.previousTag) == ["v1.2.0"])
    #expect(notes.requests.map(\.tag) == ["v2.0.0"])
  }

  @Test func startsTheNotesOfAFinalReleaseAtItsPrerelease() throws {
    let repository = try repository(tags: ["1.2.0", "1.3.0-rc.1"])
    defer { repository.remove() }
    let notes = FakeNotes()
    _ = try workflow(repository, notes: notes).plan(bump: .minor, date: date)
    #expect(notes.requests.map(\.previousTag) == ["1.3.0-rc.1"])
    #expect(notes.requests.map(\.tag) == ["1.3.0"])
  }

  @Test func sendsNoBaselineForTheFirstRelease() throws {
    let repository = try repository(tags: [])
    defer { repository.remove() }
    let notes = FakeNotes()
    _ = try workflow(repository, notes: notes).plan(bump: .exact(Version(major: 1, minor: 0, patch: 0)), date: date)
    #expect(notes.requests.map(\.previousTag) == [nil])
  }

  @Test func aDryRunPrintsTheGeneratedNotesAndChangesNothing() throws {
    let repository = try repository()
    defer { repository.remove() }
    let head = try repository.git.head()
    let notes = FakeNotes()
    let capture = Capture()
    try workflow(repository, notes: notes, capture: capture).run(bump: .minor, date: date, dryRun: true)
    #expect(notes.requests.count == 1)
    #expect(capture.lines.last == notes.text)
    #expect(try repository.git.head() == head)
    #expect(try repository.git.isClean())
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") == nil)
  }

  @Test func requiresAVersionArgument() throws {
    let repository = try repository()
    defer { repository.remove() }
    let notes = FakeNotes()
    #expect(
      throws: ReleaseError(
        "Give major, minor, patch, or a version, since the github-release-notes changelog format has no changelog heading.")
    ) {
      try workflow(repository, notes: notes).plan(bump: nil, date: date)
    }
    #expect(notes.requests.isEmpty)
  }

  @Test func asksOnlyAfterEveryCheckPassed() throws {
    let repository = try repository()
    defer { repository.remove() }
    try repository.write("untracked.txt", "x")
    let notes = FakeNotes()
    #expect(throws: ReleaseError("The checkout has uncommitted changes (1 path):\n  ?? untracked.txt")) {
      try workflow(repository, notes: notes).plan(bump: .minor, date: date)
    }
    #expect(notes.requests.isEmpty)
  }

  @Test func requiresAGenerator() throws {
    let repository = try repository()
    defer { repository.remove() }
    #expect(
      throws: ReleaseError("The github-release-notes changelog format is configured but there is nothing to generate the notes.")
    ) {
      try workflow(repository, notes: nil).plan(bump: .minor, date: date)
    }
  }

  @Test func stopsBeforeAnyChangeWhenGenerationFails() throws {
    let repository = try repository()
    defer { repository.remove() }
    let head = try repository.git.head()
    let notes = FakeNotes()
    notes.failure = ReleaseError("GitHub could not generate the release notes.")
    let host = FakeHost()
    #expect(throws: ReleaseError("GitHub could not generate the release notes.")) {
      try workflow(repository, notes: notes, host: host).run(bump: .minor, date: date, dryRun: false)
    }
    #expect(try repository.git.head() == head)
    #expect(try repository.git.isClean())
    #expect(try !repository.git.localTagExists("1.3.0"))
    #expect(host.releases.isEmpty)
  }

  @Test(arguments: ["", " \n\n "])
  func rejectsEmptyGeneratedNotes(_ text: String) throws {
    let repository = try repository()
    defer { repository.remove() }
    let notes = FakeNotes()
    notes.text = text
    #expect(throws: ReleaseError("The generated release notes for 1.3.0 are empty.")) {
      try workflow(repository, notes: notes).run(bump: .minor, date: date, dryRun: false)
    }
    #expect(try !repository.git.localTagExists("1.3.0"))
  }

  @Test func keepsTheNotesItPrintedWhenTheGitHubReleaseFails() throws {
    let repository = try repository()
    defer { repository.remove() }
    let notes = FakeNotes()
    let host = FakeHost()
    host.failToCreate = true
    let capture = Capture()
    let error = thrownError {
      try workflow(repository, notes: notes, host: host, capture: capture).run(bump: .minor, date: date, dryRun: false)
    }
    #expect(error?.message.contains("run spr release 1.3.0 to finish the release") == true)
    // The tag is public, and the log holds the exact notes to finish the release with, without asking GitHub again.
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") != nil)
    let printed = try #require(capture.lines.firstIndex(of: "Generated the release notes:"))
    #expect(capture.lines[printed + 1] == notes.text)
    #expect(notes.requests.count == 1)
  }

  @Test func ignoresAGeneratorForAChangelogFile() throws {
    let repository = try TestRepository(files: ReleaseWorkflowTests.files, configuration: ReleaseWorkflowTests.configuration)
    defer { repository.remove() }
    let notes = FakeNotes()
    let plan = try workflow(repository, notes: notes).plan(bump: nil, date: date)
    #expect(plan.notes == "- Added a thing.")
    #expect(notes.requests.isEmpty)
  }
}

@Suite struct CallbackTests {
  let date = "2026/12/15"

  /// A repository whose callbacks write their directory and `SPR_` variables to a file outside the checkout.
  private func repository(extra: String = "") throws -> (TestRepository, URL) {
    let record = FileManager.default.temporaryDirectory.appendingPathComponent("spr-callback-\(UUID().uuidString)")
    let command = #"["sh", "-c", "{ echo \"PWD=$(pwd -P)\"; env | grep '^SPR_'; } > \"$0\"", "\#(record.path)"]"#
    let repository = try TestRepository(configuration: #"{ "success-command": \#(command), "failure-command": \#(command)\#(extra) }"#)
    return (repository, record)
  }

  /// The documented variables a callback saw, and the directory it ran in, which is checked to be the package root.
  private func variables(_ record: URL, root: URL) throws -> [String: String] {
    let text = try String(contentsOf: record, encoding: .utf8)
    try FileManager.default.removeItem(at: record)
    var result: [String: String] = [:]
    for line in text.split(separator: "\n") {
      let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
      result[parts[0]] = parts.count > 1 ? parts[1] : ""
    }
    // Compared with the shell's own physical path, since macOS reaches temporary directories through a symbolic link.
    let expected = try ProcessRunner().output("pwd", ["-P"], in: root)
    #expect(result["PWD"] == expected)
    let documented = [
      "SPR_STATUS", "SPR_RELEASE_VERSION", "SPR_TAG", "SPR_RELEASE_COMMIT", "SPR_ERROR", "SPR_VERIFICATION", "SPR_NEXT_VERSION",
      "SPR_CHANNEL",
    ]
    return result.filter { documented.contains($0.key) }
  }

  @Test func runsTheSuccessCommandAfterTheRelease() throws {
    let (repository, record) = try repository()
    defer { repository.remove() }
    let capture = Capture()
    try repository.workflow(capture: capture).run(bump: nil, date: date, dryRun: false)
    let releaseCommit = try #require(try repository.git.remoteTag(remote: "origin", tag: "1.3.0"))
    #expect(
      try variables(record, root: repository.work) == [
        "SPR_STATUS": "success", "SPR_RELEASE_VERSION": "1.3.0", "SPR_TAG": "1.3.0", "SPR_RELEASE_COMMIT": releaseCommit,
        "SPR_ERROR": "", "SPR_VERIFICATION": "verified", "SPR_NEXT_VERSION": "1.3.1", "SPR_CHANNEL": "",
      ])
    // It runs after everything else.
    #expect(capture.lines.last?.hasPrefix("Running sh -c") == true)
  }

  @Test func runsTheFailureCommandWhenACheckFails() throws {
    let (repository, record) = try repository()
    defer { repository.remove() }
    try repository.write("a.txt", "a")
    try repository.commit("Unpushed", push: false)
    let message = "The checkout is not at the tip of origin/master. Push or pull first."
    #expect(throws: ReleaseError(message)) { try repository.workflow().run(bump: nil, date: date, dryRun: false) }
    // Nothing was planned, so there is no version yet.
    #expect(
      try variables(record, root: repository.work) == [
        "SPR_STATUS": "failure", "SPR_RELEASE_VERSION": "", "SPR_TAG": "", "SPR_RELEASE_COMMIT": "", "SPR_ERROR": message,
        "SPR_VERIFICATION": "", "SPR_NEXT_VERSION": "", "SPR_CHANNEL": "",
      ])
  }

  @Test func tellsTheFailureCommandTheVersionWhenValidationFails() throws {
    let (repository, record) = try repository(extra: #", "validation": [["false"]]"#)
    defer { repository.remove() }
    let error = thrownError { try repository.workflow().run(bump: nil, date: date, dryRun: false) }
    #expect(
      try variables(record, root: repository.work) == [
        "SPR_STATUS": "failure", "SPR_RELEASE_VERSION": "1.3.0", "SPR_TAG": "1.3.0", "SPR_RELEASE_COMMIT": "",
        "SPR_ERROR": error?.message ?? "", "SPR_VERIFICATION": "", "SPR_NEXT_VERSION": "1.3.1", "SPR_CHANNEL": "",
      ])
  }

  @Test func tellsTheFailureCommandWhatWasReleased() throws {
    let (repository, record) = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    host.failToCreate = true
    let error = thrownError { try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false) }
    let variables = try variables(record, root: repository.work)
    let releaseCommit = try repository.git.remoteTag(remote: "origin", tag: "1.3.0")
    #expect(variables["SPR_STATUS"] == "failure")
    #expect(variables["SPR_RELEASE_VERSION"] == "1.3.0")
    #expect(variables["SPR_RELEASE_COMMIT"] == releaseCommit)
    #expect(variables["SPR_ERROR"] == error?.message)
  }

  @Test func leavesOutAReleaseCommitThatWasUndone() throws {
    let (repository, record) = try repository()
    defer { repository.remove() }
    let runner = SelectiveRunner(failing: { $0.starts(with: ["git", "tag", "--annotate"]) })
    #expect(throws: ReleaseError.self) { try repository.workflow(runner: runner).run(bump: nil, date: date, dryRun: false) }
    let variables = try variables(record, root: repository.work)
    #expect(variables["SPR_RELEASE_VERSION"] == "1.3.0")
    #expect(variables["SPR_RELEASE_COMMIT"] == "")
  }

  @Test func keepsTheReleaseErrorWhenTheFailureCommandFails() throws {
    let repository = try TestRepository(configuration: #"{ "failure-command": ["sh", "-c", "echo unreachable >&2; exit 3"] }"#)
    defer { repository.remove() }
    try repository.write("untracked.txt", "x")
    let capture = Capture()
    #expect(throws: ReleaseError("The checkout has uncommitted changes (1 path):\n  ?? untracked.txt")) {
      try repository.workflow(capture: capture).run(bump: nil, date: date, dryRun: false)
    }
    #expect(
      capture.text.contains("Warning: the failure command failed: sh -c echo unreachable >&2; exit 3 failed with status 3: unreachable"))
  }

  @Test func keepsAnErrorThatIsNotAReleaseError() throws {
    struct Broken: Error {}
    struct BrokenNotes: ReleaseNotesProvider {
      func notes(for request: ReleaseNotesRequest) throws -> String { throw Broken() }
    }
    let (repository, record) = try repository(extra: #", "changelog-format": "github-release-notes""#)
    defer { repository.remove() }
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: FakeHost(),
      releaseNotes: BrokenNotes())
    #expect(throws: Broken.self) { try workflow.run(bump: .minor, date: date, dryRun: false) }
    #expect(try variables(record, root: repository.work)["SPR_ERROR"]?.isEmpty == false)
  }

  @Test func failsWhenTheSuccessCommandFailsAfterTheRelease() throws {
    let repository = try TestRepository(
      configuration: #"{ "success-command": ["sh", "-c", "exit 2"], "failure-command": ["sh", "-c", "exit 9"] }"#)
    defer { repository.remove() }
    let capture = Capture()
    #expect(throws: ReleaseError("Released 1.3.0, but the success command failed: sh -c exit 2 failed with status 2.")) {
      try repository.workflow(capture: capture).run(bump: nil, date: date, dryRun: false)
    }
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") != nil)
    // The release itself succeeded, so the failure command does not run.
    #expect(!capture.text.contains("exit 9"))
  }

  @Test func aDryRunRunsNeither() throws {
    let (repository, record) = try repository()
    defer { repository.remove() }
    let capture = Capture()
    try repository.workflow(capture: capture).run(bump: nil, date: date, dryRun: true)
    #expect(!FileManager.default.fileExists(atPath: record.path))
    #expect(capture.text.contains("After the release, sh -c"))
    #expect(capture.text.contains("would run."))
  }

  @Test func aFailedDryRunDoesNotRunTheFailureCommand() throws {
    let (repository, record) = try repository()
    defer { repository.remove() }
    try repository.write("untracked.txt", "x")
    #expect(throws: ReleaseError.self) { try repository.workflow().run(bump: nil, date: date, dryRun: true) }
    #expect(!FileManager.default.fileExists(atPath: record.path))
  }
}

@Suite struct SemanticWorkflowTests {
  let date = "2026/12/15"

  /// A repository with the semantic workflow, a released 1.2.0 or the given tags, and the commits on top, all pushed.
  private func repository(
    _ messages: [String], configuration: String = #"{ "workflow": "semantic" }"#, tags: [String] = ["1.2.0"]
  ) throws -> TestRepository {
    let repository = try TestRepository(configuration: configuration, tags: tags)
    for (index, message) in messages.enumerated() {
      try repository.write("file\(index).txt", message)
      try repository.commit(message)
    }
    return repository
  }

  @Test func releasesTheVersionTheCommitsCallFor() throws {
    let repository = try repository(["fix: read tabs", "feat(cli): add --json", "docs: explain"])
    defer { repository.remove() }
    let changelog = try repository.read("CHANGELOG.md")
    let host = FakeHost()
    let plan = try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false)
    #expect(plan.version == Version(major: 1, minor: 3, patch: 0))
    let fix = try repository.gitWork("rev-parse", "--short=7", "HEAD~2")
    let feat = try repository.gitWork("rev-parse", "--short=7", "HEAD~1")
    let docs = try repository.gitWork("rev-parse", "--short=7", "HEAD")
    let notes = """
      ### Features

      - **cli:** add --json (\(feat))

      ### Bug Fixes

      - read tabs (\(fix))

      ### Other Changes

      - explain (\(docs))
      """
    #expect(plan.notes == notes)
    #expect(host.releases == [FakeHost.Release(tag: "1.3.0", title: "1.3.0", notes: notes)])
    // No changelog is read or written, and with nothing that carries the version, the checked out commit is tagged.
    #expect(try repository.read("CHANGELOG.md") == changelog)
    let master = try repository.gitRemote("rev-parse", "master")
    #expect(try repository.gitRemote("rev-list", "-n", "1", "1.3.0") == master)
    #expect(try repository.gitRemote("tag", "--list", "--format=%(contents:body)", "1.3.0") == notes)
  }

  @Test(arguments: [
    ("1.2.0", "feat!: change the format", "2.0.0"),
    ("0.4.2", "fix: x\n\nBREAKING CHANGE: renamed", "1.0.0"),
    ("1.2.0", "perf: faster", "1.2.1"),
    ("1.2.0", "Revert \"feat: old\"\n\nThis reverts commit 1234567.", "1.2.1"),
  ])
  func choosesTheVersion(_ tag: String, _ message: String, _ expected: String) throws {
    let repository = try repository([message], tags: [tag])
    defer { repository.remove() }
    #expect(try repository.workflow().plan(bump: nil, date: date).version.description == expected)
  }

  @Test func releasesAFirstVersionAsOneZeroZero() throws {
    let repository = try repository(["feat: start"], tags: [])
    defer { repository.remove() }
    let plan = try repository.workflow().plan(bump: nil, date: date)
    #expect(plan.version == Version(major: 1, minor: 0, patch: 0))
    // The whole history counts, including the initial commit.
    #expect(plan.notes.contains("- start ("))
    #expect(plan.notes.contains("- Initial commit ("))
  }

  @Test func stopsWithoutACommitThatReleases() throws {
    let repository = try repository(["docs: explain", "chore: tidy"])
    defer { repository.remove() }
    let head = try repository.git.head()
    #expect(
      throws: ReleaseError(
        "No commit since 1.2.0 is a feat, a fix, a perf, a revert, or a breaking change, so there is nothing to release. Give major, minor, patch, or a version to release anyway."
      )
    ) { try repository.workflow().run(bump: nil, date: date, dryRun: false) }
    #expect(try repository.git.head() == head)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.2.1") == nil)
  }

  @Test func cancelsARevertedFeature() throws {
    let repository = try repository(["feat: try something"])
    defer { repository.remove() }
    let feature = try repository.git.head()
    try repository.write("file0.txt", "undone")
    try repository.commit("Revert \"feat: try something\"\n\nThis reverts commit \(feature).")
    #expect(
      throws: ReleaseError(
        "No commit since 1.2.0 is a feat, a fix, a perf, a revert, or a breaking change, so there is nothing to release. Give major, minor, patch, or a version to release anyway."
      )
    ) { try repository.workflow().plan(bump: nil, date: date) }
    // A version given anyway says that nothing changed.
    #expect(try repository.workflow().plan(bump: .patch, date: date).notes == "No changes since 1.2.0.")
  }

  @Test func anArgumentOverridesTheCommits() throws {
    let repository = try repository(["docs: explain"])
    defer { repository.remove() }
    let plan = try repository.workflow().plan(bump: .patch, date: date)
    #expect(plan.version == Version(major: 1, minor: 2, patch: 1))
    #expect(plan.notes.hasPrefix("### Other Changes\n\n- explain ("))
  }

  @Test func writesNotesForAnExactVersionWithoutCommits() throws {
    let repository = try repository([])
    defer { repository.remove() }
    let plan = try repository.workflow().plan(bump: .exact(Version(major: 1, minor: 2, patch: 1)), date: date)
    #expect(plan.notes == "No changes since 1.2.0.")
  }

  @Test func countsOnlyTheTagsInTheHistory() throws {
    let repository = try repository(["feat: new"], configuration: #"{ "workflow": "semantic", "tag-prefix": "v" }"#, tags: ["v1.2.0"])
    defer { repository.remove() }
    // A tag on a commit that is not in the history of the release does not become the baseline.
    let other = try repository.clone()
    try repository.git(in: other, "checkout", "--quiet", "-b", "side", "v1.2.0")
    try repository.git(in: other, "commit", "--quiet", "--allow-empty", "-m", "Side")
    try repository.git(in: other, "tag", "v1.2.9")
    try repository.git(in: other, "push", "--quiet", "origin", "v1.2.9")
    try repository.gitWork("fetch", "--quiet", "--tags")
    let plan = try repository.workflow().plan(bump: nil, date: date)
    #expect(plan.tag == "v1.3.0")
    #expect(plan.notes.contains("- new ("))
    #expect(!plan.notes.contains("Initial commit"))
  }

  @Test func comparesWithTheReleaseInTheHistory() throws {
    let repository = try repository(["fix: x"])
    defer { repository.remove() }
    // A higher release on another line does not stop a release from this one.
    let other = try repository.clone()
    try repository.git(in: other, "checkout", "--quiet", "-b", "side", "1.2.0")
    try repository.git(in: other, "commit", "--quiet", "--allow-empty", "-m", "Side")
    try repository.git(in: other, "tag", "1.5.0")
    try repository.git(in: other, "push", "--quiet", "origin", "1.5.0")
    try repository.gitWork("fetch", "--quiet", "--tags")
    let plan = try repository.workflow().plan(bump: nil, date: date)
    #expect(plan.latest == Version(major: 1, minor: 2, patch: 0))
    #expect(plan.version == Version(major: 1, minor: 2, patch: 1))
  }

  @Test func startsTheNextPatchVersionInVersionReferencesWhenAsked() throws {
    let repository = try repository(
      ["feat: new"],
      configuration:
        #"{ "workflow": "semantic", "next-version": "patch", "version-references": [{ "file": "X.podspec", "pattern": "s\\.version = \"([^\"]+)\"" }] }"#
    )
    defer { repository.remove() }
    try repository.write("X.podspec", "s.version = \"1.2.0\"\n")
    try repository.commit("chore: add a podspec")
    let changelog = try repository.read("CHANGELOG.md")
    try repository.workflow().run(bump: nil, date: date, dryRun: false)
    #expect(try repository.gitRemote("show", "1.3.0:X.podspec") == "s.version = \"1.3.0\"")
    #expect(try repository.read("X.podspec") == "s.version = \"1.3.1\"\n")
    #expect(try repository.gitRemote("log", "--format=%s", "-2", "master") == "Preparing next development iteration, 1.3.1.\nRelease 1.3.0")
    #expect(try repository.read("CHANGELOG.md") == changelog)
  }

  @Test func startsNoNextVersionByDefault() throws {
    let repository = try repository(
      ["feat: new"],
      configuration:
        #"{ "workflow": "semantic", "version-references": [{ "file": "X.podspec", "pattern": "s\\.version = \"([^\"]+)\"" }] }"#
    )
    defer { repository.remove() }
    try repository.write("X.podspec", "s.version = \"1.2.0\"\n")
    try repository.commit("chore: add a podspec")
    try repository.workflow().run(bump: nil, date: date, dryRun: false)
    #expect(try repository.read("X.podspec") == "s.version = \"1.3.0\"\n")
    #expect(try repository.gitRemote("log", "--format=%s", "-1", "master") == "Release 1.3.0")
  }

  @Test func needsAFirstVersionToBump() throws {
    let repository = try repository(["feat: start"], tags: [])
    defer { repository.remove() }
    #expect(throws: ReleaseError("There is no release to bump yet. Give the first version, such as 1.0.0.")) {
      try repository.workflow().plan(bump: .minor, date: date)
    }
  }

  @Test func aDryRunPrintsTheNotesAndChangesNothing() throws {
    let repository = try repository(["feat: new"])
    defer { repository.remove() }
    let head = try repository.git.head()
    let capture = Capture()
    try repository.workflow(capture: capture).run(bump: nil, date: date, dryRun: true)
    #expect(capture.lines.last?.hasPrefix("### Features\n\n- new (") == true)
    #expect(try repository.git.head() == head)
    #expect(try !repository.git.localTagExists("1.3.0"))
  }

  @Test func refusesAShallowClone() throws {
    let repository = try repository(["feat: new"])
    defer { repository.remove() }
    let shallow = repository.directory.appendingPathComponent("shallow")
    try repository.git(in: repository.directory, "clone", "--quiet", "--depth=1", "file://\(repository.remote.path)", shallow.path)
    let workflow = ReleaseWorkflow(
      root: shallow, configuration: try Configuration.load(from: shallow), runner: ProcessRunner(), host: FakeHost())
    #expect(
      throws: ReleaseError(
        "The semantic workflow reads the history since the last release, so fetch all of it, not a shallow clone.")
    ) { try workflow.plan(bump: nil, date: date) }
  }
}
