import Foundation
import Testing

@testable import SwiftPackageRelease

/// Releases with `tag-updates` set to `none`, whose tag points at the source commit.
@Suite struct SourceCommitTests {
  private let date = "2026/12/15"
  private let refusal = "\"tag-updates\" is \"none\", which releases the source commit as it is, but "
  private let commitRefusal = "a command or a hook made a commit. If the commit is still on the branch, remove it before running again."
  private let reference = #""release-references": [{"file": "README.md", "pattern": "from: \"([^\"]+)\""}]"#
  private let versionReference = #""version-references": [{"file": "README.md", "pattern": "from: \"([^\"]+)\""}]"#

  private func fixture(_ settings: String = "") throws -> TestRepository {
    try TestRepository(
      changelog: "# Changelog\n\n## 1.3.0 (2026/12/10)\n\n- Added a thing.\n", files: ["README.md": "Use `from: \"1.2.0\"`.\n"],
      configuration:
        #"{"branch-updates": "none", "tag-updates": "none", "channels": {"next": {}}\#(settings.isEmpty ? "" : ", ")\#(settings)}"#)
  }

  /// Releases 1.3.0, or a build of the channel `next`.
  @discardableResult
  private func release(
    _ repository: TestRepository, channel: String? = nil, hooks: LifecycleHooks = LifecycleHooks(), host: FakeHost = FakeHost(),
    dryRun: Bool = false
  ) throws -> ReleasePlan {
    try ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: host, hooks: hooks,
      report: Capture().reporter
    ).run(bump: channel == nil ? .exact(try #require(Version("1.3.0"))) : nil, date: date, dryRun: dryRun, channel: channel)
  }

  private func work(on repository: TestRepository) throws {
    try repository.write("Sources.swift", "// Work.\n")
    try repository.commit("Work")
  }

  private func expectUntouched(_ repository: TestRepository, _ source: String) throws {
    #expect(try repository.git.currentBranch() == "master")
    #expect(try repository.git.head() == source)
    #expect(try repository.gitRemote("tag", "--list") == "1.2.0")
  }

  // MARK: The Tag

  @Test(arguments: [nil, "next"])
  func tagsTheSourceCommit(channel: String?) throws {
    let repository = try fixture()
    defer { repository.remove() }
    try work(on: repository)
    let source = try repository.git.head()

    let plan = try release(repository, channel: channel)

    #expect(plan.tag == (channel == nil ? "1.3.0" : "1.3.0-next.1"))
    #expect(try repository.gitRemote("rev-parse", "\(plan.tag)^{commit}") == source)
    #expect(try repository.gitRemote("rev-parse", "master") == source)
    #expect(try repository.git.currentBranch() == "master")
  }

  @Test func acceptsAReferenceThatHasTheVersion() throws {
    let repository = try fixture(reference)
    defer { repository.remove() }
    try repository.write("README.md", "Use `from: \"1.3.0\"`.\n")
    try repository.commit("Use 1.3.0")
    let source = try repository.git.head()

    try release(repository)

    #expect(try repository.gitRemote("rev-parse", "1.3.0^{commit}") == source)
  }

  @Test func anotherRunFindsTheBuild() throws {
    let repository = try fixture()
    defer { repository.remove() }
    try work(on: repository)
    try release(repository, channel: "next")

    let plan = try release(repository, channel: "next")

    #expect(plan.version.description == "1.3.0-next.1")
    #expect(plan.earlierBuild != nil)
  }

  // MARK: Refused Changes

  @Test(arguments: [nil, "next"], [true, false])
  func aReferenceStopsTheReleaseBeforeAnythingRuns(channel: String?, dryRun: Bool) throws {
    let references = channel == nil ? reference : versionReference
    let repository = try fixture(references + #", "validation": [["touch", "validated"]]"#)
    defer { repository.remove() }
    try work(on: repository)
    let source = try repository.git.head()

    let error = thrownError { try release(repository, channel: channel, dryRun: dryRun) }

    #expect(error?.message == refusal + "the references would change README.md.")
    #expect(!FileManager.default.fileExists(atPath: repository.work.appendingPathComponent("validated").path))
    #expect(try repository.git.changes().isEmpty)
    try expectUntouched(repository, source)
  }

  @Test(arguments: [nil, "next"], [ReleaseStep.prepare, .validate, .build, .tag])
  func aHookThatChangesATrackedFileStopsTheRelease(channel: String?, step: ReleaseStep) throws {
    let repository = try fixture(
      #""assets": ["out.txt"], "package-command": ["touch", "built", "out.txt"], "artifact-check-command": ["true"]"#)
    defer { repository.remove() }
    try repository.write(".gitignore", "built\nout.txt\n")
    try work(on: repository)
    let source = try repository.git.head()
    let hooks = LifecycleHooks().before(step) { context in
      try "changed\n".write(to: context.root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    }

    let error = thrownError { try release(repository, channel: channel, hooks: hooks) }

    #expect(error?.message == refusal + "preparing the release changed README.md.")
    #expect(try repository.git.changes().isEmpty)
    // The hook before the tag runs after the build.
    #expect(FileManager.default.fileExists(atPath: repository.work.appendingPathComponent("built").path) == (step == .tag))
    try expectUntouched(repository, source)
  }

  @Test(arguments: [nil, "next"])
  func onlyAFileThatGitIgnoresCanBeAdded(channel: String?) throws {
    let repository = try fixture()
    defer { repository.remove() }
    try work(on: repository)
    let source = try repository.git.head()
    let hooks = LifecycleHooks().before(.prepare) { context in
      try "{}".write(to: context.root.appendingPathComponent("Package.resolved"), atomically: true, encoding: .utf8)
    }

    #expect(
      thrownError { try release(repository, channel: channel, hooks: hooks) }?.message
        == refusal + "preparing the release changed Package.resolved.")
    try expectUntouched(repository, source)

    try FileManager.default.removeItem(at: repository.work.appendingPathComponent("Package.resolved"))
    try repository.write(".gitignore", "Package.resolved\n")
    try repository.commit("Ignore the resolved versions")
    let plan = try release(repository, channel: channel, hooks: hooks)
    #expect(try repository.gitRemote("rev-parse", "\(plan.tag)^{commit}") == repository.git.head())
  }

  @Test(arguments: [nil, "next"], [ReleaseStep.prepare, .validate, .build, .tag])
  func aHookCannotCommit(channel: String?, step: ReleaseStep) throws {
    let repository = try fixture(#""assets": ["README.md"], "package-command": ["true"], "artifact-check-command": ["true"]"#)
    defer { repository.remove() }
    try work(on: repository)
    let source = try repository.git.head()
    let hooks = LifecycleHooks().before(step) { context in
      try Git(runner: ProcessRunner(), root: context.root).run(
        ["-c", "core.hooksPath=/dev/null", "commit", "--quiet", "--allow-empty", "-m", "Release 1.3.0"])
    }

    // A dry run makes no tag.
    for dryRun in step == .tag ? [false] : [true, false] {
      let error = thrownError { try release(repository, channel: channel, hooks: hooks, dryRun: dryRun) }
      #expect(error?.message == refusal + commitRefusal)
      try expectUntouched(repository, source)
    }
  }

  @Test(arguments: [nil, "next"], ["validation", "package-command"])
  func aCommandCannotCommit(channel: String?, key: String) throws {
    let commit = #"["git", "-c", "core.hooksPath=/dev/null", "commit", "--quiet", "--allow-empty", "-m", "Release 1.3.0"]"#
    let repository = try fixture(
      key == "validation"
        ? #""validation": [\#(commit)]"#
        : #""assets": ["README.md"], "package-command": \#(commit), "artifact-check-command": ["true"]"#)
    defer { repository.remove() }
    try work(on: repository)
    let source = try repository.git.head()

    let error = thrownError { try release(repository, channel: channel) }

    #expect(error?.message == refusal + commitRefusal)
    try expectUntouched(repository, source)
  }

  // MARK: The Version

  @Test(arguments: [(nil, "1.3.0"), ("next", "1.3.0-next.1")] as [(String?, String)])
  func validationHasTheVersion(channel: String?, version: String) throws {
    let repository = try fixture(#""validation": [["sh", "-c", "echo $SPR_RELEASE_VERSION > ../version"]]"#)
    defer { repository.remove() }
    try work(on: repository)

    try release(repository, channel: channel)

    let file = repository.work.deletingLastPathComponent().appendingPathComponent("version")
    #expect(try String(contentsOf: file, encoding: .utf8) == version + "\n")
  }

  @Test func rebuildsAssetsWithTheTimeOfTheSourceCommit() throws {
    let command = #""package-command": ["sh", "-c", "echo $SPR_RELEASE_VERSION $SOURCE_DATE_EPOCH > out.txt"]"#
    let repository = try fixture(#""assets": ["out.txt"], "artifact-check-command": ["true"], "# + command)
    defer { repository.remove() }
    try repository.write(".gitignore", "out.txt\n")
    try repository.gitWork("add", ".gitignore")
    // The subject of a release commit, whose parent would be the source.
    try repository.gitWork("-c", "core.hooksPath=/dev/null", "commit", "--quiet", "--date=2026-01-01T00:00:00Z", "-m", "Release 1.3.0")
    // The source needs another time than its parent.
    try repository.gitWork("rebase", "--quiet", "--committer-date-is-author-date", "--force-rebase", "HEAD^")
    try repository.gitWork("push", "--quiet", "origin", "master")
    let time = try repository.gitWork("log", "-1", "--format=%ct").trimmingCharacters(in: .whitespacesAndNewlines)
    let failing = FakeHost()
    failing.failToCreate = true
    #expect(thrownError { try release(repository, host: failing) } != nil)
    let host = FakeHost()

    try release(repository, host: host)

    #expect(host.assets["1.3.0"]?["out.txt"] == SHA256.hex(Data("1.3.0 \(time)\n".utf8)))
  }
}
