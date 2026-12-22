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
