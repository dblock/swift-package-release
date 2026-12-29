import Foundation
import Testing

@testable import SwiftPackageRelease
@testable import SwiftPackageReleaseTesting

@Suite struct ReleaseHostTests {
  let root = FileManager.default.temporaryDirectory

  @Test func createsReleasesFromANotesFile() throws {
    let runner = ScriptedRunner()
    let host = GitHubCLIHost(runner: runner, root: root)
    try host.createRelease(tag: "1.2.3", title: "1.2.3", notes: "- Added a thing.\n- --not-an-option", latest: true, prerelease: false)
    let call = try #require(runner.calls.first)
    #expect(call.executable == "gh")
    #expect(Array(call.arguments.prefix(6)) == ["release", "create", "1.2.3", "--verify-tag", "--title", "1.2.3"])
    #expect(call.notes == "- Added a thing.\n- --not-an-option")
    // The notes file is removed afterwards.
    let path = try #require(call.arguments.last)
    #expect(!FileManager.default.fileExists(atPath: path))
  }

  private static let unseenTag = RoutedRunner.failure("tag 1.2.3 doesn't exist in the repo o/r, aborting due to --verify-tag flag")

  /// Creates a release with a `gh` that gives these answers in turn, then repeats the last, and counts the calls and the waits.
  private func create(answers: [CommandResult]) -> (error: ReleaseError?, calls: Int, delays: [TimeInterval]) {
    let count = Capture()
    let delays = Capture()
    let runner = RoutedRunner { _, _ in
      count.reporter("call")
      return answers[min(count.lines.count, answers.count) - 1]
    }
    let host = GitHubCLIHost(runner: runner, root: root, sleep: { delays.reporter(String($0)) })
    let error = thrownError {
      try host.createRelease(tag: "1.2.3", title: "1.2.3", notes: "x", latest: true, prerelease: false)
    }
    return (error, count.lines.count, delays.lines.compactMap { TimeInterval($0) })
  }

  @Test func createsTheReleaseAgainWhileGitHubDoesNotSeeTheTag() {
    let result = create(answers: [Self.unseenTag, Self.unseenTag, RoutedRunner.ok("")])

    #expect(result.error == nil)
    #expect(result.calls == 3)
    #expect(result.delays == [5, 5])
  }

  @Test func givesUpOnAnUnseenTagAfterSixAttempts() {
    let result = create(answers: [Self.unseenTag])

    #expect(result.error?.message.contains("aborting due to --verify-tag flag") == true)
    #expect(result.error?.message.hasPrefix("gh release create 1.2.3 ") == true)
    #expect(result.calls == 6)
    #expect(result.delays == [5, 5, 5, 5, 5])
  }

  @Test func doesNotCreateTheReleaseAgainAfterAnotherFailure() {
    let result = create(answers: [RoutedRunner.failure("gh: Bad Gateway (HTTP 502)")])

    #expect(result.error?.message.hasSuffix("gh: Bad Gateway (HTTP 502)") == true)
    #expect(result.calls == 1)
    #expect(result.delays.isEmpty)
  }

  @Test(arguments: [
    (RoutedRunner.ok("1.2.3\n"), true),
    (RoutedRunner.ok("1.3.0\n"), false),
    (RoutedRunner.failure("gh: Not Found (HTTP 404)"), false),
  ])
  func readsTheFlagsOfARelease(_ answer: CommandResult, _ latest: Bool) throws {
    let runner = RoutedRunner { _, arguments in arguments.first == "api" ? answer : RoutedRunner.ok("false\tfalse\n") }
    let host = GitHubCLIHost(runner: runner, root: root)

    #expect(try host.releaseFlags(tag: "1.2.3") == ReleaseFlags(latest: latest, prerelease: false))
  }

  @Test func readsNoFlagsOfADraft() throws {
    let host = GitHubCLIHost(runner: RoutedRunner { _, _ in RoutedRunner.ok("true\tfalse\n") }, root: root)

    #expect(try host.releaseFlags(tag: "1.2.3") == nil)
  }

  @Test func failsWhenTheLatestReleaseCannotBeRead() throws {
    let runner = RoutedRunner { _, arguments in
      arguments.first == "api" ? RoutedRunner.failure("gh: Bad Gateway (HTTP 502)") : RoutedRunner.ok("false\ttrue\n")
    }
    let host = GitHubCLIHost(runner: runner, root: root)

    let error = thrownError { try host.releaseFlags(tag: "1.2.3") }

    #expect(error?.message == "Cannot read the latest GitHub Release: gh: Bad Gateway (HTTP 502)")
  }

  @Test(arguments: [
    (true, false, ["release", "edit", "1.2.3", "--latest", "--prerelease=false"]),
    (false, true, ["release", "edit", "1.2.3", "--latest=false", "--prerelease=true"]),
  ])
  func changesTheFlagsOfARelease(_ latest: Bool, _ prerelease: Bool, _ expected: [String]) throws {
    let runner = ScriptedRunner()
    try GitHubCLIHost(runner: runner, root: root).updateRelease(tag: "1.2.3", latest: latest, prerelease: prerelease)

    #expect(runner.calls.map(\.arguments) == [expected])
  }

  @Test func changesTheFlagsOfSimulatedReleases() throws {
    let host = SimulatedReleaseHost()
    try host.createRelease(tag: "1.0.0", title: "1.0.0", notes: "x", latest: true, prerelease: false)
    try host.createRelease(tag: "1.1.0", title: "1.1.0", notes: "x", latest: true, prerelease: false)
    #expect(try host.releaseFlags(tag: "1.0.0") == ReleaseFlags(latest: false, prerelease: false))

    try host.updateRelease(tag: "1.0.0", latest: true, prerelease: false)

    #expect(host.releases.filter(\.latest).map(\.tag) == ["1.0.0"])
    #expect(try host.releaseFlags(tag: "2.0.0") == nil)
  }

  @Test func simulatesPullRequests() throws {
    let host = SimulatedReleaseHost()
    let proposal = PullRequestProposal(branch: "release/1.0.0", base: "master", title: "Release 1.0.0", body: "x")
    let first = try host.createPullRequest(proposal)
    host.setPullRequests(from: "release/1.0.0", to: .closed)
    let second = try host.createPullRequest(proposal)

    #expect(host.pullRequests == [proposal, proposal])
    #expect(try host.pullRequests(from: "release/1.0.0").map(\.url) == [second.url, first.url])
    #expect(try host.pullRequests(from: "release/1.0.0").map(\.state) == [.open, .closed])
    #expect(try host.pullRequests(from: "release/1.1.0").isEmpty)
    host.setPullRequests(from: "release/1.0.0", to: .merged, mergeCommit: "abc")
    #expect(try host.pullRequests(from: "release/1.0.0").map(\.mergeCommit) == ["abc", "abc"])
    host.pullRequestFailure = "Refused."
    #expect(throws: ReleaseError("Refused.")) { try host.createPullRequest(proposal) }
  }

  @Test func keepsAMaintenanceReleaseFromBecomingTheLatest() throws {
    let runner = ScriptedRunner()
    let host = GitHubCLIHost(runner: runner, root: root)
    try host.createRelease(tag: "1.2.3", title: "1.2.3", notes: "- Fixed a thing.", latest: false, prerelease: false)
    let call = try #require(runner.calls.first)
    #expect(Array(call.arguments.prefix(7)) == ["release", "create", "1.2.3", "--verify-tag", "--latest=false", "--title", "1.2.3"])
    #expect(call.notes == "- Fixed a thing.")
  }

  @Test func marksAPrerelease() throws {
    let runner = ScriptedRunner()
    let host = GitHubCLIHost(runner: runner, root: root)
    try host.createRelease(tag: "1.3.0-rc.1", title: "1.3.0-rc.1", notes: "x", latest: false, prerelease: true)
    let call = try #require(runner.calls.first)
    #expect(
      Array(call.arguments.prefix(8)) == [
        "release", "create", "1.3.0-rc.1", "--verify-tag", "--latest=false", "--prerelease", "--title", "1.3.0-rc.1",
      ])
  }

  @Test func leavesTheLatestReleaseToGitHubOtherwise() throws {
    let runner = ScriptedRunner()
    try GitHubCLIHost(runner: runner, root: root).createRelease(tag: "1.2.3", title: "1.2.3", notes: "x", latest: true, prerelease: false)
    #expect(try !#require(runner.calls.first).arguments.contains { $0.hasPrefix("--latest") })
  }

  @Test func reportsFailedReleases() {
    let runner = ScriptedRunner()
    runner.status = 1
    let host = GitHubCLIHost(runner: runner, root: root)
    #expect(throws: ReleaseError.self) { try host.createRelease(tag: "1.2.3", title: "1.2.3", notes: "x", latest: true, prerelease: false) }
  }

  @Test func checksWhetherAReleaseExists() throws {
    let runner = ScriptedRunner()
    let host = GitHubCLIHost(runner: runner, root: root)
    #expect(try host.releaseExists(tag: "1.2.3"))
    #expect(runner.calls.first?.arguments == ["release", "view", "1.2.3"])
    runner.status = 1
    #expect(try !host.releaseExists(tag: "1.2.3"))
  }

  // MARK: Assets

  /// What GitHub holds for one release, changed by the uploads that the stand-in `gh` receives.
  final class Hosted: @unchecked Sendable {
    let lock = NSLock()
    var assets: [[String: Any]] = []
    var withoutDigests = false
    var ignoresUploads = false
    /// The bytes that `gh release download` writes, by name.
    var bytes: [String: Data] = [:]

    func json() -> String {
      lock.lock()
      defer { lock.unlock() }
      let list = assets.map { asset -> [String: Any] in
        var asset = asset
        if withoutDigests { asset["digest"] = NSNull() }
        return asset
      }
      return String(decoding: try! JSONSerialization.data(withJSONObject: list), as: UTF8.self)
    }

    func add(_ name: String, _ data: Data, state: String = "uploaded") {
      lock.lock()
      assets.append(["name": name, "size": data.count, "state": state, "digest": "sha256:\(SHA256.hex(data))"])
      bytes[name] = data
      lock.unlock()
    }
  }

  private func assetHost(_ hosted: Hosted) -> (GitHubCLIHost, RoutedRunner) {
    let runner = RoutedRunner { executable, arguments in
      guard executable == "gh" else { return nil }
      if arguments.first == "api" { return RoutedRunner.ok(hosted.json()) }
      if arguments.starts(with: ["release", "upload"]) {
        let url = URL(fileURLWithPath: arguments[3])
        if !hosted.ignoresUploads { hosted.add(url.lastPathComponent, try! Data(contentsOf: url)) }
        return RoutedRunner.ok()
      }
      if arguments.starts(with: ["release", "download"]) {
        let pattern = arguments[arguments.firstIndex(of: "--pattern")! + 1].replacingOccurrences(of: "\\", with: "")
        let directory = URL(fileURLWithPath: arguments[arguments.firstIndex(of: "--dir")! + 1])
        if let data = hosted.bytes[pattern] { try! data.write(to: directory.appendingPathComponent(pattern)) }
        return RoutedRunner.ok()
      }
      return nil
    }
    return (GitHubCLIHost(runner: runner, root: root), runner)
  }

  private func retained(_ files: [String: String]) throws -> (URL, [ReleaseAsset]) {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-host-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var assets: [ReleaseAsset] = []
    for (name, text) in files.sorted(by: { $0.key < $1.key }) {
      try text.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
      assets.append(ReleaseAsset(name: name, size: text.utf8.count, sha256: SHA256.hex(Data(text.utf8))))
    }
    return (directory, assets)
  }

  @Test func uploadsMissingAssetsAndKeepsMatchingOnes() throws {
    let hosted = Hosted()
    hosted.add("a.zip", Data("a".utf8))
    let (host, runner) = assetHost(hosted)
    let (directory, assets) = try retained(["a.zip": "a", "b[1].zip": "b"])
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(try host.attachAssets(tag: "release/1.0", assets: assets, from: directory) == ["b[1].zip"])
    let calls = runner.calls.map(\.arguments)
    #expect(
      calls.first == ["api", "repos/{owner}/{repo}/releases/tags/release%2F1.0", "--jq", "[.assets[] | {name, size, state, digest}]"])
    #expect(calls.dropFirst().first == ["release", "upload", "release/1.0", directory.appendingPathComponent("b[1].zip").path])
    #expect(calls.count == 3)
  }

  @Test func refusesToReplaceADifferingAsset() throws {
    let hosted = Hosted()
    hosted.add("a.zip", Data("other".utf8))
    let (host, runner) = assetHost(hosted)
    let (directory, assets) = try retained(["a.zip": "a"])
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(
      throws: ReleaseError(
        "The GitHub Release 1.0 already has an asset a.zip that differs from the retained file, and spr never replaces one.")
    ) { try host.attachAssets(tag: "1.0", assets: assets, from: directory) }
    #expect(!runner.calls.contains { $0.arguments.starts(with: ["release", "upload"]) })
  }

  @Test func refusesAnUnfinishedUpload() throws {
    let hosted = Hosted()
    hosted.add("a.zip", Data("a".utf8), state: "starter")
    let (host, _) = assetHost(hosted)
    let (directory, assets) = try retained(["a.zip": "a"])
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(throws: ReleaseError.self) { try host.attachAssets(tag: "1.0", assets: assets, from: directory) }
  }

  @Test func comparesTheBytesWhenGitHubHasNoDigest() throws {
    let hosted = Hosted()
    hosted.withoutDigests = true
    hosted.add("a*.zip", Data("a".utf8))
    let (host, runner) = assetHost(hosted)
    let (directory, assets) = try retained(["a*.zip": "a"])
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(try host.attachAssets(tag: "1.0", assets: assets, from: directory).isEmpty)
    let download = try #require(runner.calls.first { $0.arguments.starts(with: ["release", "download"]) })
    #expect(Array(download.arguments.prefix(5)) == ["release", "download", "1.0", "--pattern", "a\\*.zip"])

    hosted.bytes["a*.zip"] = Data("b".utf8)
    #expect(throws: ReleaseError.self) { try host.attachAssets(tag: "1.0", assets: assets, from: directory) }
    hosted.bytes["a*.zip"] = nil
    #expect(throws: ReleaseError.self) { try host.attachAssets(tag: "1.0", assets: assets, from: directory) }
  }

  @Test func rejectsADigestThatIsNotSHA256() throws {
    let hosted = Hosted()
    hosted.assets = [["name": "a.zip", "size": 1, "state": "uploaded", "digest": "md5:abc"]]
    let (host, _) = assetHost(hosted)
    let (directory, assets) = try retained(["a.zip": "a"])
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(throws: ReleaseError("GitHub reports a digest for a.zip that is not SHA-256.")) {
      try host.attachAssets(tag: "1.0", assets: assets, from: directory)
    }
  }

  @Test func checksTheUploadsAfterwards() throws {
    let hosted = Hosted()
    hosted.ignoresUploads = true
    let (host, _) = assetHost(hosted)
    let (directory, assets) = try retained(["a.zip": "a"])
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(throws: ReleaseError("The asset a.zip of the GitHub Release 1.0 does not match the retained file after the upload.")) {
      try host.attachAssets(tag: "1.0", assets: assets, from: directory)
    }
  }

  @Test func reportsAnUnreadableAssetList() throws {
    let runner = RoutedRunner { executable, _ in executable == "gh" ? RoutedRunner.ok("not json") : nil }
    #expect(throws: ReleaseError.self) { try GitHubCLIHost(runner: runner, root: root).hostedAssets(tag: "1.0") }
  }

  @Test func encodesATagAsOnePathSegment() {
    #expect(GitHubCLIHost.pathSegment("release/1.0 ü") == "release%2F1.0%20%C3%BC")
  }
}
