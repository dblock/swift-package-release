import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct LifecycleHooksTests {
  private let date = "2026/12/15"

  private final class Log: @unchecked Sendable {
    var entries: [String] = []
  }

  private func workflow(_ repository: TestRepository, hooks: LifecycleHooks) throws -> ReleaseWorkflow {
    ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: nil, hooks: hooks)
  }

  private func recording(_ log: Log) -> LifecycleHooks {
    ReleaseStep.allCases.reduce(LifecycleHooks()) { hooks, step in
      hooks.before(step) { _ in log.entries.append("before \(step.rawValue)") }
        .after(step) { _ in log.entries.append("after \(step.rawValue)") }
    }.onSuccess { log.entries.append("success \($0.version)") }
      .onFailure { _, _ in log.entries.append("failure") }
  }

  @Test func surroundsTheStepsThatTheReleasePerforms() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [] }"#)
    defer { repository.remove() }
    let log = Log()

    try workflow(repository, hooks: recording(log)).run(bump: nil, date: date, dryRun: false)

    let steps = ["prepare", "validate", "commit", "tag", "push", "next", "verify"]
    #expect(log.entries == steps.flatMap { ["before \($0)", "after \($0)"] } + ["success 1.3.0"])
  }

  @Test func surroundsOnlyWhatADryRunDoes() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [] }"#)
    defer { repository.remove() }
    let log = Log()

    try workflow(repository, hooks: recording(log)).run(bump: nil, date: date, dryRun: true)

    let steps = ["prepare", "validate", "commit"]
    #expect(log.entries == steps.flatMap { ["before \($0)", "after \($0)"] })
  }

  @Test func commitsWhatHooksChange() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [] }"#)
    defer { repository.remove() }
    let hooks = LifecycleHooks().after(.prepare) { context in
      try "\(context.plan.version)\n".write(to: context.root.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
    }.before(.next) { context in
      try "\(context.plan.next)\n".write(to: context.root.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
    }

    try workflow(repository, hooks: hooks).run(bump: nil, date: date, dryRun: false)

    #expect(try repository.gitWork("show", "1.3.0:VERSION") == "1.3.0")
    #expect(try repository.gitWork("show", "origin/master:VERSION") == "1.3.1")
    #expect(try repository.gitWork("status", "--porcelain").isEmpty)
  }

  @Test(arguments: [ReleaseStep.prepare, .validate, .commit, .tag, .push])
  func undoesAReleaseThatAHookStopsBeforeThePush(_ step: ReleaseStep) throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [] }"#)
    defer { repository.remove() }
    let head = try repository.gitWork("rev-parse", "HEAD")
    let log = Log()
    let stop: ReleaseHook = { _ in throw ReleaseError("Stop.") }
    let hooks = (step == .push ? LifecycleHooks().before(step, stop) : LifecycleHooks().after(step, stop))
      .onFailure { _, plan in log.entries.append(plan?.version.description ?? "") }

    #expect(throws: ReleaseError.self) { try workflow(repository, hooks: hooks).run(bump: nil, date: date, dryRun: false) }

    #expect(try repository.gitWork("rev-parse", "HEAD") == head)
    #expect(try repository.gitWork("status", "--porcelain").isEmpty)
    #expect(try repository.gitWork("tag", "--list", "1.3.0").isEmpty)
    #expect(log.entries == ["1.3.0"])
  }

  private static let commit = ["-c", "core.hooksPath=/dev/null", "commit", "--quiet", "--allow-empty", "-m", "More"]
  private static let moved = "which is the commit to release. If the commit is still on the branch, remove it before running again."

  /// A hook at a place such as `before tag` that makes a commit.
  private func committing(_ place: String) throws -> LifecycleHooks {
    let hook: ReleaseHook = { try Git(runner: ProcessRunner(), root: $0.root).run(Self.commit) }
    let words = place.split(separator: " ").map(String.init)
    let step = try #require(ReleaseStep(rawValue: words[1]))
    return words[0] == "before" ? LifecycleHooks().before(step, hook) : LifecycleHooks().after(step, hook)
  }

  private func run(
    _ repository: TestRepository, bump: Bump? = nil, hooks: LifecycleHooks = LifecycleHooks(), host: FakeHost = FakeHost(),
    dryRun: Bool = false, channel: String? = nil
  ) throws {
    try ReleaseWorkflow(
      root: repository.work, configuration: .load(from: repository.work), runner: ProcessRunner(), host: host, hooks: hooks,
      report: Capture().reporter
    ).run(bump: bump, date: date, dryRun: dryRun, channel: channel)
  }

  /// The tag would point at a commit that the assets are not built from.
  @Test(
    arguments: [nil, "next"],
    ["after commit", "before build", "package-command", "artifact-check-command", "after build", "before tag", "after tag", "before push"])
  func stopsWhenACommitFollowsTheReleaseCommit(_ channel: String?, _ place: String) throws {
    let command = { $0 == place ? "git \(Self.commit.joined(separator: " "))" : "true" }
    let repository = try TestRepository(
      files: ["README.md": "Use `from: \"1.2.0\"`.\n"],
      configuration: """
        { "channels": { "next": {} }, "assets": ["CHANGELOG.md"],
          "artifact-check-command": ["sh", "-c", "\(command("artifact-check-command"))"],
          "version-references": [{ "file": "README.md", "pattern": "from: \\"([^\\"]+)\\"" }],
          "package-command": ["sh", "-c", "touch ../built && \(command("package-command"))"] }
        """)
    defer { repository.remove() }
    let head = try repository.git.head()
    let tags = try repository.gitRemote("tag")
    let hooks = place.hasSuffix("command") ? LifecycleHooks() : try committing(place)

    // A dry run makes no tag.
    for dryRun in ["tag", "push"].contains(where: place.hasSuffix) ? [false] : [true, false] {
      let error = thrownError { try run(repository, hooks: hooks, dryRun: dryRun, channel: channel) }
      #expect(error?.message.contains(Self.moved) == true, "\(error?.message ?? "none")")
      #expect(try repository.gitRemote("tag") == tags)
      #expect(try repository.gitWork("tag") == tags)
      #expect(try repository.gitRemote("rev-parse", "master") == head)
      #expect(try repository.git.currentBranch() == "master")
      #expect(try repository.git.head() == head)
    }
    // A commit before the build stops the release before the command runs.
    let built = FileManager.default.fileExists(atPath: repository.work.deletingLastPathComponent().appendingPathComponent("built").path)
    #expect(built != ["after commit", "before build"].contains(place))
  }

  /// The push would take the tag as the hook left it.
  @Test(
    arguments: ["push", "none", "pull-request", "channel"],
    [
      ("after", ["tag", "--force", "TAG", "HEAD~1"]), ("before", ["tag", "--force", "TAG", "HEAD~1"]),
      ("after", ["tag", "--delete", "TAG"]),
    ])
  func stopsWhenAHookChangesTheTag(_ mode: String, _ change: (place: String, arguments: [String])) throws {
    let released = mode == "none"
    let repository = try TestRepository(
      changelog: "# Changelog\n\n## 1.3.0 (\(released ? "2026/12/10" : "Next"))\n\n- Added a thing.\n",
      files: ["README.md": "Use `from: \"1.2.0\"`.\n"],
      configuration: mode == "channel" ? #"{ "channels": { "next": {} } }"# : #"{ "branch-updates": "\#(mode)" }"#)
    defer { repository.remove() }
    // The commit to release has an earlier one in every mode.
    try repository.gitWork("commit", "--quiet", "--allow-empty", "-m", "Work")
    try repository.gitWork("push", "--quiet", "origin", "master")
    let head = try repository.git.head()
    let refs = try repository.gitRemote("for-each-ref")
    let tags = try repository.gitWork("tag")
    let hook: ReleaseHook = { context in
      try Git(runner: ProcessRunner(), root: context.root).run(change.arguments.map { $0 == "TAG" ? context.plan.tag : $0 })
    }
    let hooks = change.place == "after" ? LifecycleHooks().after(.tag, hook) : LifecycleHooks().before(.push, hook)
    let host = FakeHost()

    let error = thrownError {
      try run(
        repository, bump: released ? Bump.exact(try #require(Version("1.3.0"))) : nil, hooks: hooks, host: host,
        channel: mode == "channel" ? "next" : nil)
    }

    #expect(error?.message.contains("A hook moved or deleted the tag 1.3.0") == true, "\(error?.message ?? "none")")
    #expect(try repository.gitRemote("for-each-ref") == refs)
    #expect(try repository.gitWork("tag") == tags)
    #expect(try repository.git.currentBranch() == "master")
    #expect(try repository.git.head() == head)
    #expect(host.releases.isEmpty)
  }

  /// There is no release commit to undo. A release that updates no branch leaves the commit of the hook on none, but after a channel
  /// build it stays on the branch, and the error says to remove it.
  @Test(arguments: [nil, "next"])
  func stopsWhenACommitFollowsTheSourceCommit(_ channel: String?) throws {
    let repository = try TestRepository(
      changelog: "# Changelog\n\n## 1.3.0 (2026/12/10)\n\n- Added a thing.\n",
      configuration: #"{ "branch-updates": "none", "channels": { "next": {} } }"#)
    defer { repository.remove() }
    let head = try repository.git.head()
    let tags = try repository.gitRemote("tag")
    let hooks = try committing("before tag")

    let bump = channel == nil ? Bump.exact(try #require(Version("1.3.0"))) : nil
    let error = thrownError { try run(repository, bump: bump, hooks: hooks, channel: channel) }

    #expect(error?.message.contains(Self.moved) == true, "\(error?.message ?? "none")")
    #expect(try repository.gitRemote("tag") == tags)
    #expect(try repository.git.currentBranch() == "master")
    #expect(try repository.gitWork("rev-parse", channel == nil ? "HEAD" : "HEAD~1") == head)
  }

  @Test func leavesABranchThatAHookChecksOut() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let hooks = LifecycleHooks().before(.tag) {
      let git = Git(runner: ProcessRunner(), root: $0.root)
      try git.run(["switch", "--quiet", "--create", "other"])
      try git.run(Self.commit)
    }

    let error = thrownError { try run(repository, hooks: hooks) }

    #expect(error?.message.contains("is not pushed; reset master to ") == true, "\(error?.message ?? "none")")
    #expect(try repository.gitWork("log", "-1", "--format=%s", "other") == "More")
  }

  /// The rerun would attach assets that are not built from the tag.
  @Test(arguments: [nil, "next"], ["before build", "package-command", "after build"])
  func stopsWhenACommitFollowsTheTagInARerun(_ channel: String?, _ place: String) throws {
    let commit = "git \(Self.commit.joined(separator: " "))"
    let command = place == "package-command" ? "if test -e ../again; then \(commit); fi" : "true"
    let repository = try TestRepository(
      configuration: """
        { "channels": { "next": {} }, "assets": ["CHANGELOG.md"], "artifact-check-command": ["true"],
          "package-command": ["sh", "-c", "\(command)"] }
        """)
    defer { repository.remove() }
    let host = FakeHost()
    host.failToCreate = true
    #expect(thrownError { try run(repository, host: host, channel: channel) }?.message.contains("is pushed, so run") == true)
    host.failToCreate = false
    let directory = repository.work.deletingLastPathComponent()
    try Data().write(to: directory.appendingPathComponent("again"))
    let hooks = place == "package-command" ? LifecycleHooks() : try committing(place)

    let error = thrownError { try run(repository, hooks: hooks, host: host, channel: channel) }

    #expect(error?.message.contains(Self.moved) == true, "\(error?.message ?? "none")")
    #expect(host.releases.isEmpty)
    #expect(host.uploads.isEmpty)
  }

  @Test func saysToRunAgainWhenAHookFailsAfterThePush() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [] }"#)
    defer { repository.remove() }
    let hooks = LifecycleHooks().after(.push) { _ in throw ReleaseError("Stop.") }

    let error = thrownError { try workflow(repository, hooks: hooks).run(bump: nil, date: date, dryRun: false) }

    #expect(error?.message == "Stop. The tag 1.3.0 is pushed, so run spr release 1.3.0 to finish the release.")
  }

  @Test func restoresWhatEarlierHooksChangedWhenALaterOneFails() throws {
    let repository = try TestRepository(files: ["NOTES": "old\n"], configuration: #"{ "destinations": [] }"#)
    defer { repository.remove() }
    let edit: ReleaseHook = { try "new\n".write(to: $0.root.appendingPathComponent("NOTES"), atomically: true, encoding: .utf8) }
    let stop: ReleaseHook = { _ in throw ReleaseError("Stop.") }

    for step in [ReleaseStep.prepare, .next] {
      let hooks = LifecycleHooks().before(step, edit).before(step, stop)
      #expect(throws: ReleaseError.self) { try workflow(repository, hooks: hooks).run(bump: nil, date: date, dryRun: false) }
      #expect(try repository.gitWork("status", "--porcelain").isEmpty)
    }
  }

  @Test func saysWhenAFailedHookLeavesNothingToFinish() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [] }"#)
    defer { repository.remove() }
    let hooks = LifecycleHooks().after(.verify) { _ in throw ReleaseError("Stop.") }

    let error = thrownError { try workflow(repository, hooks: hooks).run(bump: nil, date: date, dryRun: false) }

    #expect(error?.message == "Stop. Released 1.3.0, and nothing of it is left to finish.")
  }

  @Test func reportsAReleaseWhoseSuccessHookFails() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [] }"#)
    defer { repository.remove() }
    let hooks = LifecycleHooks().onSuccess { _ in throw ReleaseError("Offline.") }

    let error = thrownError { try workflow(repository, hooks: hooks).run(bump: nil, date: date, dryRun: false) }

    #expect(error?.message == "Released 1.3.0, but a success hook failed: Offline.")
  }

  @Test func commitsWhatHooksChangeInAChannelBuild() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [], "channels": { "next": { "destinations": [] } } }"#)
    defer { repository.remove() }
    let hooks = LifecycleHooks().after(.prepare) { context in
      try "\(context.plan.version)\n".write(to: context.root.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
    }
    let workflow = try workflow(repository, hooks: hooks)

    let plan = try workflow.run(bump: nil, date: date, dryRun: false, channel: "next")
    let again = try workflow.run(bump: nil, date: date, dryRun: false, channel: "next")

    #expect(try repository.gitWork("show", "\(plan.tag):VERSION") == plan.version.description)
    #expect(again.version == plan.version)
  }
}
