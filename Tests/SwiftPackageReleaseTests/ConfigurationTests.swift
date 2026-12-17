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
    #expect(configuration.changelogFormat == .intridea)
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
    #expect(throws: ReleaseError("Invalid spr.json: unknown destination \"npm\". Use github, swift-package-index.")) {
      try Configuration.load(from: directory(with: #"{ "destinations": ["github", "npm"] }"#))
    }
  }

  @Test(arguments: [("intridea", Configuration.ChangelogFormat.intridea), ("github-release-notes", .githubReleaseNotes)])
  func readsTheChangelogFormat(_ name: String, _ expected: Configuration.ChangelogFormat) throws {
    let configuration = try Configuration.load(from: directory(with: #"{ "changelogFormat": "\#(name)" }"#))
    #expect(configuration.changelogFormat == expected)
    #expect(configuration.changelog == "CHANGELOG.md")
  }

  @Test func rejectsAnUnknownChangelogFormat() throws {
    #expect(throws: ReleaseError("Invalid spr.json: unknown changelogFormat \"keep-a-changelog\". Use intridea, github-release-notes.")) {
      try Configuration.load(from: directory(with: #"{ "changelogFormat": "keep-a-changelog" }"#))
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
}
