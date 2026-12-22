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
    #expect(configuration.branch == nil)
    #expect(configuration.branches == nil)
    #expect(configuration.destinations == [.github])
    #expect(configuration.publishes(to: .github))
    #expect(!configuration.publishes(to: .swiftPackageIndex))
    #expect(configuration.validate.isEmpty)
    #expect(configuration.changelogFormat == .automatic)
  }

  @Test func readsEveryKey() throws {
    let json = """
      {
        "changelog": "CHANGES.md",
        "tagPrefix": "v",
        "remote": "upstream",
        "branch": "main",
        "branches": ["main", "1-2-stable"],
        "versionReferences": [{ "file": "X.podspec", "pattern": "version = \\"(.*)\\"" }],
        "releaseReferences": [{ "file": "README.md", "pattern": "from: \\"(.*)\\"" }],
        "validate": [["swift", "test"]],
        "destinations": ["swift-package-index"]
      }
      """
    let configuration = try Configuration.load(from: directory(with: json))
    #expect(configuration.changelog == "CHANGES.md")
    #expect(configuration.tagPrefix == "v")
    #expect(configuration.remote == "upstream")
    #expect(configuration.branch == "main")
    #expect(configuration.branches == ["main", "1-2-stable"])
    #expect(configuration.versionReferences == [Configuration.Reference(file: "X.podspec", pattern: "version = \"(.*)\"")])
    #expect(configuration.releaseReferences == [Configuration.Reference(file: "README.md", pattern: "from: \"(.*)\"")])
    #expect(configuration.validate == [["swift", "test"]])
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
      try Configuration.load(from: directory(with: #"{ "versionReferences": [{ "file": "x" }] }"#))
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
    let configuration = try Configuration.load(from: directory(with: #"{ "changelogFormat": "\#(name)" }"#))
    #expect(configuration.changelogFormat == expected)
    #expect(configuration.changelog == "CHANGELOG.md")
  }

  @Test func rejectsAnUnknownChangelogFormat() throws {
    let known = "automatic, intridea, keep-a-changelog, github-release-notes"
    #expect(throws: ReleaseError("Invalid spr.json: unknown changelogFormat \"keepachangelog\". Use \(known).")) {
      try Configuration.load(from: directory(with: #"{ "changelogFormat": "keepachangelog" }"#))
    }
  }

  @Test func rejectsAChangelogPathWithGitHubReleaseNotes() throws {
    #expect(
      throws: ReleaseError(
        "Invalid spr.json: the github-release-notes changelogFormat reads no changelog, so remove \"changelog\".")
    ) {
      try Configuration.load(from: directory(with: #"{ "changelogFormat": "github-release-notes", "changelog": "CHANGELOG.md" }"#))
    }
  }

  @Test(arguments: [#"[]"#, #"["swift-package-index"]"#])
  func rejectsGitHubReleaseNotesWithoutAGitHubRelease(_ destinations: String) throws {
    #expect(throws: ReleaseError("Invalid spr.json: the github-release-notes changelogFormat needs the github destination.")) {
      try Configuration.load(
        from: directory(with: #"{ "changelogFormat": "github-release-notes", "destinations": \#(destinations) }"#))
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
          #"{ "assets": ["out/*.zip"], "packageCommand": ["make", "zip"], "artifactCheckCommand": ["make", "check", "{artifact-directory}"] }"#
      ))
    #expect(configuration.assets == ["out/*.zip"])
    #expect(configuration.packageCommand == ["make", "zip"])
    #expect(configuration.artifactCheckCommand == ["make", "check", "{artifact-directory}"])
    #expect(Configuration().assets.isEmpty)
    #expect(Configuration().packageCommand == nil)
  }

  @Test(arguments: [
    (#"{ "assets": [] }"#, "Invalid spr.json: assets lists no file."),
    (#"{ "assets": ["a"], "artifactCheckCommand": ["true"] }"#, "Invalid spr.json: assets need a packageCommand or a download."),
    (#"{ "assets": ["a"], "packageCommand": ["true"] }"#, "Invalid spr.json: assets need an artifactCheckCommand."),
    (#"{ "packageCommand": ["true"] }"#, "Invalid spr.json: packageCommand needs assets."),
    (#"{ "artifactCheckCommand": ["true"] }"#, "Invalid spr.json: artifactCheckCommand needs assets."),
    (#"{ "assets": ["a"], "packageCommand": [], "artifactCheckCommand": ["true"] }"#, "Invalid spr.json: packageCommand is empty."),
    (#"{ "assets": ["a"], "packageCommand": ["true"], "artifactCheckCommand": [""] }"#, "Invalid spr.json: artifactCheckCommand is empty."),
    (
      #"{ "assets": ["a"], "packageCommand": ["true"], "artifactCheckCommand": ["true"], "destinations": [] }"#,
      "Invalid spr.json: assets are attached to the GitHub Release, so they need the github destination."
    ),
    (
      #"{ "assets": ["../a"], "packageCommand": ["true"], "artifactCheckCommand": ["true"] }"#,
      "Invalid spr.json: the assets pattern \"../a\" must be relative to the package root, without .. or empty segments."
    ),
    (
      #"{ "assets": ["a{b"], "packageCommand": ["true"], "artifactCheckCommand": ["true"] }"#,
      "Invalid spr.json: the assets pattern is not a glob. The glob \"a{b\" has a { without a closing }."
    ),
  ])
  func rejectsIncompleteAssets(_ json: String, _ message: String) throws {
    #expect(throws: ReleaseError(message)) { try Configuration.load(from: directory(with: json)) }
  }

  @Test func readsTheCallbacks() throws {
    let configuration = try Configuration.load(
      from: directory(with: #"{ "success": ["scripts/notify", "released"], "failure": ["scripts/notify", "failed"] }"#))
    #expect(configuration.success == ["scripts/notify", "released"])
    #expect(configuration.failure == ["scripts/notify", "failed"])
    #expect(Configuration().success == nil)
    #expect(Configuration().failure == nil)
  }

  @Test(arguments: [
    (#"{ "success": [] }"#, "Invalid spr.json: success is empty."),
    (#"{ "failure": [""] }"#, "Invalid spr.json: failure is empty."),
    (#"{ "success": "scripts/notify" }"#, "Invalid spr.json: success has the wrong type."),
  ])
  func rejectsInvalidCallbacks(_ json: String, _ message: String) throws {
    #expect(throws: ReleaseError(message)) { try Configuration.load(from: directory(with: json)) }
  }

  @Test func readsTheVerificationSettings() throws {
    let configuration = try Configuration.load(
      from: directory(with: #"{ "verificationAttempts": 60, "verificationDelaySeconds": 0 }"#))
    #expect(configuration.verificationAttempts == 60)
    #expect(configuration.verificationDelaySeconds == 0)
    #expect(Configuration().verificationAttempts == 6)
    #expect(Configuration().verificationDelaySeconds == 5)
    #expect(configuration != Configuration())
  }

  @Test(arguments: [
    (#"{ "verificationAttempts": 0 }"#, "Invalid spr.json: verificationAttempts must be from 1 to 60."),
    (#"{ "verificationDelaySeconds": 61 }"#, "Invalid spr.json: verificationDelaySeconds must be from 0 to 60."),
  ])
  func rejectsInvalidVerificationSettings(_ json: String, _ message: String) throws {
    #expect(throws: ReleaseError(message)) { try Configuration.load(from: directory(with: json)) }
  }

  @Test func readsTheWorkflow() throws {
    #expect(try Configuration.load(from: directory(with: #"{ "workflow": "semantic" }"#)).workflow == .semantic)
    #expect(try Configuration.load(from: directory(with: #"{ "workflow": "standard" }"#)).workflow == .standard)
    #expect(Configuration().workflow == .standard)
    let standard = try Configuration.load(
      from: directory(with: #"{ "workflow": "standard", "changelog": "CHANGES.md", "branches": ["master"] }"#))
    #expect(standard.changelog == "CHANGES.md")
  }

  @Test(arguments: [
    (#"{ "workflow": "numeric" }"#, "Invalid spr.json: unknown workflow \"numeric\". Use standard, semantic."),
    (#"{ "workflow": "semantic", "changelog": "CHANGES.md" }"#, "Invalid spr.json: the semantic workflow does not take \"changelog\"."),
    (
      #"{ "workflow": "semantic", "changelogFormat": "intridea" }"#,
      "Invalid spr.json: the semantic workflow does not take \"changelogFormat\"."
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
      try JSONDecoder().decode(Configuration.self, from: Data(#"{ "nextVersion": "minor" }"#.utf8))
    }
  }

  @Test(arguments: ["[]", #"["patch"]"#, #"["major", "major"]"#])
  func rejectsInvalidFloatingTags(_ value: String) {
    #expect(throws: ReleaseError.self) {
      try JSONDecoder().decode(Configuration.self, from: Data(#"{ "floatingTags": \#(value) }"#.utf8))
    }
  }
}
