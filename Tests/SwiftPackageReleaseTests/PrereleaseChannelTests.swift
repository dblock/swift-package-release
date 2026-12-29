import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct PrereleaseChannelTests {
  let date = "2026/12/15"

  /// The configuration of the release tests, a podspec version reference and a README release reference, with the `next` channel.
  static let configuration = """
    {
      "channels": { "next": {} },
      "version-references": [{ "file": "X.podspec", "pattern": "s\\\\.version = \\"([^\\"]+)\\"" }],
      "release-references": [{ "file": "README.md", "pattern": "from: \\"([^\\"]+)\\"" }],
      "validation": [["true"]]
    }
    """

  private func repository(
    configuration: String = PrereleaseChannelTests.configuration, changelog: String = TestRepository.changelog,
    tags: [String] = ["1.2.0"]
  ) throws -> TestRepository {
    let repository = try TestRepository(
      changelog: changelog, files: ReleaseWorkflowTests.files, configuration: configuration, tags: tags)
    // A commit after the tags, as CI builds, so that no tag points at it.
    try repository.write("Sources.swift", "// Work.\n")
    try repository.commit("Work")
    return repository
  }

  private func workflow(
    _ repository: TestRepository, host: ReleaseHost? = FakeHost(), runner: CommandRunner = ProcessRunner(),
    releaseNotes: ReleaseNotesProvider? = nil, capture: Capture = Capture()
  ) throws -> ReleaseWorkflow {
    ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: runner, host: host,
      releaseNotes: releaseNotes, report: capture.reporter)
  }

  // MARK: Names and versions

  @Test(arguments: ["next", "nightly", "next-2", "a", "beta2"])
  func acceptsAChannelName(_ name: String) {
    #expect(PrereleaseChannel.isValid(name))
  }

  @Test(arguments: ["", "Next", "2next", "-next", "next.1", "next_1", "nëxt", "next 1"])
  func refusesAChannelName(_ name: String) {
    #expect(!PrereleaseChannel.isValid(name))
  }

  @Test func numbersTheBuildsOfAChannel() throws {
    #expect(PrereleaseChannel.build(of: try #require(Version("1.3.0-next.14")), channel: "next") == 14)
    #expect(PrereleaseChannel.build(of: try #require(Version("1.3.0-next.0")), channel: "next") == 0)
    for other in ["1.3.0-next", "1.3.0-next.1.1", "1.3.0-nightly.1", "1.3.0-next.a", "1.3.0-rc.1", "1.3.0"] {
      #expect(PrereleaseChannel.build(of: try #require(Version(other)), channel: "next") == nil, "\(other)")
    }
    #expect(PrereleaseChannel.version(try #require(Version("1.3.0")), channel: "next", build: 2).description == "1.3.0-next.2")
  }

  @Test func readsTheChannelsFromTheConfiguration() throws {
    let data = Data(
      #"{ "channels": { "next": {}, "nightly": { "destinations": ["github", "swift-package-index"] }, "tags": { "destinations": [] } } }"#
        .utf8)
    let channels = try JSONDecoder().decode(Configuration.self, from: data).channels
    #expect(channels["next"] == Configuration.Channel(destinations: [.github]))
    #expect(channels["nightly"] == Configuration.Channel(destinations: [.github, .swiftPackageIndex]))
    #expect(channels["tags"] == Configuration.Channel(destinations: []))
    #expect(Configuration().channels.isEmpty)
  }

  @Test(arguments: [
    (
      #"{ "channels": { "Next": {} } }"#,
      "Invalid spr.json: the channel \"Next\" must be lowercase letters, digits, and hyphens, and start with a letter."
    ),
    (
      #"{ "channels": { "": {} } }"#,
      "Invalid spr.json: the channel \"\" must be lowercase letters, digits, and hyphens, and start with a letter."
    ),
    (#"{ "channels": { "minor": {} } }"#, "Invalid spr.json: minor is a bump, so it cannot name a channel."),
    (#"{ "channels": { "next": { "publish": true } } }"#, "Invalid spr.json: unknown key \"publish\" in channels.next."),
    (#"{ "channels": { "next": null } }"#, "Invalid spr.json: channels.next must be an object, such as {}."),
    (
      #"{ "channels": { "next": { "destinations": ["npm"] } } }"#,
      "Invalid spr.json: unknown destination \"npm\" in channels.next.destinations. Use github, swift-package-index."
    ),
    (
      #"{ "channels": { "next": { "destinations": ["github", "github"] } } }"#,
      "Invalid spr.json: destination \"github\" is listed twice in channels.next.destinations."
    ),
    (
      #"{ "assets": ["a.zip"], "package-command": ["true"], "artifact-check-command": ["true"], "channels": { "next": { "destinations": [] } } }"#,
      "Invalid spr.json: assets are attached to the GitHub Release, so channels.next needs the github destination."
    ),
  ])
  func refusesAnInvalidChannelInTheConfiguration(_ json: String, _ message: String) throws {
    #expect(thrownError { _ = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8)) }?.message == message)
  }

  // MARK: Builds

  @Test func tagsACommitOnNoBranchThatSetsTheVersionReferences() throws {
    let repository = try repository()
    defer { repository.remove() }
    let source = try repository.gitWork("rev-parse", "HEAD")
    let changelog = try repository.read("CHANGELOG.md")
    let host = FakeHost()
    let capture = Capture()
    let plan = try workflow(repository, host: host, capture: capture).run(bump: nil, date: date, dryRun: false, channel: "next")

    #expect(plan.version.description == "1.3.0-next.1")
    #expect(plan.next.description == "1.3.0")
    #expect(plan.tag == "1.3.0-next.1")
    #expect(plan.channel == "next")
    #expect(plan.earlierBuild == nil)
    // The tag is on a commit on top of the source that only sets the version references.
    let tagged = try repository.gitRemote("rev-list", "-n", "1", "1.3.0-next.1")
    #expect(try repository.gitRemote("rev-parse", "\(tagged)^") == source)
    #expect(try repository.gitRemote("log", "--format=%s", "-1", tagged) == "Release 1.3.0-next.1")
    #expect(try repository.gitRemote("diff", "--name-only", source, tagged) == "X.podspec")
    #expect(try repository.gitRemote("show", "1.3.0-next.1:X.podspec") == "s.version = \"1.3.0-next.1\"")
    // Nothing is pushed to a branch, and the checkout is back on its branch with its files as they were.
    #expect(try repository.gitRemote("for-each-ref", "--format=%(refname)", "refs/heads") == "refs/heads/master")
    #expect(try repository.gitRemote("rev-parse", "master") == source)
    #expect(try repository.gitWork("rev-parse", "--abbrev-ref", "HEAD") == "master")
    #expect(try repository.gitWork("rev-parse", "HEAD") == source)
    #expect(try repository.gitWork("status", "--porcelain").isEmpty)
    #expect(try repository.read("CHANGELOG.md") == changelog)
    #expect(try repository.read("X.podspec") == "s.version = \"1.2.0\"\n")
    #expect(try repository.gitRemote("show", "1.3.0-next.1:README.md").contains("from: \"1.2.0\""))
    // The tag keeps the notes, and the GitHub Release is a prerelease that is never the latest.
    #expect(try repository.gitRemote("cat-file", "-p", "1.3.0-next.1").hasSuffix("Release 1.3.0-next.1\n\n- Added a thing."))
    #expect(
      host.releases == [
        FakeHost.Release(tag: "1.3.0-next.1", title: "1.3.0-next.1", notes: "- Added a thing.", latest: false, prerelease: true)
      ])
    #expect(capture.text.contains("Releasing 1.3.0-next.1, a build of the next prerelease channel for 1.3.0, as tag 1.3.0-next.1"))
    #expect(capture.text.contains("Pushed 1.3.0-next.1 to origin, and no branch."))
    #expect(capture.text.contains("Verified the tag and the GitHub Release."))
  }

  @Test func tagsTheSourceCommitWithoutVersionReferences() throws {
    let repository = try repository(configuration: #"{ "channels": { "next": {} }, "tag-prefix": "v" }"#, tags: ["v1.2.0"])
    defer { repository.remove() }
    let source = try repository.gitWork("rev-parse", "HEAD")
    let capture = Capture()
    let plan = try workflow(repository, capture: capture).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(plan.tag == "v1.3.0-next.1")
    #expect(try repository.gitRemote("rev-list", "-n", "1", "v1.3.0-next.1") == source)
    #expect(try repository.gitRemote("rev-parse", "master") == source)
    #expect(capture.text.contains("Tagged \(source.prefix(7)) as v1.3.0-next.1."))
  }

  @Test func numbersTheBuildAfterTheHighestOfItsRelease() throws {
    // A gap, another channel, a manual prerelease, and builds of another release do not change the number.
    let repository = try repository(tags: [
      "1.2.0", "1.3.0-next.1", "1.3.0-next.5", "1.3.0-nightly.9", "1.3.0-beta.7", "1.2.1-next.12", "1.3.0-next", "1.3.0-next.6.1",
    ])
    defer { repository.remove() }
    let plan = try workflow(repository).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(plan.tag == "1.3.0-next.6")
    // Builds of other channels are prereleases like any other, so they count as releases.
    #expect(plan.latest?.description == "1.3.0-nightly.9")
  }

  @Test func numbersFromTheRemoteTags() throws {
    let repository = try repository()
    defer { repository.remove() }
    // Another runner pushed a build, which this checkout has not fetched.
    try repository.gitRemote("tag", "1.3.0-next.3", "master~1")
    let plan = try workflow(repository).plan(bump: nil, date: date, channel: "next")
    #expect(plan.tag == "1.3.0-next.4")
  }

  @Test func refusesATagThatExistsOnlyHere() throws {
    let repository = try repository()
    defer { repository.remove() }
    try repository.gitWork("tag", "1.3.0-next.1", "HEAD~1")
    #expect(
      thrownError { _ = try workflow(repository).plan(bump: nil, date: date, channel: "next") }?.message
        == "The tag 1.3.0-next.1 exists here but not on origin. Delete it, since builds are numbered from the tags on origin.")
  }

  @Test func buildsFromACommitBehindTheTip() throws {
    let repository = try repository()
    defer { repository.remove() }
    let source = try repository.gitWork("rev-parse", "HEAD")
    // A newer commit was pushed while CI tested this one.
    let other = try repository.clone()
    try repository.git(in: other, "commit", "--quiet", "--allow-empty", "-m", "Newer")
    try repository.git(in: other, "push", "--quiet", "origin", "master")
    let plan = try workflow(repository).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(try repository.gitRemote("rev-parse", "\(plan.tag)^{commit}^") == source)
    #expect(try repository.gitRemote("log", "--format=%s", "-1", "master") == "Newer")
  }

  @Test func refusesACommitThatIsNotPushed() throws {
    let repository = try repository()
    defer { repository.remove() }
    try repository.write("Sources.swift", "// More.\n")
    try repository.commit("Local", push: false)
    #expect(
      thrownError { _ = try workflow(repository).plan(bump: nil, date: date, channel: "next") }?.message
        == "The checkout is not in the history of origin/master. Push it first.")
  }

  @Test func refusesABranchThatIsNotListed() throws {
    let repository = try repository()
    defer { repository.remove() }
    try repository.gitWork("switch", "--quiet", "-c", "feature")
    try repository.gitWork("push", "--quiet", "origin", "feature")
    #expect(
      thrownError { _ = try workflow(repository).plan(bump: nil, date: date, channel: "next") }?.message
        == "Builds of the next channel are made from master, but the checkout is on feature.")
  }

  @Test func buildsFromAListedMaintenanceBranch() throws {
    let configuration = #"{ "channels": { "next": {} }, "branches": ["master", "1-2-stable"] }"#
    let repository = try repository(
      configuration: configuration, changelog: TestRepository.changelog.replacingOccurrences(of: "## 1.3.0 (Next)", with: "## Next"),
      tags: ["1.2.0"])
    defer { repository.remove() }
    try repository.gitWork("tag", "2.0.0")
    try repository.gitWork("push", "--quiet", "origin", "2.0.0")
    try repository.gitWork("switch", "--quiet", "-c", "1-2-stable", "1.2.0")
    try repository.gitWork("push", "--quiet", "origin", "1-2-stable")
    let host = FakeHost()
    let plan = try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(plan.maintenance)
    #expect(plan.tag == "1.2.1-next.1")
    #expect(try repository.gitWork("rev-parse", "--abbrev-ref", "HEAD") == "1-2-stable")
    #expect(host.releases.first?.latest == false)
  }

  // MARK: The release a build leads to

  @Test func leadsToTheNextPatchWithoutAVersionInTheHeading() throws {
    let repository = try repository(
      changelog: TestRepository.changelog.replacingOccurrences(of: "## 1.3.0 (Next)", with: "## Next"))
    defer { repository.remove() }
    #expect(try workflow(repository).plan(bump: nil, date: date, channel: "next").tag == "1.2.1-next.1")
  }

  @Test func leadsToTheFinalReleaseOfAPrerelease() throws {
    let repository = try repository(
      changelog: PrereleaseTests.changelog("1.3.0-rc.2"), tags: ["1.2.0", "1.3.0-rc.1"])
    defer { repository.remove() }
    #expect(try workflow(repository).plan(bump: nil, date: date, channel: "next").tag == "1.3.0-next.1")
  }

  @Test func leadsToTheReleaseThatTheLatestPrereleaseLeadsTo() throws {
    let repository = try repository(
      configuration: #"{ "channels": { "next": {} }, "changelog-format": "github-release-notes" }"#,
      tags: ["1.2.0", "1.3.0-rc.1", "1.3.0-next.1"])
    defer { repository.remove() }
    let notes = FakeNotes()
    let plan = try workflow(repository, releaseNotes: notes).plan(bump: nil, date: date, channel: "next")
    #expect(plan.tag == "1.3.0-next.2")
    #expect(plan.notes == notes.text)
    // Generated notes start at the previous tag of any kind, here the build before.
    #expect(notes.requests.map(\.previousTag) == ["1.3.0-next.1"])
  }

  @Test func refusesAReleaseThatIsNotGreaterThanTheLatest() throws {
    let repository = try repository(changelog: PrereleaseTests.changelog("1.2.0"))
    defer { repository.remove() }
    #expect(
      thrownError { _ = try workflow(repository).plan(bump: nil, date: date, channel: "next") }?.message
        == "The next release, 1.2.0, must be greater than the latest release, 1.2.0.")
  }

  @Test func needsAVersionBeforeTheFirstRelease() throws {
    let repository = try repository(
      changelog: TestRepository.changelog.replacingOccurrences(of: "## 1.3.0 (Next)", with: "## Next"), tags: [])
    defer { repository.remove() }
    #expect(
      thrownError { _ = try workflow(repository).plan(bump: nil, date: date, channel: "next") }?.message
        == "There is no release yet, so name the version that the builds lead to in the changelog heading, such as ## 1.0.0 (Next).")
  }

  @Test func refusesABumpWithAChannel() throws {
    let repository = try repository()
    defer { repository.remove() }
    #expect(
      thrownError { _ = try workflow(repository).plan(bump: .minor, date: date, channel: "next") }?.message
        == "A build of the next channel takes its version from the next release, so give no bump with it.")
  }

  @Test(arguments: [("feat: new", "1.3.0-next.1"), ("chore: tidy", "1.2.1-next.1")])
  func leadsToTheSemanticRelease(_ message: String, _ tag: String) throws {
    let repository = try repository(configuration: #"{ "workflow": "semantic", "channels": { "next": {} } }"#)
    defer { repository.remove() }
    try repository.write("Sources.swift", "// \(message)\n")
    try repository.commit(message)
    let plan = try workflow(repository).plan(bump: nil, date: date, channel: "next")
    #expect(plan.tag == tag)
    #expect(plan.notes.contains(message.hasPrefix("feat") ? "### Features\n\n- new" : "### Other Changes\n\n- Work"))
  }

  // MARK: Releases ignore builds

  @Test func releasesIgnoreTheBuildsOfTheChannel() throws {
    let repository = try repository(
      changelog: PrereleaseTests.changelog("1.2.1"), tags: ["1.2.0", "1.3.0-next.4"])
    defer { repository.remove() }
    let workflow = try workflow(repository)
    #expect(try workflow.latestVersion()?.description == "1.2.0")
    let plan = try workflow.plan(bump: nil, date: date)
    #expect(plan.version.description == "1.2.1")
    #expect(plan.channel == nil)
  }

  // MARK: Opt-in and arguments

  @Test func needsTheChannelInTheConfiguration() throws {
    let repository = try repository(configuration: "{}")
    defer { repository.remove() }
    #expect(
      thrownError { _ = try workflow(repository).plan(bump: nil, date: date, channel: "next") }?.message
        == "next is not a channel in spr.json, which declares none. Declare it in \"channels\" to release builds to it.")
  }

  @Test func refusesAnotherChannel() throws {
    let repository = try repository(configuration: #"{ "channels": { "next": {}, "beta": {} } }"#)
    defer { repository.remove() }
    #expect(
      thrownError { _ = try workflow(repository).plan(bump: nil, date: date, channel: "nightly") }?.message
        == "nightly is not a channel in spr.json, which declares beta, next.")
    #expect(
      thrownError { _ = try workflow(repository).plan(bump: nil, date: date, channel: "Next") }?.message
        == "The prerelease channel \"Next\" must be lowercase letters, digits, and hyphens, and start with a letter.")
  }

  @Test func ignoresTheBuildsOfEveryDeclaredChannel() throws {
    let repository = try repository(
      configuration: #"{ "channels": { "next": {}, "beta": {} } }"#, tags: ["1.2.0", "1.3.0-next.4", "1.3.0-beta.2"])
    defer { repository.remove() }
    #expect(try workflow(repository).latestVersion()?.description == "1.2.0")
  }

  @Test func tagsOnlyWithoutDestinations() throws {
    let repository = try repository(configuration: #"{ "channels": { "next": { "destinations": [] } } }"#)
    defer { repository.remove() }
    let capture = Capture()
    let plan = try workflow(repository, host: nil, capture: capture).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(try repository.gitRemote("tag", "--list", plan.tag) == plan.tag)
    #expect(capture.text.contains("Verified the tag."))
    #expect(!capture.text.contains("GitHub Release"))
  }

  @Test func checksThePackageIndexWhenTheChannelSaysSo() throws {
    let repository = try repository(configuration: #"{ "channels": { "next": { "destinations": ["github", "swift-package-index"] } } }"#)
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let index = FakeIndex()
    index.status = .indexed
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: FakeHost(),
      index: index, report: capture.reporter)
    _ = try workflow.run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(capture.text.contains("The Swift Package Index lists"))
  }

  @Test func needsAHostForTheGitHubDestinationOfAChannel() throws {
    let repository = try repository()
    defer { repository.remove() }
    #expect(
      thrownError { _ = try workflow(repository, host: nil).plan(bump: nil, date: date, channel: "next") }?.message
        == "The github destination is configured but there is no host to create the release.")
  }

  @Test func doesNotNeedChangelogEntries() throws {
    let repository = try repository(
      changelog: "# Changelog\n\n## 1.3.0 (Next)\n\n- Your contribution here.\n\n## 1.2.0 (2026/01/01)\n\n- Old thing.\n")
    defer { repository.remove() }
    let plan = try workflow(repository).plan(bump: nil, date: date, channel: "next")
    #expect(plan.notes == "No changes in CHANGELOG.md since 1.2.0.")
  }

  // MARK: Collisions, failures, and reruns

  @Test func failsWhenTheTagAppearsMeanwhile() throws {
    let repository = try repository()
    defer { repository.remove() }
    let remote = repository.remote
    let runner = HookRunner { arguments in
      // Another build pushes the same tag just before this one.
      if arguments == ["push", "--quiet", "origin", "refs/tags/1.3.0-next.1"] {
        _ = try ProcessRunner().output("git", ["tag", "1.3.0-next.1", "master~1"], in: remote)
      }
    }
    let host = FakeHost()
    let error = thrownError {
      _ = try workflow(repository, host: host, runner: runner).run(bump: nil, date: date, dryRun: false, channel: "next")
    }
    #expect(
      error?.message.hasSuffix(
        "The tag 1.3.0-next.1 appeared on origin while this build ran. Run the builds of a channel one at a time, in a concurrency group.")
        == true)
    #expect(host.releases.isEmpty)
    #expect(try repository.gitRemote("rev-parse", "master") == repository.gitWork("rev-parse", "HEAD"))
    #expect(try repository.gitWork("rev-parse", "--abbrev-ref", "HEAD") == "master")
  }

  @Test func leavesNothingWhenACheckFails() throws {
    let repository = try repository(
      configuration:
        #"{ "channels": { "next": {} }, "version-references": [{ "file": "X.podspec", "pattern": "s\\.version = \"([^\"]+)\"" }], "validation": [["false"]] }"#
    )
    defer { repository.remove() }
    let source = try repository.gitWork("rev-parse", "HEAD")
    let error = thrownError { _ = try workflow(repository).run(bump: nil, date: date, dryRun: false, channel: "next") }
    #expect(error?.message == "false failed with status 1.")
    #expect(try repository.gitWork("rev-parse", "--abbrev-ref", "HEAD") == "master")
    #expect(try repository.gitWork("rev-parse", "HEAD") == source)
    #expect(try repository.gitWork("status", "--porcelain").isEmpty)
    #expect(try repository.gitWork("tag", "--list", "1.3.0-next.*").isEmpty)
    #expect(try repository.gitRemote("tag", "--list", "1.3.0-next.*").isEmpty)
  }

  @Test func changesNothingInADryRun() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    let capture = Capture()
    let plan = try workflow(repository, host: host, capture: capture).run(bump: nil, date: date, dryRun: true, channel: "next")
    #expect(plan.tag == "1.3.0-next.1")
    #expect(host.releases.isEmpty)
    #expect(try repository.gitRemote("tag", "--list", "1.3.0-next.*").isEmpty)
    #expect(try repository.gitWork("tag", "--list", "1.3.0-next.*").isEmpty)
    #expect(capture.text.contains("The version references would be set to 1.3.0-next.1 in a commit on no branch"))
    #expect(try repository.git.currentBranch() == "master")
    #expect(try repository.git.isClean())
    #expect(capture.text.contains("Dry run: nothing was changed."))
  }

  @Test func finishesTheBuildAnEarlierRunTagged() throws {
    let configuration = """
      {
        "channels": { "next": {} },
        "version-references": [{ "file": "X.podspec", "pattern": "s\\\\.version = \\"([^\\"]+)\\"" }],
        "package-command": ["sh", "-c", "mkdir -p .build/out && printf 'zip %s' \\"$SPR_RELEASE_VERSION\\" > .build/out/App.zip"],
        "artifact-check-command": ["true"],
        "assets": [".build/out/*.zip"]
      }
      """
    let repository = try repository(configuration: configuration)
    defer { repository.remove() }
    try repository.write(".gitignore", ".build/\n")
    try repository.commit("Ignore .build")
    try repository.pretendToBeOnGitHub()
    let host = FakeHost()
    let first = try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false, channel: "next")
    let tagged = try repository.gitRemote("rev-list", "-n", "1", first.tag)
    #expect(host.uploads == ["App.zip", "example-1.3.0-next.1.assets.json"])

    // The run stopped before the GitHub Release, and runs again for the same commit.
    host.removeReleases()
    let capture = Capture()
    let second = try workflow(repository, host: host, capture: capture).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(second.tag == "1.3.0-next.1")
    #expect(second.earlierBuild == tagged)
    #expect(second.notes == "- Added a thing.")
    #expect(try repository.gitRemote("rev-list", "-n", "1", second.tag) == tagged)
    #expect(host.releases.map(\.tag) == ["1.3.0-next.1"])
    // The same files are rebuilt from the tagged commit, and kept since they match.
    #expect(host.uploads == ["App.zip", "example-1.3.0-next.1.assets.json"])
    #expect(capture.text.contains("An earlier run already tagged 1.3.0-next.1 at \(tagged.prefix(7)) for this commit"))
    #expect(try repository.gitWork("rev-parse", "--abbrev-ref", "HEAD") == "master")

    // A different file is never replaced.
    host.assets["1.3.0-next.1"]?["App.zip"] = "0"
    let error = thrownError { _ = try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false, channel: "next") }
    #expect(error?.message.hasPrefix("The asset App.zip differs.") == true)

    // A new commit gets the next build.
    try repository.write("Sources.swift", "// Newer.\n")
    try repository.commit("Newer")
    #expect(try workflow(repository, host: host).plan(bump: nil, date: date, channel: "next").tag == "1.3.0-next.2")
  }

  @Test func finishesAnEarlierBuildOfTheSourceCommit() throws {
    let repository = try repository(configuration: #"{ "channels": { "next": {} } }"#)
    defer { repository.remove() }
    let host = FakeHost()
    _ = try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false, channel: "next")
    let plan = try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(plan.tag == "1.3.0-next.1")
    #expect(try plan.earlierBuild == repository.gitWork("rev-parse", "HEAD"))
    #expect(host.releases.count == 1)
  }

  @Test func finishesAnEarlierBuildAfterItsVersionIsReleased() throws {
    let repository = try repository(
      configuration: #"{ "channels": { "next": {} } }"#, changelog: "# Changelog\n\n## Next\n\n- Added a thing.\n")
    defer { repository.remove() }
    let host = FakeHost()
    _ = try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false, channel: "next")
    // The next release of this commit is now 1.2.2.
    try repository.gitWork("tag", "1.2.1")
    try repository.gitWork("push", "--quiet", "origin", "1.2.1")
    let plan = try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(plan.tag == "1.2.1-next.1")
    #expect(host.releases.map(\.tag) == ["1.2.1-next.1"])
  }

  @Test func doesNotTakeTheBuildOfTheNextCommit() throws {
    let repository = try repository()
    defer { repository.remove() }
    let source = try repository.gitWork("rev-parse", "HEAD")
    // A build without changes to commit is tagged at the commit of the branch.
    try repository.write("Sources.swift", "// Newer.\n")
    try repository.commit("Newer")
    try repository.gitWork("tag", "--annotate", "--message", "Notes", "1.3.0-next.1")
    try repository.gitWork("push", "--quiet", "origin", "1.3.0-next.1")
    try repository.gitWork("reset", "--quiet", "--hard", source)
    #expect(try workflow(repository).plan(bump: nil, date: date, channel: "next").tag == "1.3.0-next.2")
  }

  @Test func finishesABuildThatThisCheckoutHasNotFetched() throws {
    let repository = try repository()
    defer { repository.remove() }
    // Another runner made the build, so this checkout has neither its tag nor its commit.
    let other = try repository.clone()
    let host = FakeHost()
    let first = try ReleaseWorkflow(
      root: other, configuration: try Configuration.load(from: other), runner: ProcessRunner(), host: host
    ).run(bump: nil, date: date, dryRun: false, channel: "next")
    let tagged = try repository.gitRemote("rev-list", "-n", "1", first.tag)
    #expect(try repository.gitWork("tag", "--list", first.tag).isEmpty)

    // A dry run reads the notes from the remote tag, and leaves no tag here.
    let dry = try workflow(repository, host: host).run(bump: nil, date: date, dryRun: true, channel: "next")
    #expect(dry.earlierBuild == tagged)
    #expect(dry.notes == "- Added a thing.")
    #expect(try repository.gitWork("tag", "--list", first.tag).isEmpty)

    host.removeReleases()
    let plan = try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(plan.tag == "1.3.0-next.1")
    #expect(host.releases.map(\.tag) == ["1.3.0-next.1"])
  }

  @Test func refusesToFinishALightweightTag() throws {
    let repository = try repository(configuration: #"{ "channels": { "next": {} } }"#)
    defer { repository.remove() }
    try repository.gitRemote("tag", "1.3.0-next.1", "master")
    #expect(
      thrownError { _ = try workflow(repository).plan(bump: nil, date: date, channel: "next") }?.message
        == "The tag 1.3.0-next.1 is not an annotated tag, so it was not made by spr, which cannot finish it.")
  }

  @Test func reportsAFailedPush() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    let runner = SelectiveRunner(failing: { $0.starts(with: ["git", "push"]) && !$0.contains("--dry-run") })
    let error = thrownError {
      _ = try workflow(repository, host: host, runner: runner).run(bump: nil, date: date, dryRun: false, channel: "next")
    }
    #expect(error?.message == "git push --quiet origin refs/tags/1.3.0-next.1 failed with status 1: simulated failure")
    #expect(host.releases.isEmpty)
    #expect(try repository.gitWork("rev-parse", "--abbrev-ref", "HEAD") == "master")
  }

  @Test func saysToRunAgainWhenAStepAfterThePushFails() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    host.hidesReleases = true
    let error = thrownError { _ = try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false, channel: "next") }
    #expect(
      error?.message
        == "The GitHub Release 1.3.0-next.1 does not exist. The tag 1.3.0-next.1 is pushed, so run the build again to finish it.")
  }

  @Test func buildsAfterAPatchFromAMaintenanceBranch() throws {
    let repository = try repository(configuration: #"{ "channels": { "next": {} }, "branches": ["master", "1-2-stable"] }"#)
    defer { repository.remove() }
    // 1.2.1 was released from 1-2-stable, so it is the highest tag, but not in the history of master.
    try repository.gitWork("switch", "--quiet", "-c", "1-2-stable", "1.2.0")
    try repository.write("Fix.swift", "// Fix.\n")
    try repository.gitWork("add", "--all")
    try repository.gitWork("commit", "--quiet", "-m", "Fix")
    try repository.gitWork("tag", "1.2.1")
    try repository.gitWork("push", "--quiet", "origin", "1-2-stable", "1.2.1")
    try repository.gitWork("switch", "--quiet", "master")
    #expect(try workflow(repository).plan(bump: nil, date: date, channel: "next").tag == "1.3.0-next.1")
  }

  @Test func refusesAMaintenanceCommitOlderThanItsLatestRelease() throws {
    let repository = try repository(
      configuration: #"{ "channels": { "next": {} }, "branches": ["master", "1-2-stable"] }"#,
      changelog: "## 1.2.1 (Next)\n\n- Fixed a thing.\n")
    defer { repository.remove() }
    try repository.gitWork("switch", "--quiet", "-c", "1-2-stable", "1.2.0")
    let old = try repository.gitWork("rev-parse", "HEAD")
    try repository.write("Fix.swift", "// Fix.\n")
    try repository.gitWork("add", "--all")
    try repository.gitWork("commit", "--quiet", "-m", "Fix")
    try repository.gitWork("tag", "1.2.1")
    try repository.gitWork("push", "--quiet", "origin", "1-2-stable", "1.2.1")
    try repository.gitWork("reset", "--quiet", "--hard", old)
    #expect(
      thrownError { _ = try workflow(repository).plan(bump: nil, date: date, channel: "next") }?.message
        == "The latest release, 1.2.1, is not in the history of this commit, which is older. Builds follow releases, so build a newer commit."
    )
  }

  @Test func buildsDespiteAHigherManualPrerelease() throws {
    let repository = try repository()
    defer { repository.remove() }
    let old = try repository.gitWork("rev-parse", "HEAD")
    try repository.gitWork("commit", "--quiet", "--allow-empty", "-m", "Newer")
    try repository.gitWork("tag", "1.4.0-beta.1")
    try repository.gitWork("push", "--quiet", "origin", "master", "1.4.0-beta.1")

    let heading = try workflow(repository).plan(bump: nil, date: date, channel: "next")
    // An older commit too, since a prerelease is no release that builds follow.
    try repository.gitWork("switch", "--quiet", "--detach", old)
    try repository.gitWork("switch", "--quiet", "-C", "master")
    let older = try workflow(repository).plan(bump: nil, date: date, channel: "next")

    #expect(heading.tag == "1.3.0-next.1")
    #expect(older.tag == "1.3.0-next.1")
  }

  @Test func refusesABuildOfAReleaseThatOnlyTheRemoteHasTagged() throws {
    let repository = try repository()
    defer { repository.remove() }
    let old = try repository.gitWork("rev-parse", "HEAD")
    try repository.gitWork("commit", "--quiet", "--allow-empty", "-m", "Release 1.3.0.")
    try repository.gitWork("tag", "1.3.0")
    try repository.gitWork("push", "--quiet", "origin", "master", "1.3.0")
    // The checkout fetched its tags before the release was made.
    try repository.gitWork("tag", "--delete", "1.3.0")
    try repository.gitWork("reset", "--quiet", "--hard", old)

    let error = thrownError { _ = try workflow(repository).plan(bump: nil, date: date, channel: "next") }

    #expect(
      error?.message
        == "The latest release, 1.3.0, is not in the history of this commit, which is older. Builds follow releases, so build a newer commit."
    )
  }

  /// A release made elsewhere, whose commit the checkout does not have, on the branch or off it.
  @Test(arguments: [("master", nil as String?), ("elsewhere", "1.3.0-next.1")])
  func readsTheReleasesThatTheCheckoutDoesNotHave(_ branch: String, _ tag: String?) throws {
    let repository = try repository()
    defer { repository.remove() }
    let other = repository.work.deletingLastPathComponent().appendingPathComponent("other")
    try repository.gitWork("clone", "--quiet", repository.remote.path, other.path)
    for arguments in [
      ["switch", "--quiet", "-C", branch],
      [
        "-c", "user.name=Other", "-c", "user.email=other@example.com", "-c", "commit.gpgsign=false", "commit", "--quiet",
        "--allow-empty", "-m", "Release 1.3.0.",
      ],
      ["tag", "--no-sign", "1.3.0"], ["push", "--quiet", "origin", branch, "1.3.0"],
    ] {
      _ = try ProcessRunner().output("git", arguments, in: other)
    }

    if let tag {
      #expect(try workflow(repository).plan(bump: nil, date: date, channel: "next").tag == tag)
    } else {
      let error = thrownError { _ = try workflow(repository).plan(bump: nil, date: date, channel: "next") }
      #expect(error?.message.hasPrefix("The latest release, 1.3.0, is not in the history of this commit") == true)
    }
  }

  @Test func comparesWithAReleaseInItsHistoryThatOnlyTheRemoteHasTagged() throws {
    let repository = try repository()
    defer { repository.remove() }
    try repository.gitWork("tag", "1.3.0")
    try repository.gitWork("push", "--quiet", "origin", "1.3.0")
    try repository.gitWork("tag", "--delete", "1.3.0")

    let error = thrownError { _ = try workflow(repository).plan(bump: nil, date: date, channel: "next") }

    #expect(error?.message == "The next release, 1.3.0, must be greater than the latest release, 1.3.0.")
  }

  @Test func buildsAnOlderCommitThatLeadsToAHigherRelease() throws {
    let repository = try repository(changelog: "## 2.0.0 (Next)\n\n- Changed a thing.\n")
    defer { repository.remove() }
    let old = try repository.gitWork("rev-parse", "HEAD")
    try repository.gitWork("commit", "--quiet", "--allow-empty", "-m", "Release 1.3.0.")
    try repository.gitWork("tag", "1.3.0")
    try repository.gitWork("push", "--quiet", "origin", "master", "1.3.0")
    try repository.gitWork("reset", "--quiet", "--hard", old)

    #expect(try workflow(repository).plan(bump: nil, date: date, channel: "next").tag == "2.0.0-next.1")
  }

  @Test func attestsABuildBeforeItsTag() throws {
    let configuration = """
      {
        "channels": { "next": {} },
        "version-references": [{ "file": "X.podspec", "pattern": "s\\\\.version = \\"([^\\"]+)\\"" }],
        "package-command": ["sh", "-c", "mkdir -p .build/out && printf 'zip' > .build/out/App.zip"],
        "artifact-check-command": ["true"],
        "assets": [".build/out/*.zip"]
      }
      """
    let repository = try repository(configuration: configuration)
    defer { repository.remove() }
    try repository.write(".gitignore", ".build/\n")
    try repository.commit("Ignore .build")
    try repository.pretendToBeOnGitHub()
    let source = try repository.gitWork("rev-parse", "HEAD")
    let attester = FakeAttester()
    let remote = repository.remote
    // Nothing is tagged or pushed while the files are attested.
    attester.during = { _ in
      let tags = try ProcessRunner().output("git", ["tag", "--list", "1.3.0-next.*"], in: remote)
      #expect(tags.isEmpty)
    }
    let host = FakeHost()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: host,
      attester: attester)
    _ = try workflow.run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(attester.attested == [["App.zip", "example-1.3.0-next.1.assets.json"]])

    // A failed attestation leaves nothing, and the checkout is back on its branch.
    try repository.write("Sources.swift", "// Newer.\n")
    try repository.commit("Newer")
    let newer = try repository.gitWork("rev-parse", "HEAD")
    attester.during = { _ in }
    attester.failure = "The attestation failed."
    let error = thrownError { _ = try workflow.run(bump: nil, date: date, dryRun: false, channel: "next") }
    #expect(error?.message == "The attestation failed.")
    #expect(try repository.gitRemote("tag", "--list", "1.3.0-next.2").isEmpty)
    #expect(try repository.gitWork("rev-parse", "--abbrev-ref", "HEAD") == "master")
    #expect(try repository.gitWork("rev-parse", "HEAD") == newer)
    #expect(try repository.gitWork("status", "--porcelain").isEmpty)
    #expect(source != newer)
  }

  @Test func refusesACommitOlderThanTheLatestRelease() throws {
    let repository = try repository()
    defer { repository.remove() }
    let source = try repository.gitWork("rev-parse", "HEAD")
    // 1.3.0 was released from a newer commit before CI finished for this one.
    try repository.write("Sources.swift", "// Newer.\n")
    try repository.commit("Newer")
    try repository.gitWork("tag", "1.3.0")
    try repository.gitWork("push", "--quiet", "origin", "1.3.0")
    try repository.gitWork("reset", "--quiet", "--hard", source)
    #expect(
      thrownError { _ = try workflow(repository).plan(bump: nil, date: date, channel: "next") }?.message
        == "The latest release, 1.3.0, is not in the history of this commit, which is older. Builds follow releases, so build a newer commit."
    )
  }

  @Test func reportsTheBuildToTheCallbacks() throws {
    let repository = try repository(
      configuration:
        #"{ "channels": { "next": {} }, "success-command": ["sh", "-c", "echo \"$SPR_TAG $SPR_RELEASE_COMMIT $SPR_CHANNEL$SPR_NEXT_VERSION\" > .build-callback"] }"#
    )
    defer { repository.remove() }
    try repository.write(".gitignore", ".build-callback\n")
    try repository.commit("Ignore the callback output")
    _ = try workflow(repository).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(try repository.read(".build-callback") == "1.3.0-next.1 \(repository.gitWork("rev-parse", "HEAD")) next\n")
  }

  // MARK: Exact versions

  private func exact(_ version: String) throws -> Bump { .exact(try #require(Version(version))) }

  @Test func releasesAnExactBuildVersionAsABuildOfItsChannel() throws {
    let repository = try repository(
      configuration:
        #"{ "channels": { "next": {} }, "success-command": ["sh", "-c", "echo \"$SPR_CHANNEL$SPR_NEXT_VERSION\" > .build-callback"] }"#)
    defer { repository.remove() }
    try repository.write(".gitignore", ".build-callback\n")
    try repository.commit("Ignore the callback output")
    let tip = try repository.gitRemote("rev-parse", "master")
    let host = FakeHost()

    #expect(try workflow(repository).preflight(bump: exact("1.3.0-next.1"), date: date).channel == "next")
    let plan = try workflow(repository, host: host).run(bump: exact("1.3.0-next.1"), date: date, dryRun: false)

    #expect(plan.channel == "next")
    #expect(
      host.releases == [
        FakeHost.Release(tag: "1.3.0-next.1", title: "1.3.0-next.1", notes: "- Added a thing.", latest: false, prerelease: true)
      ])
    #expect(try repository.read(".build-callback") == "next\n")
    #expect(try repository.gitRemote("rev-parse", "master") == tip)
    #expect(try repository.gitRemote("rev-parse", "1.3.0-next.1^{commit}") == tip)

    // A rerun finishes it.
    host.removeReleases()
    let again = try workflow(repository, host: host).run(bump: exact("1.3.0-next.1"), date: date, dryRun: false)
    #expect(again.earlierBuild == tip)
    #expect(host.releases.map(\.tag) == ["1.3.0-next.1"])
  }

  @Test(arguments: ["1.3.0-next.2", "1.4.0-next.1", "1.2.1-next.1"])
  func refusesAnExactBuildVersionThatIsNotNext(_ version: String) throws {
    let repository = try repository(configuration: #"{ "channels": { "next": {} } }"#)
    defer { repository.remove() }
    let message =
      "The build of this commit on the next channel is 1.3.0-next.1, not \(version). Another build or release may have been published since \(version) was chosen."
    #expect(thrownError { _ = try workflow(repository).plan(bump: exact(version), date: date) }?.message == message)
    // The commit already has a build.
    _ = try workflow(repository).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(thrownError { _ = try workflow(repository).plan(bump: exact(version), date: date) }?.message == message)
  }

  @Test(arguments: ["1.3.0-rc.1", "1.3.0-nightly.1", "1.3.0-next", "1.3.0-next.1.1"])
  func aPrereleaseOfNoChannelIsNotABuild(_ version: String) throws {
    let repository = try repository(configuration: #"{ "channels": { "next": {} } }"#)
    defer { repository.remove() }
    let plan = try workflow(repository).plan(bump: exact(version), date: date)
    #expect(plan.version.description == version)
    #expect(plan.channel == nil)
  }

  // MARK: Command line

  @Test func releasesABuildFromTheCommandLine() throws {
    let repository = try repository()
    defer { repository.remove() }
    let output = Capture()
    let error = Capture()
    let status = CLI.run(
      arguments: ["release", "next", "--dry-run", "--root", repository.work.path],
      directory: repository.work, output: output.reporter, errorOutput: error.reporter)
    #expect(status == 0, "\(error.text)")
    #expect(output.text.contains("Releasing 1.3.0-next.1, a build of the next prerelease channel"))
  }

  /// The release workflow and the action ask this after CI.
  @Test(arguments: [
    ("next", true), ("1.3.0-next.14", true), ("1.3.0", false), ("1.3.0-rc.1", false), ("1.3.0-next", false),
    ("v1.3.0-next.14", false), ("nightly", false), ("patch", false), ("", false),
  ])
  func namesTheChannelOfABuild(_ version: String, _ isBuild: Bool) throws {
    let repository = try repository(configuration: #"{ "channels": { "next": {} } }"#)
    defer { repository.remove() }
    let output = Capture()
    let error = Capture()
    let status = CLI.run(
      arguments: ["channel", version], directory: repository.work, output: output.reporter, errorOutput: error.reporter)
    #expect(status == (isBuild ? 0 : 1))
    #expect(output.text == (isBuild ? "next" : ""))
    #expect(error.text == (isBuild ? "" : "\"\(version)\" is neither a channel in spr.json nor the version of a build of one."))
  }

  @Test func releasesAnExactBuildVersionWithTheSettingsOfItsChannel() throws {
    let repository = try repository(
      configuration: #"{ "destinations": ["swift-package-index"], "channels": { "next": {} } }"#)
    defer { repository.remove() }
    let output = Capture()
    let error = Capture()
    let status = CLI.run(
      arguments: ["release", "1.3.0-next.1", "--dry-run", "--root", repository.work.path],
      directory: repository.work, output: output.reporter, errorOutput: error.reporter)
    #expect(status == 0, "\(error.text)")
    #expect(output.text.contains("Releasing 1.3.0-next.1, a build of the next prerelease channel"))
    #expect(!output.text.contains("Swift Package Index"))
  }

  @Test(arguments: [
    ("nightly", "nightly is not a channel in spr.json, which declares next."),
    ("Next", "\"Next\" is not major, minor, patch, a version such as 1.2.3 or 1.3.0-rc.1, or a channel such as next."),
    ("1.2", "\"1.2\" is not major, minor, patch, a version such as 1.2.3 or 1.3.0-rc.1, or a channel such as next."),
  ])
  func refusesAVersionArgumentThatIsNoChannel(_ argument: String, _ message: String) throws {
    try refuse(argument, message, configuration: PrereleaseChannelTests.configuration)
  }

  @Test func refusesATypoWithoutChannels() throws {
    try refuse(
      "mjor", "\"mjor\" is not major, minor, patch, a version such as 1.2.3 or 1.3.0-rc.1, or a channel such as next.", configuration: "{}")
  }

  private func refuse(_ argument: String, _ message: String, configuration: String) throws {
    let repository = try repository(configuration: configuration)
    defer { repository.remove() }
    let error = Capture()
    let status = CLI.run(
      arguments: ["release", argument, "--dry-run"], directory: repository.work, output: { _ in }, errorOutput: error.reporter)
    #expect(status == 64)
    #expect(error.text.hasPrefix(message))
  }
}

/// Runs real commands, after a hook that sees each Git command's arguments.
struct HookRunner: CommandRunner {
  let hook: @Sendable ([String]) throws -> Void

  init(_ hook: @escaping @Sendable ([String]) throws -> Void) { self.hook = hook }

  func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
    if executable == "git" { try hook(arguments) }
    return try ProcessRunner().run(executable, arguments, in: directory)
  }
}

@Suite struct PrereleaseRetentionTests {
  let date = "2026/12/15"

  private func repository(keep: Int, tags: [String]) throws -> TestRepository {
    let repository = try TestRepository(
      files: ReleaseWorkflowTests.files, configuration: #"{ "channels": { "next": { "keep": \#(keep) } } }"#, tags: tags)
    try repository.write("Sources.swift", "// Work.\n")
    try repository.commit("Work")
    return repository
  }

  /// A host with the given releases, prereleases unless listed as final.
  private func host(_ prereleases: [String], final: [String] = []) throws -> FakeHost {
    let host = FakeHost()
    for tag in final { try host.createRelease(tag: tag, title: tag, notes: "", latest: true, prerelease: false) }
    for tag in prereleases { try host.createRelease(tag: tag, title: tag, notes: "", latest: false, prerelease: true) }
    return host
  }

  private func workflow(_ repository: TestRepository, host: ReleaseHost, capture: Capture = Capture()) throws -> ReleaseWorkflow {
    ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: host,
      report: capture.reporter)
  }

  @Test func deletesTheOldestBuildsOfTheChannel() throws {
    let repository = try repository(keep: 2, tags: ["1.2.0", "1.3.0-next.1", "1.3.0-next.2", "1.3.0-next.3"])
    defer { repository.remove() }
    // Only prereleases whose tag is exactly a build of the channel can go.
    let host = try host(
      ["1.3.0-next.1", "1.3.0-next.2", "1.3.0-next.3", "1.3.0-nightly.1", "1.3.0-rc.1", "1.3.0-next.3.1", "v1.3.0-next.0", "1.3.0-next"],
      final: ["1.2.0", "1.3.0-next.0"])
    let capture = Capture()
    let plan = try workflow(repository, host: host, capture: capture).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(plan.tag == "1.3.0-next.4")
    #expect(host.deleted == ["1.3.0-next.1", "1.3.0-next.2"])
    #expect(
      Set(host.releases.map(\.tag)) == [
        "1.2.0", "1.3.0-next.0", "1.3.0-next.3", "1.3.0-next.4", "1.3.0-nightly.1", "1.3.0-rc.1", "1.3.0-next.3.1", "v1.3.0-next.0",
        "1.3.0-next",
      ])
    #expect(
      capture.text.contains("Deleted the GitHub Releases and tags of 1.3.0-next.1, 1.3.0-next.2, to keep 2 builds of next."))
  }

  @Test func ordersBuildsByNumber() throws {
    let repository = try TestRepository(
      files: ReleaseWorkflowTests.files, configuration: #"{ "tag-prefix": "v", "channels": { "next": { "keep": 2 } } }"#,
      tags: ["v1.2.0", "v1.3.0-next.9", "v1.3.0-next.10"])
    defer { repository.remove() }
    try repository.write("Sources.swift", "// Work.\n")
    try repository.commit("Work")
    // 10 sorts after 9 as a number, and a leading zero is no build.
    let host = try host(["v1.3.0-next.9", "v1.3.0-next.10", "v1.3.0-next.01"])
    let plan = try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(plan.tag == "v1.3.0-next.11")
    #expect(host.deleted == ["v1.3.0-next.9"])
  }

  @Test func submitsToTheIndexBeforeDeletingFails() throws {
    let repository = try TestRepository(
      files: ReleaseWorkflowTests.files,
      configuration: #"{ "channels": { "next": { "keep": 1, "destinations": ["github", "swift-package-index"] } } }"#,
      tags: ["1.2.0", "1.3.0-next.1"])
    defer { repository.remove() }
    try repository.write("Sources.swift", "// Work.\n")
    try repository.commit("Work")
    try repository.pretendToBeOnGitHub()
    let host = try host(["1.3.0-next.1"])
    host.failToDelete = true
    let index = FakeIndex()
    index.status = .indexed
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: host,
      index: index, report: capture.reporter)
    let error = thrownError { _ = try workflow.run(bump: nil, date: date, dryRun: false, channel: "next") }
    #expect(error?.message.hasPrefix("Released 1.3.0-next.2, but deleting older builds of next failed") == true)
    #expect(capture.text.contains("The Swift Package Index lists"))
  }

  @Test func alwaysKeepsTheCurrentBuild() throws {
    let repository = try repository(keep: 1, tags: ["1.2.0"])
    defer { repository.remove() }
    // A build of a higher release sorts first, but the build just made stays.
    let host = try host(["2.0.0-next.3"])
    let plan = try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(host.deleted == ["2.0.0-next.3"])
    #expect(host.releases.map(\.tag) == [plan.tag])
  }

  @Test func deletesNothingWithinTheLimit() throws {
    let repository = try repository(keep: 3, tags: ["1.2.0", "1.3.0-next.1"])
    defer { repository.remove() }
    let host = try host(["1.3.0-next.1"])
    let capture = Capture()
    _ = try workflow(repository, host: host, capture: capture).run(bump: nil, date: date, dryRun: true, channel: "next")
    #expect(capture.text.contains("No older build of next would be deleted, since 3 are kept with this one."))
    _ = try workflow(repository, host: host, capture: capture).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(host.deleted.isEmpty)
    #expect(!capture.text.contains("Deleted"))
  }

  @Test func saysTheBuildIsReleasedWhenDeletingFails() throws {
    let repository = try repository(keep: 1, tags: ["1.2.0", "1.3.0-next.1"])
    defer { repository.remove() }
    let host = try host(["1.3.0-next.1"])
    host.failToDelete = true
    let error = thrownError { _ = try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false, channel: "next") }
    #expect(
      error?.message == "Released 1.3.0-next.2, but deleting older builds of next failed: Deleting the release failed.")
    #expect(host.releases.map(\.tag).contains("1.3.0-next.2"))
  }

  @Test func deletesNothingInADryRunOrARelease() throws {
    let repository = try repository(keep: 1, tags: ["1.2.0", "1.3.0-next.1"])
    defer { repository.remove() }
    let host = try host(["1.3.0-next.1"])
    let capture = Capture()
    _ = try workflow(repository, host: host, capture: capture).run(bump: nil, date: date, dryRun: true, channel: "next")
    #expect(capture.text.contains("The GitHub Releases and tags of 1.3.0-next.1 would be deleted, to keep 1 builds of next with this one."))
    _ = try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false)
    #expect(host.deleted.isEmpty)
  }

  @Test(arguments: [
    (#"{ "channels": { "next": { "keep": 0 } } }"#, "Invalid spr.json: channels.next.keep must be 1 or more."),
    (
      #"{ "channels": { "next": { "keep": 2, "destinations": [] } } }"#,
      "Invalid spr.json: channels.next.keep deletes old GitHub Releases, so the channel needs the github destination."
    ),
  ])
  func refusesAnInvalidKeep(_ json: String, _ message: String) {
    #expect(thrownError { _ = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8)) }?.message == message)
  }

  @Test func readsTheKeep() throws {
    let data = Data(#"{ "channels": { "next": { "keep": 5 } } }"#.utf8)
    #expect(try JSONDecoder().decode(Configuration.self, from: data).channels["next"] == Configuration.Channel(keep: 5))
    #expect(Configuration.Channel().keep == nil)
  }

  @Test func listsAndDeletesGitHubReleases() throws {
    let runner = RoutedRunner { executable, arguments in
      guard executable == "gh" else { return nil }
      return arguments.first == "api" ? RoutedRunner.ok("1.2.0\tfalse\n1.3.0-next.1\ttrue") : RoutedRunner.ok()
    }
    let host = GitHubCLIHost(runner: runner, root: FileManager.default.temporaryDirectory)
    #expect(
      try host.publishedReleases() == [
        HostedRelease(tag: "1.2.0", prerelease: false), HostedRelease(tag: "1.3.0-next.1", prerelease: true),
      ])
    try host.deleteRelease(tag: "1.3.0-next.1")
    #expect(
      runner.calls.map(\.arguments) == [
        [
          "api", "--paginate", "repos/{owner}/{repo}/releases?per_page=100", "--jq",
          ".[] | select(.draft | not) | [.tag_name, (.prerelease | tostring)] | @tsv",
        ],
        ["release", "delete", "1.3.0-next.1", "--cleanup-tag", "--yes"],
      ])
  }

  @Test func reportsAnUnreadableReleaseList() {
    let runner = RoutedRunner { executable, _ in executable == "gh" ? RoutedRunner.ok("1.2.0") : nil }
    #expect(throws: ReleaseError("Cannot read the list of GitHub Releases: 1.2.0")) {
      _ = try GitHubCLIHost(runner: runner, root: FileManager.default.temporaryDirectory).publishedReleases()
    }
  }

  @Test func needsAHostThatCanDelete() throws {
    #expect(throws: ReleaseError("This release host cannot list releases.")) { _ = try MinimalHost().publishedReleases() }
    #expect(throws: ReleaseError("This release host cannot delete releases.")) { try MinimalHost().deleteRelease(tag: "x") }
  }
}
