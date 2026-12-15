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
    #expect(configuration.githubRelease)
    #expect(configuration.validate.isEmpty)
  }

  @Test func readsEveryKey() throws {
    let json = """
      {
        "changelog": "CHANGES.md",
        "tagPrefix": "v",
        "remote": "upstream",
        "branch": "main",
        "versionReferences": [{ "file": "X.podspec", "pattern": "version = \\"(.*)\\"" }],
        "releaseReferences": [{ "file": "README.md", "pattern": "from: \\"(.*)\\"" }],
        "validate": [["swift", "test"]],
        "githubRelease": false
      }
      """
    let configuration = try Configuration.load(from: directory(with: json))
    #expect(configuration.changelog == "CHANGES.md")
    #expect(configuration.tagPrefix == "v")
    #expect(configuration.remote == "upstream")
    #expect(configuration.branch == "main")
    #expect(configuration.versionReferences == [Configuration.Reference(file: "X.podspec", pattern: "version = \"(.*)\"")])
    #expect(configuration.releaseReferences == [Configuration.Reference(file: "README.md", pattern: "from: \"(.*)\"")])
    #expect(configuration.validate == [["swift", "test"]])
    #expect(!configuration.githubRelease)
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

  @Test func rejectsTheWrongType() throws {
    #expect(throws: ReleaseError.self) {
      try Configuration.load(from: directory(with: #"{ "githubRelease": "yes" }"#))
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
