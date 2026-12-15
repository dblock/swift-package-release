import Foundation
import SwiftPackageRelease

/// Sizes of the generated inputs, from a quick profile to the full run.
enum Sizes {
  static let all = [100, 1_000, 5_000]
  static var selected: [Int] { ProcessInfo.processInfo.environment["SPR_BENCHMARK_QUICK"] == nil ? all : [100, 1_000] }
}

/// A small deterministic generator, so every run measures the same inputs.
struct SeededGenerator: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}

enum Fixtures {
  /// A changelog with an unreleased section and `releases` released sections of two to five entries.
  static func changelog(releases: Int) -> String {
    var generator = SeededGenerator(seed: 1)
    var text = "# Changelog\n\n## 99.0.0 (Next)\n\n- Added a thing.\n- Fixed another.\n- Your contribution here.\n\n"
    for index in 0..<releases {
      text += "## \(index / 100).\(index % 100).0 (2026/01/01)\n\n"
      for entry in 0..<Int.random(in: 2...5, using: &generator) {
        text +=
          "- [#\(index * 10 + entry)](https://github.com/example/example/pull/\(index * 10 + entry)): Entry \(entry) of release \(index).\n"
      }
      text += "\n"
    }
    return text
  }

  /// Version tags in a shuffled order, with a few that are not versions.
  static func tags(count: Int) -> [String] {
    var generator = SeededGenerator(seed: 2)
    var tags = (0..<count).map { "\($0 / 1000).\($0 / 10 % 100).\($0 % 10)" }
    tags += ["latest", "nightly", "v1.0"]
    tags.shuffle(using: &generator)
    return tags
  }

  /// A podspec-like file with one version line among `lines` others.
  static func file(lines: Int) -> String {
    var text = ""
    for index in 0..<lines {
      text += index == lines / 2 ? "  s.version = \"1.2.3\"\n" : "  s.attribute\(index) = \"value \(index)\"\n"
    }
    return text
  }

  /// A checkout with `tags` version tags that are pushed to a local bare remote.
  static func repository(tags: Int) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("spr-benchmark-\(UUID().uuidString)")
    let remote = root.appendingPathComponent("remote.git")
    let work = root.appendingPathComponent("work")
    for directory in [remote, work] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    let runner = ProcessRunner()
    try runner.output("git", ["init", "--quiet", "--bare", "--initial-branch=master"], in: remote)
    try runner.output("git", ["init", "--quiet", "--initial-branch=master"], in: work)
    for setting in [["user.name", "Benchmark"], ["user.email", "benchmark@example.com"], ["commit.gpgsign", "false"]] {
      try runner.output("git", ["config"] + setting, in: work)
    }
    try runner.output("git", ["remote", "add", "origin", remote.path], in: work)
    try changelog(releases: 10).write(to: work.appendingPathComponent("CHANGELOG.md"), atomically: true, encoding: .utf8)
    try runner.output("git", ["add", "--all"], in: work)
    try runner.output("git", ["commit", "--quiet", "-m", "Initial commit"], in: work)
    let head = try runner.output("git", ["rev-parse", "HEAD"], in: work)
    // Loose tag files are much faster to create than thousands of `git tag` processes.
    let directory = work.appendingPathComponent(".git/refs/tags")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for index in 0..<tags {
      try head.write(to: directory.appendingPathComponent("0.\(index / 100).\(index % 100)"), atomically: true, encoding: .utf8)
    }
    try runner.output("git", ["push", "--quiet", "origin", "master", "--tags"], in: work)
    try runner.output("git", ["branch", "--quiet", "--set-upstream-to=origin/master"], in: work)
    return work
  }
}
