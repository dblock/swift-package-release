import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct ConfigurationTests {
  private func directory(with json: String?) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("spr-config-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    if let json { try json.write(to: url.appendingPathComponent(Configuration.fileName), atomically: true, encoding: .utf8) }
    return url
  }

  @Test func defaultsWithoutAFile() throws {
    let configuration = try Configuration.load(from: directory(with: nil))
    #expect(configuration == Configuration())
    #expect(configuration.changelog == "CHANGELOG.md")
    #expect(configuration.tagPrefix == "")
    #expect(configuration.remote == "origin")
    #expect(configuration.defaultBranch == nil)
    #expect(configuration.branches == nil)
    #expect(configuration.destinations == [.github])
    #expect(configuration.publishes(to: .github))
    #expect(!configuration.publishes(to: .swiftPackageIndex))
    #expect(configuration.validation.isEmpty)
    #expect(configuration.changelogFormat == .automatic)
  }

  @Test func readsEveryKey() throws {
    let json = """
      {
        "changelog": "CHANGES.md",
        "tag-prefix": "v",
        "remote": "upstream",
        "default-branch": "main",
        "branches": ["main", "1-2-stable"],
        "version-references": [{ "file": "X.podspec", "pattern": "version = \\"(.*)\\"" }],
        "release-references": [{ "file": "README.md", "pattern": "from: \\"(.*)\\"" }],
        "validation": [["swift", "test"]],
        "destinations": ["swift-package-index"]
      }
      """
    let configuration = try Configuration.load(from: directory(with: json))
    #expect(configuration.changelog == "CHANGES.md")
    #expect(configuration.tagPrefix == "v")
    #expect(configuration.remote == "upstream")
    #expect(configuration.defaultBranch == "main")
    #expect(configuration.branches == ["main", "1-2-stable"])
    #expect(configuration.versionReferences == [Configuration.Reference(file: "X.podspec", pattern: "version = \"(.*)\"")])
    #expect(configuration.releaseReferences == [Configuration.Reference(file: "README.md", pattern: "from: \"(.*)\"")])
    #expect(configuration.validation == [["swift", "test"]])
    #expect(configuration.destinations == [.swiftPackageIndex])
    #expect(!configuration.publishes(to: .github))
  }

  @Test func rejectsUnknownKeys() throws {
    #expect(throws: ReleaseError("Invalid spr.json: unknown key \"changelogs\".")) {
      try Configuration.load(from: directory(with: #"{ "changelogs": "x" }"#))
    }
  }

  @Test func rejectsAReferenceWithoutAPattern() throws {
    #expect(throws: ReleaseError("Invalid spr.json: missing \"pattern\".")) {
      try Configuration.load(from: directory(with: #"{ "version-references": [{ "file": "x" }] }"#))
    }
  }

  @Test func readsAnEmptyListOfDestinations() throws {
    let configuration = try Configuration.load(from: directory(with: #"{ "destinations": [] }"#))
    #expect(configuration.destinations.isEmpty)
  }

  @Test func readsBothDestinationsInOrder() throws {
    let configuration = try Configuration.load(from: directory(with: #"{ "destinations": ["swift-package-index", "github"] }"#))
    #expect(configuration.destinations == [.swiftPackageIndex, .github])
  }

  @Test func rejectsAnUnknownDestination() throws {
    #expect(throws: ReleaseError("Invalid spr.json: unknown destination \"npm\". Use github, swift-package-index, container.")) {
      try Configuration.load(from: directory(with: #"{ "destinations": ["github", "npm"] }"#))
    }
  }

  @Test(arguments: [
    ("automatic", Configuration.ChangelogFormat.automatic), ("intridea", .intridea), ("keep-a-changelog", .keepAChangelog),
    ("github-release-notes", .githubReleaseNotes),
  ])
  func readsTheChangelogFormat(_ name: String, _ expected: Configuration.ChangelogFormat) throws {
    let configuration = try Configuration.load(from: directory(with: #"{ "changelog-format": "\#(name)" }"#))
    #expect(configuration.changelogFormat == expected)
    #expect(configuration.changelog == "CHANGELOG.md")
  }

  @Test func rejectsAnUnknownChangelogFormat() throws {
    let known = "automatic, intridea, keep-a-changelog, github-release-notes"
    #expect(throws: ReleaseError("Invalid spr.json: unknown changelog-format \"keepachangelog\". Use \(known).")) {
      try Configuration.load(from: directory(with: #"{ "changelog-format": "keepachangelog" }"#))
    }
  }

  @Test func rejectsAChangelogPathWithGitHubReleaseNotes() throws {
    #expect(
      throws: ReleaseError(
        "Invalid spr.json: the github-release-notes changelog-format reads no changelog, so remove \"changelog\".")
    ) {
      try Configuration.load(from: directory(with: #"{ "changelog-format": "github-release-notes", "changelog": "CHANGELOG.md" }"#))
    }
  }

  @Test(arguments: [#"[]"#, #"["swift-package-index"]"#])
  func rejectsGitHubReleaseNotesWithoutAGitHubRelease(_ destinations: String) throws {
    #expect(throws: ReleaseError("Invalid spr.json: the github-release-notes changelog-format needs the github destination.")) {
      try Configuration.load(
        from: directory(with: #"{ "changelog-format": "github-release-notes", "destinations": \#(destinations) }"#))
    }
  }

  @Test func rejectsAnEmptyBranchList() throws {
    #expect(throws: ReleaseError("Invalid spr.json: branches lists no branch.")) {
      try Configuration.load(from: directory(with: #"{ "branches": [] }"#))
    }
  }

  @Test func rejectsADuplicateDestination() throws {
    #expect(throws: ReleaseError("Invalid spr.json: destination \"github\" is listed twice.")) {
      try Configuration.load(from: directory(with: #"{ "destinations": ["github", "github"] }"#))
    }
  }

  @Test(arguments: [#"{ "githubRelease": true }"#, #"{ "packageIndex": true }"#])
  func rejectsTheOldBooleanKeys(_ json: String) throws {
    #expect(throws: ReleaseError.self) { try Configuration.load(from: directory(with: json)) }
  }

  @Test func rejectsTheWrongType() throws {
    #expect(throws: ReleaseError.self) {
      try Configuration.load(from: directory(with: #"{ "destinations": "github" }"#))
    }
  }

  @Test func rejectsInvalidJSON() throws {
    #expect(throws: ReleaseError.self) {
      try Configuration.load(from: directory(with: "{"))
    }
  }

  @Test func rejectsAnUnreadableFile() throws {
    let url = try directory(with: nil)
    // A directory where the file should be.
    try FileManager.default.createDirectory(at: url.appendingPathComponent(Configuration.fileName), withIntermediateDirectories: true)
    #expect(throws: ReleaseError.self) { try Configuration.load(from: url) }
  }

  @Test func readsAssets() throws {
    let configuration = try Configuration.load(
      from: directory(
        with:
          #"{ "assets": ["out/*.zip"], "package-command": ["make", "zip"], "artifact-check-command": ["make", "check", "{artifact-directory}"] }"#
      ))
    #expect(configuration.assets == ["out/*.zip"])
    #expect(configuration.packageCommand == ["make", "zip"])
    #expect(configuration.artifactCheckCommand == ["make", "check", "{artifact-directory}"])
    #expect(Configuration().assets.isEmpty)
    #expect(Configuration().packageCommand == nil)
  }

  @Test(arguments: [
    (#"{ "assets": [] }"#, "Invalid spr.json: assets lists no file."),
    (#"{ "assets": ["a"], "artifact-check-command": ["true"] }"#, "Invalid spr.json: assets need a package-command or a download."),
    (#"{ "assets": ["a"], "package-command": ["true"] }"#, "Invalid spr.json: assets need an artifact-check-command."),
    (#"{ "package-command": ["true"] }"#, "Invalid spr.json: package-command needs assets."),
    (#"{ "artifact-check-command": ["true"] }"#, "Invalid spr.json: artifact-check-command needs assets."),
    (#"{ "assets": ["a"], "package-command": [], "artifact-check-command": ["true"] }"#, "Invalid spr.json: package-command is empty."),
    (
      #"{ "assets": ["a"], "package-command": ["true"], "artifact-check-command": [""] }"#,
      "Invalid spr.json: artifact-check-command is empty."
    ),
    (
      #"{ "assets": ["a"], "package-command": ["true"], "artifact-check-command": ["true"], "destinations": [] }"#,
      "Invalid spr.json: assets are attached to the GitHub Release, so they need the github destination."
    ),
    (
      #"{ "assets": ["../a"], "package-command": ["true"], "artifact-check-command": ["true"] }"#,
      "Invalid spr.json: the assets pattern \"../a\" must be relative to the package root, without .. or empty segments."
    ),
    (
      #"{ "assets": ["a{b"], "package-command": ["true"], "artifact-check-command": ["true"] }"#,
      "Invalid spr.json: the assets pattern is not a glob. The glob \"a{b\" has a { without a closing }."
    ),
  ])
  func rejectsIncompleteAssets(_ json: String, _ message: String) throws {
    #expect(throws: ReleaseError(message)) { try Configuration.load(from: directory(with: json)) }
  }

  @Test func readsTheCallbacks() throws {
    let configuration = try Configuration.load(
      from: directory(with: #"{ "success-command": ["scripts/notify", "released"], "failure-command": ["scripts/notify", "failed"] }"#))
    #expect(configuration.successCommand == ["scripts/notify", "released"])
    #expect(configuration.failureCommand == ["scripts/notify", "failed"])
    #expect(Configuration().successCommand == nil)
    #expect(Configuration().failureCommand == nil)
  }

  @Test(arguments: [
    (#"{ "success-command": [] }"#, "Invalid spr.json: success-command is empty."),
    (#"{ "failure-command": [""] }"#, "Invalid spr.json: failure-command is empty."),
    (#"{ "success-command": "scripts/notify" }"#, "Invalid spr.json: success-command has the wrong type."),
  ])
  func rejectsInvalidCallbacks(_ json: String, _ message: String) throws {
    #expect(throws: ReleaseError(message)) { try Configuration.load(from: directory(with: json)) }
  }

  @Test func readsTheVerificationSettings() throws {
    let configuration = try Configuration.load(
      from: directory(with: #"{ "verification-attempts": 60, "verification-delay-seconds": 0 }"#))
    #expect(configuration.verificationAttempts == 60)
    #expect(configuration.verificationDelaySeconds == 0)
    #expect(Configuration().verificationAttempts == 6)
    #expect(Configuration().verificationDelaySeconds == 5)
    #expect(configuration != Configuration())
  }

  @Test(arguments: [
    (#"{ "verification-attempts": 0 }"#, "Invalid spr.json: verification-attempts must be from 1 to 60."),
    (#"{ "verification-delay-seconds": 61 }"#, "Invalid spr.json: verification-delay-seconds must be from 0 to 60."),
  ])
  func rejectsInvalidVerificationSettings(_ json: String, _ message: String) throws {
    #expect(throws: ReleaseError(message)) { try Configuration.load(from: directory(with: json)) }
  }

  @Test func readsTheWorkflow() throws {
    #expect(try Configuration.load(from: directory(with: #"{ "workflow": "semantic" }"#)).workflow == .semantic)
    #expect(try Configuration.load(from: directory(with: #"{ "workflow": "semantic" }"#)).nextVersion == .disabled)
    #expect(try Configuration.load(from: directory(with: #"{ "workflow": "semantic", "next-version": "patch" }"#)).nextVersion == .patch)
    #expect(Configuration().nextVersion == .patch)
    #expect(try Configuration.load(from: directory(with: #"{ "workflow": "numeric" }"#)).workflow == .numeric)
    #expect(Configuration().workflow == .numeric)
    let numeric = try Configuration.load(
      from: directory(with: #"{ "workflow": "numeric", "changelog": "CHANGES.md", "branches": ["master"] }"#))
    #expect(numeric.changelog == "CHANGES.md")
  }

  @Test(arguments: [
    (#"{ "workflow": "standard" }"#, "Invalid spr.json: unknown workflow \"standard\". Use numeric, semantic."),
    (#"{ "workflow": "semantic", "changelog": "CHANGES.md" }"#, "Invalid spr.json: the semantic workflow does not take \"changelog\"."),
    (
      #"{ "workflow": "semantic", "changelog-format": "intridea" }"#,
      "Invalid spr.json: the semantic workflow does not take \"changelog-format\"."
    ),
    (#"{ "workflow": "semantic", "branches": ["master"] }"#, "Invalid spr.json: the semantic workflow does not take \"branches\"."),
  ])
  func rejectsAnInvalidWorkflow(_ json: String, _ message: String) throws {
    #expect(throws: ReleaseError(message)) { try Configuration.load(from: directory(with: json)) }
  }

  @Test func rejectsAnUnknownTimeZone() {
    #expect(throws: ReleaseError.self) {
      try JSONDecoder().decode(Configuration.self, from: Data(#"{ "timezone": "Mars/Olympus" }"#.utf8))
    }
  }

  @Test func rejectsAnUnknownNextVersion() {
    #expect(throws: ReleaseError.self) {
      try JSONDecoder().decode(Configuration.self, from: Data(#"{ "next-version": "minor" }"#.utf8))
    }
  }

  @Test(arguments: ["[]", #"["patch"]"#, #"["major", "major"]"#])
  func rejectsInvalidFloatingTags(_ value: String) {
    #expect(throws: ReleaseError.self) {
      try JSONDecoder().decode(Configuration.self, from: Data(#"{ "floating-tags": \#(value) }"#.utf8))
    }
  }

  private func decode(_ json: String) throws -> Configuration {
    try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
  }

  @Test func readsHowTheBranchIsUpdated() throws {
    #expect(try decode("{}").branchUpdates == .push)
    #expect(try decode(#"{ "branch-updates": "push" }"#).nextVersion == .patch)
    #expect(try decode(#"{ "branch-updates": "pull-request" }"#).branchUpdates == .pullRequest)
    #expect(try decode(#"{ "branch-updates": "pull-request" }"#).nextVersion == .patch)
    #expect(try decode(#"{ "branch-updates": "none" }"#).nextVersion == .disabled)
    #expect(try decode(#"{ "branch-updates": "none", "next-version": "disabled" }"#).branchUpdates == .none)
    #expect(throws: ReleaseError("Invalid spr.json: unknown branch-updates \"no\". Use push, pull-request, none.")) {
      try decode(#"{ "branch-updates": "no" }"#)
    }
    #expect(
      throws: ReleaseError(
        "Invalid spr.json: next-version must be \"disabled\" when branch-updates is \"none\", since such a release changes no branch.")
    ) { try decode(#"{ "branch-updates": "none", "next-version": "patch" }"#) }
  }

  @Test func readsWhereTheTagPoints() throws {
    #expect(try decode("{}").tagUpdates == .commit)
    #expect(try decode(#"{ "tag-updates": "commit", "branch-updates": "pull-request" }"#).tagUpdates == .commit)
    let configuration = try decode(#"{ "tag-updates": "none", "branch-updates": "none" }"#)
    #expect(configuration.tagUpdates == .none)
    #expect(try configuration != decode(#"{ "branch-updates": "none" }"#))
    #expect(throws: ReleaseError("Invalid spr.json: unknown tag-updates \"no\". Use commit, none.")) {
      try decode(#"{ "branch-updates": "none", "tag-updates": "no" }"#)
    }
  }

  @Test(arguments: [("", "push"), (#""branch-updates": "push", "#, "push"), (#""branch-updates": "pull-request", "#, "pull-request")])
  func theSourceCommitNeedsATagOnlyRelease(_ setting: String, _ value: String) {
    #expect(
      throws: ReleaseError(
        "Invalid spr.json: branch-updates must be \"none\" when tag-updates is \"none\", since \"\(value)\" brings a release commit to the branch."
      )
    ) { try decode("{ \(setting)\"tag-updates\": \"none\" }") }
  }
}
