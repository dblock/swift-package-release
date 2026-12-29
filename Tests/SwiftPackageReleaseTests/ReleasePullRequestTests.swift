import Foundation
import Testing

@testable import SwiftPackageRelease

/// Releases with `branch-updates` set to `pull-request`, which push only their tag and open a pull request.
@Suite struct ReleasePullRequestTests {
  let date = "2026/12/15"

  private let changelog = """
    # Changelog

    ## 1.3.0 (Next)

    - Added a thing.
    - Your contribution here.

    ## 1.2.0 (2026/01/01)

    - Old thing.

    """

  private let referencing = """
    {"branch-updates": "pull-request", "release-references": [{"file": "README.md", "pattern": "from: \\"([^\\"]+)\\""}]}
    """

  private func fixture(_ configuration: String? = nil, changelog: String? = nil) throws -> TestRepository {
    try TestRepository(
      changelog: changelog ?? self.changelog, files: ["README.md": "Use `from: \"1.2.0\"`.\n"],
      configuration: configuration ?? referencing)
  }

  private func exact(_ version: String) throws -> Bump { .exact(try #require(Version(version))) }

  @discardableResult
  private func release(
    _ repository: TestRepository, _ version: String? = nil, host: FakeHost, runner: CommandRunner = ProcessRunner(),
    capture: Capture = Capture(), dryRun: Bool = false
  ) throws -> ReleasePlan {
    try repository.workflow(host: host, runner: runner, capture: capture).run(
      bump: try version.map(exact), date: date, dryRun: dryRun)
  }

  private func generating(_ repository: TestRepository, host: FakeHost) throws -> ReleaseWorkflow {
    ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: host,
      releaseNotes: FakeNotes())
  }

  /// Merges the branch of a release the way GitHub does, and pulls the result.
  private func merge(
    _ repository: TestRepository, _ tag: String, host: FakeHost, squash: Bool = false, rebase: Bool = false
  ) throws {
    try repository.gitWork("fetch", "--quiet", "origin")
    if rebase {
      // The branch has to move first, or the commits would stay as they are.
      try repository.gitWork("commit", "--quiet", "--allow-empty", "-m", "Work")
      try repository.gitWork("cherry-pick", "HEAD^..origin/release/\(tag)")
    } else if squash {
      try repository.gitWork("merge", "--squash", "origin/release/\(tag)")
      try repository.gitWork("commit", "--quiet", "-m", "Release \(tag) (#1)")
    } else {
      try repository.gitWork("merge", "--no-ff", "-m", "Merge pull request #1 from test/release/\(tag)", "origin/release/\(tag)")
    }
    try repository.gitWork("push", "--quiet", "origin", "master")
    let index = try #require(host.pullRequests.lastIndex { $0.branch == "release/\(tag)" })
    let merged = host.pullRequests[index].pullRequest
    host.pullRequests[index].pullRequest = HostedPullRequest(
      url: merged.url, base: merged.base, state: .merged, mergeCommit: try repository.git.head())
  }

  private func contribute(_ repository: TestRepository, _ entry: String) throws {
    let text = try repository.read("CHANGELOG.md")
    try repository.write(
      "CHANGELOG.md", text.replacingOccurrences(of: "- Your contribution here.", with: "- \(entry)\n- Your contribution here."))
    try repository.commit(entry, push: true)
  }

  // MARK: The Release

  @Test(arguments: [false, true]) func opensAPullRequest(squash: Bool) throws {
    let repository = try fixture()
    defer { repository.remove() }
    let source = try repository.git.head()
    let host = FakeHost()
    let capture = Capture()

    let plan = try release(repository, host: host, capture: capture)

    #expect(plan.tag == "1.3.0")
    #expect(host.releases == [FakeHost.Release(tag: "1.3.0", title: "1.3.0", notes: "- Added a thing.")])
    // The branch and the checkout are as they were.
    #expect(try repository.gitRemote("rev-parse", "master") == source)
    #expect(try repository.git.currentBranch() == "master")
    #expect(try repository.git.head() == source)
    #expect(try repository.git.changes().isEmpty)
    // The pull request has the release commit, which is tagged, and the next version.
    #expect(
      try repository.gitRemote("log", "--format=%s", "master..release/1.3.0")
        == "Preparing next development iteration, 1.3.1.\nRelease 1.3.0")
    #expect(try repository.gitRemote("rev-parse", "release/1.3.0^") == repository.gitRemote("rev-parse", "1.3.0^{commit}"))
    #expect(try repository.gitRemote("log", "-1", "--format=%B", "1.3.0^{commit}") == "Release 1.3.0\n\nBranch-Updates: pull-request")
    #expect(try repository.gitRemote("show", "release/1.3.0:CHANGELOG.md").contains("## 1.3.1 (Next)"))
    #expect(try repository.gitRemote("show", "1.3.0:CHANGELOG.md").contains("## 1.3.0 (2026/12/15)"))
    let proposal = try #require(host.proposals.first)
    #expect(host.proposals.count == 1)
    #expect(proposal.branch == "release/1.3.0")
    #expect(proposal.base == "master")
    #expect(proposal.title == "Release 1.3.0")
    #expect(proposal.body.hasPrefix("This pull request brings release 1.3.0 to `master`. The release is already published.\n\n- "))
    #expect(proposal.body.contains(" is the release commit, tagged `1.3.0`.\n"))
    #expect(proposal.body.contains(" prepares the next development version, 1.3.1.\n"))
    #expect(!proposal.body.contains("WARNING"))
    #expect(plan.pullRequest == "https://github.com/test/package/pull/1")
    #expect(capture.lines.contains("Opened the pull request https://github.com/test/package/pull/1. Merge it before the next release."))

    // The next release follows once it is merged, whatever the merge method.
    try merge(repository, "1.3.0", host: host, squash: squash)
    try contribute(repository, "Fixed a thing.")
    try release(repository, host: host)
    #expect(host.releases.last?.tag == "1.3.1")
    #expect(host.releases.last?.notes == "- Fixed a thing.")
    #expect(host.proposals.last?.branch == "release/1.3.1")
  }

  @Test func opensNoneWithoutACommit() throws {
    let repository = try fixture(#"{"branch-updates": "pull-request", "changelog-format": "github-release-notes"}"#)
    defer { repository.remove() }
    try repository.write("work.txt", "Work.\n")
    try repository.commit("Work", push: true)
    let host = FakeHost()
    let plan = try generating(repository, host: host).run(bump: .minor, date: date, dryRun: false)
    #expect(try repository.gitRemote("rev-parse", "1.3.0^{commit}") == repository.git.head())
    #expect(host.proposals.isEmpty)
    #expect(plan.pullRequest == nil)
    #expect(try repository.gitRemote("branch", "--list", "release/*").isEmpty)
  }

  @Test func opensOneForOnlyTheNextVersion() throws {
    let configuration = """
      {"branch-updates": "pull-request", "changelog-format": "github-release-notes",
       "version-references": [{"file": "README.md", "pattern": "from: \\"([^\\"]+)\\""}]}
      """
    let repository = try fixture(configuration)
    defer { repository.remove() }
    try repository.write("README.md", "Use `from: \"1.3.0\"`.\n")
    try repository.commit("Work", push: true)
    let host = FakeHost()
    let run = { try generating(repository, host: host).run(bump: .minor, date: date, dryRun: false) }
    host.failToOpen = true
    #expect(thrownError { try run() }?.message.contains("its pull request could not be opened") == true)
    host.failToOpen = false
    let plan = try run()
    #expect(plan.version.description == "1.3.0")
    #expect(try repository.gitRemote("rev-parse", "1.3.0^{commit}") == repository.git.head())
    let body = try #require(host.proposals.first?.body)
    #expect(!body.contains("release commit"))
    #expect(body.contains("prepares the next development version, 1.3.1."))
  }

  @Test func warnsWhenTheChangelogMovedOn() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    let source = try repository.git.head()
    try contribute(repository, "Came later.")
    try repository.gitWork("reset", "--quiet", "--hard", source)
    let capture = Capture()
    try release(repository, host: host, capture: capture)
    let warning = "CHANGELOG.md changed on master after the source commit of this release."
    #expect(host.releases.last?.notes == "- Added a thing.")
    #expect(host.proposals.last?.body.contains("> [!WARNING]\n> \(warning)") == true)
    #expect(capture.lines.contains { $0.hasPrefix("Warning: \(warning)") })
  }

  @Test func dryRunChangesNothing() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    let capture = Capture()
    try release(repository, host: host, capture: capture, dryRun: true)
    #expect(
      capture.lines.contains(
        "Only the tag 1.3.0 would be pushed, and a pull request from release/1.3.0 would be opened to master after the release."))
    #expect(host.proposals.isEmpty)
    #expect(try repository.gitRemote("branch", "--format=%(refname:short)") == "master")
    #expect(try repository.git.changes().isEmpty)
  }

  // MARK: The Next Release

  @Test func waitsForTheLastPullRequest() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    try release(repository, host: host)
    try contribute(repository, "Another thing.")
    let attempt = { thrownError { try release(repository, "1.4.0", host: host) }?.message }
    let url = "https://github.com/test/package/pull/1"

    #expect(attempt() == "The pull request of the last release, 1.3.0, is still open: \(url). Merge it before the next release.")
    host.pullRequests[0].pullRequest = HostedPullRequest(url: url, base: "master", state: .closed)
    #expect(
      attempt()
        == "The pull request of the last release, 1.3.0, was closed without merging: \(url). Reopen and merge it, or merge the tag 1.3.0 into master, before the next release."
    )
    host.pullRequests[0].pullRequest = HostedPullRequest(url: url, base: "other", state: .open)
    #expect(
      attempt()
        == "The pull request of the last release, 1.3.0, does not go to master: \(url). Change its base to master and merge it, or merge the tag 1.3.0 into master, before the next release."
    )
    host.pullRequests = []
    #expect(
      attempt()
        == "The last release, 1.3.0, has no pull request from release/1.3.0 into master. Run spr release 1.3.0 to open it, and merge it before the next release."
    )
    #expect(try repository.gitRemote("tag", "--list") == "1.2.0\n1.3.0")
  }

  @Test(arguments: [false, true])
  func acceptsAMergedPullRequestAfterTheDefaultBranchIsRenamed(rebase: Bool) throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    try release(repository, host: host)
    try merge(repository, "1.3.0", host: host, squash: !rebase, rebase: rebase)
    try repository.gitWork("branch", "--move", "main")
    try repository.gitWork("push", "--quiet", "--set-upstream", "origin", "main")
    try repository.gitRemote("symbolic-ref", "HEAD", "refs/heads/main")
    try repository.gitWork("push", "--quiet", "origin", "--delete", "master")
    try contribute(repository, "Another thing.")

    try release(repository, "1.4.0", host: host)

    #expect(host.releases.last?.tag == "1.4.0")
    #expect(host.proposals.last?.base == "main")
  }

  @Test(arguments: [false, true])
  func acceptsAMergedPullRequestOnABranchCutAfterIt(rebase: Bool) throws {
    let repository = try fixture(#"{"branch-updates": "pull-request", "branches": ["master", "1-3-stable"]}"#)
    defer { repository.remove() }
    let source = try repository.git.head()
    let host = FakeHost()
    try release(repository, host: host)
    try merge(repository, "1.3.0", host: host, squash: !rebase, rebase: rebase)
    try repository.gitWork("switch", "--quiet", "--create", "1-3-stable")
    try repository.gitWork("push", "--quiet", "--set-upstream", "origin", "1-3-stable")
    try contribute(repository, "A fix.")

    try release(repository, "1.3.1", host: host)

    #expect(host.releases.last?.tag == "1.3.1")
    #expect(host.proposals.last?.base == "1-3-stable")

    // A branch cut before the merge does not have the changelog of the release.
    try repository.gitWork("tag", "--delete", "1.3.1")
    try repository.gitRemote("tag", "--delete", "1.3.1")
    try repository.gitWork("reset", "--quiet", "--hard", source)
    try repository.gitWork("push", "--quiet", "--force", "origin", "1-3-stable")
    #expect(
      thrownError { try release(repository, "1.3.1", host: host) }?.message
        == "The pull request of the last release, 1.3.0, did not go to 1-3-stable: https://github.com/test/package/pull/1. To continue, merge the tag 1.3.0 into 1-3-stable, before the next release."
    )
  }

  @Test func mergingTheTagIsEnough() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    try release(repository, host: host)
    host.pullRequests = []
    try repository.gitWork("merge", "--quiet", "--no-ff", "-m", "Merge the release", "1.3.0")
    let changelog = try repository.read("CHANGELOG.md")
    try repository.write(
      "CHANGELOG.md", changelog.replacingOccurrences(of: "# Changelog\n", with: "# Changelog\n\n## 1.3.1 (Next)\n\n- More.\n"))
    try repository.commit("More", push: true)
    try release(repository, host: host)
    #expect(host.releases.last?.tag == "1.3.1")
  }

  @Test func stopsAtACommitWithoutTheLastRelease() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    try release(repository, host: host)
    try repository.write("work.txt", "Work.\n")
    try repository.commit("Work")
    let between = try repository.git.head()
    try merge(repository, "1.3.0", host: host)
    try repository.gitWork("reset", "--quiet", "--hard", between)
    #expect(
      thrownError { try release(repository, "1.4.0", host: host) }?.message
        == "CHANGELOG.md at this commit has no section of the last release, 1.3.0. Release a commit that has its merged pull request.")
  }

  @Test func stopsWhenTheBranchExists() throws {
    let repository = try fixture()
    defer { repository.remove() }
    try repository.gitWork("push", "--quiet", "origin", "HEAD:refs/heads/release/1.3.0")
    #expect(
      thrownError { try release(repository, host: FakeHost()) }?.message
        == "The branch release/1.3.0 exists, but 1.3.0 is not released. Delete the branch before the release.")
  }

  @Test func stopsWhenABranchLeavesNoRoom() throws {
    let repository = try fixture()
    defer { repository.remove() }
    try repository.gitWork("push", "--quiet", "origin", "HEAD:refs/heads/release")
    #expect(
      thrownError { try release(repository, host: FakeHost()) }?.message
        == "The branch release leaves no room for the branch release/1.3.0 of the release pull request. Rename or delete it.")
  }

  @Test func needsAHostWithPullRequests() throws {
    let repository = try fixture()
    defer { repository.remove() }
    #expect(
      thrownError { try repository.workflow(host: MinimalHost()).run(bump: nil, date: date, dryRun: false) }?.message
        == "This release host cannot find pull requests, which branch-updates pull-request needs.")
    #expect(
      thrownError { try repository.workflow(host: nil).run(bump: nil, date: date, dryRun: false) }?.message
        == "A release through a pull request needs a host that has pull requests, and there is none.")
    #expect(try repository.gitRemote("tag", "--list") == "1.2.0")
  }

  // MARK: Reruns

  @Test func aRerunOpensAMissingPullRequest() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    host.failToOpen = true
    #expect(
      thrownError { try release(repository, host: host) }?.message
        == "Released 1.3.0, but its pull request could not be opened. Opening the pull request failed. Then run spr release 1.3.0 to open it."
    )
    #expect(host.releases.count == 1)
    let pushed = try repository.gitRemote("rev-parse", "release/1.3.0")

    host.failToOpen = false
    let capture = Capture()
    // The commit of the next version is made again at another time, and the pushed one is kept.
    let plan = try release(repository, host: host, capture: capture)
    #expect(plan.pullRequest == "https://github.com/test/package/pull/1")
    #expect(try repository.gitRemote("rev-parse", "release/1.3.0") == pushed)
    #expect(host.proposals.first?.body.contains(pushed) == true)
    #expect(host.releases.count == 1)
    #expect(try repository.git.currentBranch() == "master")
    #expect(try repository.git.changes().isEmpty)
  }

  @Test func aRerunFromALaterCommitOpensAMissingPullRequest() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    host.failToOpen = true
    _ = thrownError { try release(repository, host: host) }
    try repository.gitWork("push", "--quiet", "origin", ":refs/heads/release/1.3.0")
    host.failToOpen = false
    try contribute(repository, "Later.")
    let capture = Capture()
    try release(repository, "1.3.0", host: host, capture: capture, dryRun: true)
    #expect(capture.lines.contains("A pull request from release/1.3.0 would be opened to master."))
    #expect(host.proposals.isEmpty)
    try release(repository, "1.3.0", host: host)
    #expect(
      try repository.gitRemote("log", "--format=%s", "1.3.0^..release/1.3.0")
        == "Preparing next development iteration, 1.3.1.\nRelease 1.3.0")
    #expect(host.proposals.count == 1)
  }

  @Test(arguments: [HostedPullRequest.State.open, .merged, .closed]) func aRerunLeavesAnExistingPullRequest(
    state: HostedPullRequest.State
  ) throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    try release(repository, host: host)
    let url = host.pullRequests[0].pullRequest.url
    host.pullRequests[0].pullRequest = HostedPullRequest(url: url, base: "master", state: state)
    let plan = try release(repository, host: host)
    #expect(plan.pullRequest == url)
    #expect(host.proposals.count == 1)
    #expect(host.releases.count == 1)
  }

  @Test func aRerunStopsAtOtherCommitsOnTheBranch() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    host.failToOpen = true
    _ = thrownError { try release(repository, host: host) }
    host.failToOpen = false
    try repository.gitWork("push", "--quiet", "--force", "origin", "HEAD:refs/heads/release/1.3.0")
    #expect(
      thrownError { try release(repository, host: host) }?.message
        == "Released 1.3.0, but its pull request could not be opened. The branch release/1.3.0 has other commits than the release. Delete the branch. Then run spr release 1.3.0 to open it."
    )
    #expect(host.proposals.isEmpty)
  }

  @Test func aRerunFinishesTheReleaseAndItsPullRequest() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    host.failToCreate = true
    #expect(thrownError { try release(repository, host: host) }?.message.contains("run spr release 1.3.0 to finish") == true)
    #expect(host.proposals.isEmpty)
    #expect(try repository.git.currentBranch() == "master")
    host.failToCreate = false
    try release(repository, host: host)
    #expect(host.releases.map(\.tag) == ["1.3.0"])
    #expect(host.proposals.count == 1)
  }

  // MARK: Preflight, Channels, and the Semantic Workflow

  @Test func preflightReadsTheRules() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: host,
      rules: BranchRules(),
      report: capture.reporter)
    try workflow.preflight(bump: nil, date: date)
    #expect(capture.lines.contains("Verified push access to release/1.3.0."))
    #expect(capture.lines.contains("Checked nil and 1.3.0."))
    #expect(capture.lines.contains("Checked the new branch release/1.3.0."))
  }

  @Test func aChannelBuildWaitsForAnOpenPullRequest() throws {
    let repository = try fixture(#"{"branch-updates": "pull-request", "channels": {"next": {}}}"#)
    defer { repository.remove() }
    let host = FakeHost()
    let build = { try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false, channel: "next") }
    #expect(try build().tag == "1.3.0-next.1")
    #expect(host.proposals.isEmpty)
    try release(repository, host: host)
    try contribute(repository, "Later.")
    #expect(
      thrownError { try build() }?.message
        == "The pull request of the last release, 1.3.0, is still open: https://github.com/test/package/pull/1. Merge it before the next build of the next channel, which takes its version from master."
    )
    try repository.gitWork("checkout", "--quiet", "--", ".")
  }

  @Test func aRerunFinishesAChannelBuildAfterAStableRelease() throws {
    let repository = try fixture(#"{"branch-updates": "pull-request", "channels": {"next": {}}}"#)
    defer { repository.remove() }
    let host = FakeHost()
    let build = { try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false, channel: "next") }
    #expect(try build().tag == "1.3.0-next.1")
    try release(repository, host: host)
    #expect(try build().tag == "1.3.0-next.1")
  }

  @Test func waitsAlsoAfterTheSettingChanges() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    try release(repository, host: host)
    try repository.write("spr.json", try repository.read("spr.json").replacingOccurrences(of: "pull-request", with: "push"))
    try repository.commit("Push to the branch", push: true)
    let next = { try repository.workflow(host: host).plan(bump: .minor, date: date) }
    #expect(
      thrownError { try next() }?.message
        == "The pull request of the last release, 1.3.0, is still open: https://github.com/test/package/pull/1. Merge it before the next release."
    )
    let pullRequests = host.pullRequests
    host.pullRequests = []
    #expect(
      thrownError { try next() }?.message
        == "The last release, 1.3.0, has no pull request into master. To continue, merge the tag 1.3.0 into master, before the next release."
    )
    host.pullRequests = pullRequests
    try merge(repository, "1.3.0", host: host, squash: true)
    try contribute(repository, "Later.")
    #expect(try next().version == Version("1.4.0"))
  }

  @Test func goesBackToTheBranchWhenTheNextVersionFails() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let host = FakeHost()
    let hook = repository.work.appendingPathComponent(".git/hooks/commit-msg")
    try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "#!/bin/sh\n! grep -q Preparing \"$1\"\n".write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    try repository.gitWork("config", "core.hooksPath", hook.deletingLastPathComponent().path)
    #expect(thrownError { try release(repository, host: host) }?.message.contains("run spr release 1.3.0 to finish") == true)
    #expect(try repository.gitWork("branch", "--show-current") == "master")
    #expect(try repository.gitWork("status", "--porcelain").isEmpty)

    try FileManager.default.removeItem(at: hook)
    #expect(try release(repository, "1.3.0", host: host).pullRequest != nil)
  }

  @Test func opensThePullRequestToAMaintenanceBranch() throws {
    let repository = try fixture(#"{"branch-updates": "pull-request", "branches": ["master", "1-2-stable"]}"#)
    defer { repository.remove() }
    let host = FakeHost()
    try repository.gitWork("switch", "--quiet", "-c", "1-2-stable")
    try repository.write("CHANGELOG.md", changelog.replacingOccurrences(of: "1.3.0", with: "1.2.1"))
    try repository.gitWork("commit", "--quiet", "--all", "-m", "Start 1.2.1")
    try repository.gitWork("push", "--quiet", "--set-upstream", "origin", "1-2-stable")
    try release(repository, host: host)
    #expect(host.proposals.map(\.base) == ["1-2-stable"])
    #expect(host.proposals.map(\.branch) == ["release/1.2.1"])
    #expect(thrownError { try release(repository, "1.2.2", host: host) }?.message.contains("is still open") == true)
    try repository.gitWork("switch", "--quiet", "master")
    #expect(try repository.workflow(host: host).plan(bump: nil, date: date).version == Version("1.3.0"))
  }

  @Test(arguments: [false, true]) func releasesAgainWithTheSemanticWorkflow(squash: Bool) throws {
    let repository = try fixture(
      #"{"branch-updates": "pull-request", "workflow": "semantic", "next-version": "patch", "version-references": [{"file": "README.md", "pattern": "from: \"([^\"]+)\""}]}"#
    )
    defer { repository.remove() }
    let host = FakeHost()
    let land = { (subject: String) in
      try repository.write("Feature.txt", subject)
      try repository.commit(subject, push: true)
    }
    try land("feat: add one")
    #expect(try release(repository, host: host).version == Version("1.3.0"))
    try merge(repository, "1.3.0", host: host, squash: squash)
    try land("fix: mend one")
    let second = try release(repository, host: host)
    #expect(second.version == Version("1.3.1"))
    #expect(second.notes.contains("mend one"))
    #expect(!second.notes.contains("add one"))
    #expect(!second.notes.contains("Release 1.3.0"))
  }

  @Test func leavesReleaseCommitsOutOfSemanticReleases() {
    let release = { ReleaseWorkflow.isReleaseCommit(SemanticCommit(sha: "a", message: $0), tagPrefix: "v") }
    #expect(release("Release 1.3.0"))
    #expect(release("Release 1.3.0 (#12)\n\n* Release 1.3.0"))
    #expect(release("Preparing next development iteration, 1.3.1."))
    #expect(release("Preparing next development iteration, 1.3.1. (#12)"))
    #expect(release("Merge pull request #12 from owner/release/v1.3.0\n\nRelease 1.3.0"))
    #expect(!release("Release the thing"))
    #expect(!release("feat: Release 1.3.0"))
    #expect(!release("Merge pull request #12 from owner/feature"))
    #expect(!release("Merge pull request #12 from owner/release/notes"))
  }

  @Test func setsTheOutput() throws {
    let repository = try fixture()
    defer { repository.remove() }
    let output = repository.directory.appendingPathComponent("output")
    try Data("earlier=1\n".utf8).write(to: output)
    let runner = RoutedRunner { executable, arguments in
      guard executable == "gh" else { return nil }
      if arguments.first == "api", arguments.contains("POST"), arguments.contains("repos/{owner}/{repo}/pulls") {
        return CommandResult(status: 0, output: Self.pullRequest(number: 7), error: "")
      }
      if arguments.first == "api", arguments[1].contains("/pulls?") { return CommandResult(status: 0, output: "[]", error: "") }
      return CommandResult(status: 0, output: "", error: "")
    }
    let configuration = try repository.read("spr.json").replacingOccurrences(
      of: #"{"branch-updates""#, with: #"{"destinations": [], "branch-updates""#)
    try repository.write("spr.json", configuration)
    try repository.commit("Release only the tag", push: true)
    let capture = Capture()
    let status = CLI.run(
      arguments: ["release"], directory: repository.work, runner: runner, environment: ["GITHUB_OUTPUT": output.path],
      output: capture.reporter, errorOutput: capture.reporter)
    #expect(status == 0, "\(capture.lines)")
    #expect(try String(contentsOf: output, encoding: .utf8) == "earlier=1\npull-request=https://github.com/owner/name/pull/7\n")
  }

  @Test func reportsThePullRequestOfAReleaseThatFailsLater() throws {
    let repository = try fixture(#"{"branch-updates": "pull-request", "success-command": ["false"]}"#)
    defer { repository.remove() }
    let capture = Capture()
    var workflow = try repository.workflow(host: FakeHost())
    workflow.pullRequestReporter = capture.reporter
    #expect(throws: ReleaseError.self) { try workflow.run(bump: nil, date: date, dryRun: false) }
    #expect(capture.lines == ["https://github.com/test/package/pull/1"])
  }

  // MARK: GitHub

  static func pullRequest(number: Int, repository: String = "\"owner/name\"", state: String = "open", merged: String = "null") -> String {
    let head = repository == "null" ? "null" : "{\"full_name\": \(repository)}"
    return """
      {"html_url": "https://github.com/owner/name/pull/\(number)", "state": "\(state)", "merged_at": \(merged),
       "merge_commit_sha": "c\(number)",
       "head": {"ref": "release/v1.3.0", "repo": \(head)}, "base": {"ref": "main", "repo": {"full_name": "owner/name"}}}
      """
  }

  private func gitHub(_ result: CommandResult) -> (GitHubCLIHost, RoutedRunner) {
    let runner = RoutedRunner { _, _ in result }
    return (GitHubCLIHost(runner: runner, root: URL(fileURLWithPath: "/")), runner)
  }

  @Test func findsPullRequestsOfTheRepositoryOnGitHub() throws {
    let list = [
      Self.pullRequest(number: 4), Self.pullRequest(number: 3, repository: "\"fork/name\""),
      Self.pullRequest(number: 2, repository: "null"), Self.pullRequest(number: 1, state: "closed", merged: "\"2026-12-15T00:00:00Z\""),
      Self.pullRequest(number: 0, state: "closed"),
    ].joined(separator: ",")
    let (host, runner) = gitHub(CommandResult(status: 0, output: "[\(list)]", error: ""))
    let found = try host.pullRequests(from: "release/v1.3.0")
    #expect(found.map(\.state) == [.open, .merged, .closed])
    // GitHub also names the commit of a trial merge, for a pull request that is not merged.
    #expect(found.map(\.mergeCommit) == [nil, "c1", nil])
    #expect(found.first == HostedPullRequest(url: "https://github.com/owner/name/pull/4", base: "main", state: .open))
    #expect(runner.calls.first?.arguments[1].hasPrefix("repos/{owner}/{repo}/pulls?state=all&head={owner}:release") == true)
    #expect(runner.calls.first?.arguments.suffix(2) == ["-H", "X-GitHub-Api-Version: 2022-11-28"])
  }

  @Test func createsPullRequestsOnGitHub() throws {
    let (host, runner) = gitHub(CommandResult(status: 0, output: Self.pullRequest(number: 7), error: ""))
    let proposal = PullRequestProposal(branch: "release/v1.3.0", base: "main", title: "Release 1.3.0", body: "@file")
    #expect(try host.createPullRequest(proposal).url == "https://github.com/owner/name/pull/7")
    #expect(
      runner.calls.first?.arguments == [
        "api", "--method", "POST", "repos/{owner}/{repo}/pulls", "-f", "title=Release 1.3.0", "-f", "head=release/v1.3.0", "-f",
        "base=main", "-f", "body=@file",
      ])
  }

  @Test(arguments: [
    (
      "GitHub Actions is not permitted to create or approve pull requests",
      "Allow GitHub Actions to create pull requests in the Actions settings of the repository."
    ),
    ("Resource not accessible by integration", "Grant pull-requests: write to the release job."),
    ("Bad gateway", "Bad gateway."),
  ]) func explainsARefusedPullRequest(error: String, advice: String) {
    let (host, _) = gitHub(CommandResult(status: 1, output: "", error: error))
    let proposal = PullRequestProposal(branch: "b", base: "main", title: "t", body: "b")
    let message = thrownError { try host.createPullRequest(proposal) }?.message
    #expect(message?.hasPrefix("GitHub refused the pull request: \(error)") == true)
    #expect(message?.hasSuffix(advice) == true)
  }

  @Test(arguments: ["true", "false", nil]) func readsTheActionsSetting(value: String?) throws {
    let runner = RoutedRunner { _, arguments in
      guard arguments.contains("repos/owner/name/actions/permissions/workflow") else {
        return CommandResult(status: 0, output: "", error: "")
      }
      return CommandResult(status: value == nil ? 1 : 0, output: value.map { "\($0)\n" } ?? "", error: "HTTP 403")
    }
    let rules = GitHubRepositoryRules(runner: runner, root: URL(fileURLWithPath: "/"), repository: "owner/name")
    if value == "false" {
      let message = thrownError { try rules.check(pullRequestBranch: "release/v1.3.0") }?.message
      #expect(message?.hasPrefix("GitHub Actions may not create pull requests in this repository.") == true)
      #expect(message?.contains("set branch-updates to none") == true)
      return
    }
    let report = try rules.check(pullRequestBranch: "release/v1.3.0")
    #expect(report.first == "Verified that no GitHub rule blocks creating release/v1.3.0.")
    #expect(report.last?.hasPrefix(value == nil ? "Warning: the token cannot read" : "Verified that GitHub Actions may") == true)
  }

  @Test(arguments: [false, true]) func readsWhetherStatusChecksHoldANewBranch(onCreation: Bool) throws {
    let runner = RoutedRunner { _, arguments in
      let endpoint = arguments.first { $0.hasPrefix("repos/") } ?? ""
      let output =
        endpoint.contains("/rules/branches/")
        ? "5 required_status_checks \(!onCreation)\n"
        : endpoint.contains("/rulesets/5") ? #"{"name": "Checks", "current_user_can_bypass": "never"}"# : ""
      return CommandResult(status: 0, output: output, error: "")
    }
    let rules = GitHubRepositoryRules(runner: runner, root: URL(fileURLWithPath: "/"), repository: "owner/name")
    let message = thrownError { _ = try rules.check(pullRequestBranch: "release/v1.3.0") }?.message
    #expect((message != nil) == onCreation)
    // A push to a branch that exists needs the checks either way.
    #expect(thrownError { _ = try rules.check(branch: "main", tag: nil) } != nil)
  }

  @Test func namesTheRuleOfTheNewBranch() {
    let runner = RoutedRunner { _, arguments in
      let endpoint = arguments.first { $0.hasPrefix("repos/") } ?? ""
      let output =
        endpoint.contains("/rules/branches/")
        ? "5 creation\n5 pull_request\n" : endpoint.contains("/rulesets/5") ? #"{"name": "Names", "current_user_can_bypass": "never"}"# : ""
      return CommandResult(status: 0, output: output, error: "")
    }
    let rules = GitHubRepositoryRules(runner: runner, root: URL(fileURLWithPath: "/"), repository: "owner/name")
    #expect(
      thrownError { try rules.check(pullRequestBranch: "release/v1.3.0") }?.message
        == "GitHub rules would reject the branch of the release pull request: branch release/v1.3.0: ruleset \"Names\" requires creation. Or set branch-updates to none in spr.json, which pushes only the tag."
    )
  }

  @Test func leavesReleasePullRequestsOutOfGeneratedNotes() {
    let link = "https://github.com/owner/name/pull"
    let body = """
      <!-- Release notes -->

      ## What's Changed
      * Release 1.2.0 by @github-actions[bot] in \(link)/1
      * Release the thing by @someone in \(link)/2

      ### Other
      * Release 1.2.1 by @github-actions[bot] in \(link)/3

      ## New Contributors
      * @github-actions[bot] made their first contribution in \(link)/1

      **Full Changelog**: https://github.com/owner/name/compare/v1.1.0...v1.3.0
      """
    #expect(
      GitHubReleaseNotes.withoutReleases(body) == """
        <!-- Release notes -->

        ## What's Changed
        * Release the thing by @someone in \(link)/2

        **Full Changelog**: https://github.com/owner/name/compare/v1.1.0...v1.3.0
        """)
    let only = "## What's Changed\n* Release 1.2.0 by @a in \(link)/1\n\n**Full Changelog**: x"
    #expect(GitHubReleaseNotes.withoutReleases(only) == "**Full Changelog**: x")
    #expect(GitHubReleaseNotes.withoutReleases("## A\n\ntext\n") == "## A\n\ntext\n")
  }
}

private struct BranchRules: RepositoryRulesChecking {
  func check(branch: String?, tag: String?) throws -> [String] { ["Checked \(branch ?? "nil") and \(tag ?? "nil")."] }
  func check(pullRequestBranch: String) throws -> [String] { ["Checked the new branch \(pullRequestBranch)."] }
}
