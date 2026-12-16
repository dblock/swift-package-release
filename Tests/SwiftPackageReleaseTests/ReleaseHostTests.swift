import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct ReleaseHostTests {
  let root = FileManager.default.temporaryDirectory

  @Test func createsReleasesFromANotesFile() throws {
    let runner = ScriptedRunner()
    let host = GitHubCLIHost(runner: runner, root: root)
    try host.createRelease(tag: "1.2.3", title: "1.2.3", notes: "- Added a thing.\n- --not-an-option", latest: true)
    let call = try #require(runner.calls.first)
    #expect(call.executable == "gh")
    #expect(Array(call.arguments.prefix(6)) == ["release", "create", "1.2.3", "--verify-tag", "--title", "1.2.3"])
    #expect(call.notes == "- Added a thing.\n- --not-an-option")
    // The notes file is removed afterwards.
    let path = try #require(call.arguments.last)
    #expect(!FileManager.default.fileExists(atPath: path))
  }

  @Test func keepsAMaintenanceReleaseFromBecomingTheLatest() throws {
    let runner = ScriptedRunner()
    let host = GitHubCLIHost(runner: runner, root: root)
    try host.createRelease(tag: "1.2.3", title: "1.2.3", notes: "- Fixed a thing.", latest: false)
    let call = try #require(runner.calls.first)
    #expect(Array(call.arguments.prefix(7)) == ["release", "create", "1.2.3", "--verify-tag", "--latest=false", "--title", "1.2.3"])
    #expect(call.notes == "- Fixed a thing.")
  }

  @Test func leavesTheLatestReleaseToGitHubOtherwise() throws {
    let runner = ScriptedRunner()
    try GitHubCLIHost(runner: runner, root: root).createRelease(tag: "1.2.3", title: "1.2.3", notes: "x", latest: true)
    #expect(try !#require(runner.calls.first).arguments.contains { $0.hasPrefix("--latest") })
  }

  @Test func reportsFailedReleases() {
    let runner = ScriptedRunner()
    runner.status = 1
    let host = GitHubCLIHost(runner: runner, root: root)
    #expect(throws: ReleaseError.self) { try host.createRelease(tag: "1.2.3", title: "1.2.3", notes: "x", latest: true) }
  }

  @Test func checksWhetherAReleaseExists() throws {
    let runner = ScriptedRunner()
    let host = GitHubCLIHost(runner: runner, root: root)
    #expect(try host.releaseExists(tag: "1.2.3"))
    #expect(runner.calls.first?.arguments == ["release", "view", "1.2.3"])
    runner.status = 1
    #expect(try !host.releaseExists(tag: "1.2.3"))
  }
}
