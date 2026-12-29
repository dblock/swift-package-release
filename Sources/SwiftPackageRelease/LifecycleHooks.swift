import Foundation

/// An operation of a release that hooks surround, in the order they run.
public enum ReleaseStep: String, CaseIterable, Sendable {
  /// Dates the changelog and sets the version references. Files that these hooks change go into the release commit, or stop a release with `tag-updates` set to `none`.
  case prepare
  /// Runs the `validation` commands.
  case validate
  /// Commits the release.
  case commit
  /// Builds, checks, and attests the assets.
  case build
  /// Tags the release.
  case tag
  /// Pushes the release commit and the tag.
  case push
  /// Creates the GitHub Release and attaches the assets.
  case host
  /// Starts the next development version. Files that hooks before it change go into its commit.
  case next
  /// Checks the tag, the branch, and the GitHub Release.
  case verify
  /// Publishes the container images.
  case publish
}

/// What a hook learns about the release.
public struct ReleaseHookContext: Sendable {
  public let step: ReleaseStep
  public let plan: ReleasePlan
  /// The directory of the package, which in a dry run is in a temporary worktree.
  public let root: URL
  public let runner: CommandRunner
  public let dryRun: Bool
  /// The `SOURCE_DATE_EPOCH` of the build and package commands, the same in a rerun. Nil after the `build` step.
  public let sourceDateEpoch: String?
  public let report: Reporter
}

public typealias ReleaseHook = @Sendable (ReleaseHookContext) throws -> Void

/// Code that runs around the steps of a release. Adding a hook returns new hooks, so keep the returned value. The hooks of a step run
/// in the order they were added, and only when the release performs the step. A hook that throws stops the release as a failure of
/// the step would.
public struct LifecycleHooks: Sendable {
  private enum Timing: Hashable { case before, after }
  private struct Point: Hashable {
    let step: ReleaseStep
    let timing: Timing
  }

  private var hooks: [Point: [ReleaseHook]] = [:]
  private(set) var successHooks: [@Sendable (ReleasePlan) throws -> Void] = []
  private(set) var failureHooks: [@Sendable (Error, ReleasePlan?) throws -> Void] = []

  public init() {}

  public func before(_ step: ReleaseStep, _ hook: @escaping ReleaseHook) -> LifecycleHooks {
    adding(hook, to: Point(step: step, timing: .before))
  }

  public func after(_ step: ReleaseStep, _ hook: @escaping ReleaseHook) -> LifecycleHooks {
    adding(hook, to: Point(step: step, timing: .after))
  }

  /// Adds a hook that runs once after a release succeeds, before `success-command`. A dry run runs none.
  public func onSuccess(_ hook: @escaping @Sendable (ReleasePlan) throws -> Void) -> LifecycleHooks {
    var copy = self
    copy.successHooks.append(hook)
    return copy
  }

  /// Adds a hook that runs once after a release fails, before `failure-command`, with the plan when one was made. What it throws
  /// is only reported.
  public func onFailure(_ hook: @escaping @Sendable (Error, ReleasePlan?) throws -> Void) -> LifecycleHooks {
    var copy = self
    copy.failureHooks.append(hook)
    return copy
  }

  private func adding(_ hook: @escaping ReleaseHook, to point: Point) -> LifecycleHooks {
    var copy = self
    copy.hooks[point, default: []].append(hook)
    return copy
  }

  func before(_ step: ReleaseStep) -> [ReleaseHook] { hooks[Point(step: step, timing: .before)] ?? [] }
  func after(_ step: ReleaseStep) -> [ReleaseHook] { hooks[Point(step: step, timing: .after)] ?? [] }
  var isEmpty: Bool { hooks.isEmpty }
  func surrounds(_ step: ReleaseStep) -> Bool { !before(step).isEmpty || !after(step).isEmpty }
}
