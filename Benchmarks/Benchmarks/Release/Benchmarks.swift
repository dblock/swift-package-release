import Benchmark
import Foundation
import SwiftPackageRelease

/// The repository of the end-to-end benchmark currently set up, by size.
final class Repositories: @unchecked Sendable {
  static let shared = Repositories()
  private let lock = NSLock()
  private var storage: [Int: URL] = [:]

  subscript(size: Int) -> URL? {
    get { lock.withLock { storage[size] } }
    set { lock.withLock { storage[size] = newValue } }
  }
}

func quietConfiguration() -> Configuration {
  var configuration = Configuration()
  configuration.githubRelease = false
  return configuration
}

let benchmarks: @Sendable () -> Void = {
  Benchmark.defaultConfiguration = .init(
    metrics: [.wallClock, .mallocCountTotal],
    scalingFactor: .one,
    maxDuration: .seconds(3),
    maxIterations: 1_000
  )

  for size in Sizes.selected {
    let text = Fixtures.changelog(releases: size)
    Benchmark("Changelog: release with \(size) older releases") { benchmark in
      for _ in benchmark.scaledIterations {
        let changelog = Changelog(text)
        let section = try! changelog.nextSection()
        let version = Version(major: 99, minor: 0, patch: 0)
        blackHole(
          changelog.releasing(section, version: version, date: "2026/12/15").addingNextSection(
            like: section, version: version.bumped(.patch)))
      }
    } setup: {
      // Check the result before timing, so a benchmark cannot measure broken behavior.
      let changelog = Changelog(text)
      let section = try changelog.nextSection()
      precondition(section.entries.count == 2 && section.version == Version(major: 99, minor: 0, patch: 0))
      let released = changelog.releasing(section, version: Version(major: 99, minor: 0, patch: 0), date: "2026/12/15").text
      precondition(released.contains("## 99.0.0 (2026/12/15)") && !released.contains("Your contribution here."))
    }

    let tags = Fixtures.tags(count: size)
    Benchmark("Version: find the highest of \(size) tags") { benchmark in
      for _ in benchmark.scaledIterations {
        blackHole(tags.compactMap { Version($0) }.max())
      }
    } setup: {
      precondition(tags.compactMap { Version($0) }.count == size)
    }

    let file = Fixtures.file(lines: size * 10)
    let reference = Configuration.Reference(file: "X.podspec", pattern: #"s\.version = "([^"]+)""#)
    Benchmark("References: update one line among \(size * 10)") { benchmark in
      for _ in benchmark.scaledIterations {
        blackHole(try! References.updated(file, for: reference, version: Version(major: 2, minor: 0, patch: 0)))
      }
    } setup: {
      let updated = try References.updated(file, for: reference, version: Version(major: 2, minor: 0, patch: 0))
      precondition(updated.contains("s.version = \"2.0.0\"") && !updated.contains("1.2.3"))
    }

    Benchmark(
      "Plan: check a checkout with \(size) tags",
      configuration: .init(maxDuration: .seconds(10), maxIterations: 50)
    ) { benchmark in
      let work = Repositories.shared[size]!
      let workflow = ReleaseWorkflow(root: work, configuration: quietConfiguration(), runner: ProcessRunner(), host: nil)
      for _ in benchmark.scaledIterations {
        blackHole(try! workflow.plan(bump: nil, date: "2026/12/15"))
      }
    } setup: {
      let work = try Fixtures.repository(tags: size)
      Repositories.shared[size] = work
      let workflow = ReleaseWorkflow(root: work, configuration: quietConfiguration(), runner: ProcessRunner(), host: nil)
      let plan = try workflow.plan(bump: nil, date: "2026/12/15")
      precondition(
        plan.version == Version(major: 99, minor: 0, patch: 0)
          && plan.latest == Version(major: 0, minor: (size - 1) / 100, patch: (size - 1) % 100))
    } teardown: {
      if let work = Repositories.shared[size] { try? FileManager.default.removeItem(at: work.deletingLastPathComponent()) }
    }
  }
}
