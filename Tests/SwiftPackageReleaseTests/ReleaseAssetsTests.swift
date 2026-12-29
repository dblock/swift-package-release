import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct ReleaseAssetsTests {
  let date = "2026/12/15"

  private func temporary() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("spr-assets-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func write(_ text: String, to path: String, in root: URL) throws {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
  }

  // MARK: Selecting

  @Test func selectsMatchingRegularFiles() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    try write("a", to: "out/App.xcframework.zip", in: root)
    try write("b", to: "out/nested/tool.tar.gz", in: root)
    try write("c", to: "out/notes.txt", in: root)
    try write("d", to: ".git/x.zip", in: root)
    #expect(
      try ReleaseAssets.select(patterns: ["out/*.zip", "out/**/*.tar.gz"], in: root) == [
        "out/App.xcframework.zip", "out/nested/tool.tar.gz",
      ])
  }

  @Test func neverSearchesGit() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    try write("d", to: ".git/x.zip", in: root)
    #expect(throws: ReleaseError("The assets pattern \"**/*.zip\" matches no file.")) {
      try ReleaseAssets.select(patterns: ["**/*.zip"], in: root)
    }
  }

  @Test func requiresEveryPatternToMatch() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    try write("a", to: "out/a.zip", in: root)
    #expect(throws: ReleaseError("The assets pattern \"out/*.tar.gz\" matches no file.")) {
      try ReleaseAssets.select(patterns: ["out/*.zip", "out/*.tar.gz"], in: root)
    }
  }

  @Test func rejectsASymbolicLink() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    try write("a", to: "out/a.zip", in: root)
    try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("out/b.zip").path, withDestinationPath: "a.zip")
    #expect(throws: ReleaseError("The asset out/b.zip is a symbolic link. Assets must be regular files.")) {
      try ReleaseAssets.select(patterns: ["out/*.zip"], in: root)
    }
  }

  @Test func rejectsADirectoryThatMatches() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    try write("a", to: "out/App.xcframework/Info.plist", in: root)
    #expect(
      throws: ReleaseError(
        "The assets pattern \"out/App.xcframework\" matches only directories. Archive them in the package-command and attach the archives.")
    ) {
      try ReleaseAssets.select(patterns: ["out/App.xcframework"], in: root)
    }
  }

  @Test func doesNotSearchALinkedDirectory() throws {
    let root = try temporary()
    let outside = try temporary()
    defer {
      try? FileManager.default.removeItem(at: root)
      try? FileManager.default.removeItem(at: outside)
    }
    try write("a", to: "a.zip", in: outside)
    try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("out").path, withDestinationPath: outside.path)
    #expect(throws: ReleaseError("The assets pattern \"out/*.zip\" matches no file.")) {
      try ReleaseAssets.select(patterns: ["out/*.zip"], in: root)
    }
  }

  @Test(arguments: ["", "/abs/*.zip", "../x.zip", "out/../x.zip", "out//x.zip", "out\\x.zip", "out/[x.zip", "{a/..,b}/x", "{/x,y}"])
  func rejectsPatternsOutsideTheRoot(_ pattern: String) {
    #expect(throws: ReleaseError.self) { try ReleaseAssets.validate(pattern: pattern) }
  }

  // MARK: Retaining

  @Test func retainsCopiesWithAnInventory() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    try write("zip bytes", to: "out/App.zip", in: root)
    try write("tool bytes", to: "bin/tool", in: root)
    let directory = root.appendingPathComponent("retained")
    let commit = String(repeating: "a", count: 40)
    let retained = try ReleaseAssets.retain(
      paths: ["bin/tool", "out/App.zip"], from: root, into: directory, name: "widget", version: "1.3.0", commit: commit)
    #expect(retained.inventory.assets.map(\.name) == ["tool", "App.zip"])
    #expect(retained.inventory.assets[1] == ReleaseAsset(name: "App.zip", size: 9, sha256: SHA256.hex(Data("zip bytes".utf8))))
    #expect(retained.all.map(\.name) == ["tool", "App.zip", "widget-1.3.0.assets.json"])
    #expect(try String(contentsOf: directory.appendingPathComponent("App.zip"), encoding: .utf8) == "zip bytes")
    let data = try Data(contentsOf: directory.appendingPathComponent("widget-1.3.0.assets.json"))
    #expect(try JSONDecoder().decode(AssetInventory.self, from: data) == retained.inventory)
    #expect(retained.inventoryAsset == ReleaseAsset(name: "widget-1.3.0.assets.json", size: data.count, sha256: SHA256.hex(data)))
    let text = String(decoding: data, as: UTF8.self)
    #expect(text.contains("\"commit\" : \"\(commit)\""))
    #expect(text.contains("\"version\" : \"1.3.0\""))
    try retained.verify()

    try "changed".write(to: directory.appendingPathComponent("App.zip"), atomically: true, encoding: .utf8)
    #expect(throws: ReleaseError("The retained asset App.zip changed after it was retained.")) { try retained.verify() }
    try FileManager.default.removeItem(at: directory.appendingPathComponent("App.zip"))
    #expect(throws: ReleaseError.self) { try retained.verify() }
  }

  @Test func matchesNamesThatStartWithADot() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    try write("a", to: ".build/out/a.zip", in: root)
    #expect(try ReleaseAssets.select(patterns: ["**/*.zip"], in: root) == [".build/out/a.zip"])
  }

  @Test(arguments: ["a#b.zip", "a b.zip", ".hidden", "café.zip"])
  func rejectsANameGitHubWouldChange(_ name: String) throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    try write("a", to: "out/\(name)", in: root)
    let error = thrownError {
      _ = try ReleaseAssets.retain(
        paths: ["out/\(name)"], from: root, into: root.appendingPathComponent("r"), name: "x", version: "1.0.0", commit: "c")
    }
    #expect(error?.message.hasPrefix("The asset out/\(name) has a name that GitHub would change.") == true)
  }

  @Test func rejectsNamesThatDifferOnlyInCase() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    try write("a", to: "a/Tool.zip", in: root)
    try write("b", to: "b/tool.zip", in: root)
    #expect(throws: ReleaseError("Two assets are named tool.zip. Each attached file needs a distinct name.")) {
      try ReleaseAssets.retain(
        paths: ["a/Tool.zip", "b/tool.zip"], from: root, into: root.appendingPathComponent("r"), name: "x", version: "1.0.0", commit: "c")
    }
  }

  @Test func rejectsTwoFilesWithTheSameName() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    try write("a", to: "a/tool", in: root)
    try write("b", to: "b/tool", in: root)
    #expect(throws: ReleaseError("Two assets are named tool. Each attached file needs a distinct name.")) {
      try ReleaseAssets.retain(
        paths: ["a/tool", "b/tool"], from: root, into: root.appendingPathComponent("r"), name: "x", version: "1.0.0", commit: "c")
    }
  }

  @Test func rejectsTheNameOfTheInventory() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    try write("a", to: "out/x-1.0.0.assets.json", in: root)
    #expect(throws: ReleaseError("The asset out/x-1.0.0.assets.json has the name of the inventory that spr attaches, x-1.0.0.assets.json."))
    {
      try ReleaseAssets.retain(
        paths: ["out/x-1.0.0.assets.json"], from: root, into: root.appendingPathComponent("r"), name: "x", version: "1.0.0", commit: "c")
    }
  }

  @Test(arguments: [
    ("git@github.com:dblock/swift-package-release.git", "swift-package-release"),
    ("https://github.com/dblock/Widget/", "Widget"),
    ("/tmp/remote.git", "remote"),
    ("", nil),
    ("https://example.com/..", nil),
  ])
  func namesThePackageAfterItsURL(_ url: String, _ expected: String?) {
    #expect(AssetInventory.packageName(remoteURL: url) == expected)
  }

  @Test func expandsPlaceholders() {
    #expect(
      ReleaseAssets.expand(
        ["check", "--dir={artifact-directory}", "{release-version}", "{unknown}"],
        placeholders: [
          "artifact-directory": "/tmp/a", "release-version": "1.0.0",
        ]) == ["check", "--dir=/tmp/a", "1.0.0", "{unknown}"])
  }

  // MARK: Releasing

  static let configuration = """
    {
      "package-command": ["sh", "-c", "mkdir -p .build/out && printf 'zip %s' \\"$SPR_RELEASE_VERSION\\" > .build/out/App-{release-version}.zip && test {release-commit} = \\"$SPR_RELEASE_COMMIT\\""],
      "artifact-check-command": ["sh", "-c", "printf '%s %s %s %s\\n' \\"$1\\" \\"$SPR_RELEASE_VERSION\\" \\"$SPR_RELEASE_COMMIT\\" \\"$SPR_ASSET_DIRECTORY\\" > $(git rev-parse --git-common-dir)/../../check.txt; ls \\"$1\\" >> $(git rev-parse --git-common-dir)/../../check.txt", "sh", "{artifact-directory}"],
      "assets": [".build/out/*.zip"]
    }
    """

  private func repository(configuration: String = ReleaseAssetsTests.configuration) throws -> TestRepository {
    try TestRepository(files: [".gitignore": ".build/\n"], configuration: configuration)
  }

  @Test func attachesBuiltFilesToTheRelease() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    let capture = Capture()
    try repository.workflow(host: host, capture: capture).run(bump: nil, date: date, dryRun: false)

    let releaseCommit = try repository.gitRemote("rev-parse", "1.3.0^{commit}")
    #expect(host.uploads == ["App-1.3.0.zip", "remote-1.3.0.assets.json"])
    #expect(host.assets["1.3.0"]?["App-1.3.0.zip"] == SHA256.hex(Data("zip 1.3.0".utf8)))
    // The check ran against the retained copies, with the release identity.
    let check = try String(contentsOf: repository.directory.appendingPathComponent("check.txt"), encoding: .utf8)
    let lines = check.split(separator: "\n").map(String.init)
    let fields = lines[0].split(separator: " ").map(String.init)
    #expect(fields.count == 4)
    #expect(fields[0] == fields[3], "\(check)")
    #expect(fields[0].contains("spr-assets-"))
    #expect(fields[1] == "1.3.0")
    #expect(fields[2] == releaseCommit)
    #expect(Array(lines.dropFirst()) == ["App-1.3.0.zip", "remote-1.3.0.assets.json"])
    // The retained copies are removed after a release.
    #expect(!FileManager.default.fileExists(atPath: fields[0]))
    #expect(capture.text.contains("Attached 2 assets to the GitHub Release 1.3.0, 2 uploaded."))
    #expect(capture.text.contains("Released 1.3.0."))
  }

  @Test func buildsAndChecksTheAssetsInADryRun() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    let capture = Capture()
    let head = try repository.git.head()
    try repository.workflow(host: host, capture: capture).run(bump: nil, date: date, dryRun: true)
    #expect(capture.text.contains("App-1.3.0.zip, remote-1.3.0.assets.json would be attached to the GitHub Release 1.3.0."))
    // The package command ran in a worktree that is gone, so a later release cannot pick up what it built.
    #expect(!FileManager.default.fileExists(atPath: repository.work.appendingPathComponent(".build").path))
    #expect(try repository.gitWork("worktree", "list").split(separator: "\n").count == 1)
    #expect(try repository.git.head() == head)
    #expect(try repository.git.isClean())
    #expect(try !repository.git.localTagExists("1.3.0"))
    #expect(try repository.read("CHANGELOG.md") == TestRepository.changelog)
    #expect(host.releases.isEmpty)
  }

  /// Runs a release that fails before the tag, and checks that nothing was published and the release commit was undone.
  private func expectUndone(_ configuration: String, _ message: String) throws {
    let repository = try repository(configuration: configuration)
    defer { repository.remove() }
    let host = FakeHost()
    let head = try repository.git.head()
    let error = thrownError { try repository.workflow(host: host).run(bump: nil, date: date, dryRun: false) }
    #expect(error?.message == "\(message) Undid the release commit, which was not pushed.")
    #expect(try repository.git.head() == head)
    #expect(try !repository.git.localTagExists("1.3.0"))
    #expect(try repository.gitRemote("rev-parse", "master") == head)
    #expect(host.releases.isEmpty)
    #expect(try repository.read("CHANGELOG.md") == TestRepository.changelog)
  }

  @Test func undoesTheReleaseCommitWhenThePackageCommandFails() throws {
    try expectUndone(
      #"{ "package-command": ["false"], "artifact-check-command": ["true"], "assets": ["out/*"] }"#, "false failed with status 1.")
  }

  @Test func undoesTheReleaseCommitWhenNothingMatches() throws {
    try expectUndone(
      #"{ "package-command": ["true"], "artifact-check-command": ["true"], "assets": ["out/*"] }"#,
      "The assets pattern \"out/*\" matches no file.")
  }

  @Test func undoesTheReleaseCommitWhenThePackageCommandChangesTheCheckout() throws {
    try expectUndone(
      #"{ "package-command": ["sh", "-c", "echo x > built.zip"], "artifact-check-command": ["true"], "assets": ["*.zip"] }"#,
      "The package-command in spr.json changed the checkout (1 path):\n  ?? built.zip\nWrite its output to an ignored directory, such as .build."
    )
  }

  @Test func undoesTheReleaseCommitWhenTheCheckFails() throws {
    try expectUndone(
      #"{ "package-command": ["sh", "-c", "mkdir -p .build && echo x > .build/a.zip"], "artifact-check-command": ["false"], "assets": [".build/*.zip"] }"#,
      "false failed with status 1.")
  }

  @Test func detectsACheckThatChangesTheRetainedFiles() throws {
    try expectUndone(
      #"{ "package-command": ["sh", "-c", "mkdir -p .build && echo x > .build/a.zip"], "artifact-check-command": ["sh", "-c", "echo y > \"$SPR_ASSET_DIRECTORY/a.zip\""], "assets": [".build/*.zip"] }"#,
      "The retained asset a.zip changed after it was retained.")
  }

  @Test func saysHowToResetWhenTheReleaseCommitCannotBeUndone() throws {
    let repository = try repository(
      configuration: #"{ "package-command": ["false"], "artifact-check-command": ["true"], "assets": ["out/*"] }"#)
    defer { repository.remove() }
    let head = try repository.git.head()
    let runner = SelectiveRunner(failing: { $0.starts(with: ["git", "reset"]) })
    let error = thrownError { try repository.workflow(runner: runner).run(bump: nil, date: date, dryRun: false) }
    let commit = try repository.git.head()
    #expect(
      error?.message
        == "false failed with status 1. The release commit \(commit.prefix(7)) is not pushed; reset master to \(head.prefix(7)).")
    #expect(try !repository.git.localTagExists("1.3.0"))
  }

  @Test func undoesNothingWhenThereIsNoReleaseCommit() throws {
    let repository = try TestRepository(
      files: [".gitignore": ".build/\n"],
      configuration:
        #"{ "changelog-format": "github-release-notes", "package-command": ["false"], "artifact-check-command": ["true"], "assets": ["out/*"] }"#
    )
    defer { repository.remove() }
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: FakeHost(),
      releaseNotes: StaticNotes())
    let head = try repository.git.head()
    #expect(thrownError { try workflow.run(bump: .minor, date: date, dryRun: false) }?.message == "false failed with status 1.")
    #expect(try repository.git.head() == head)
    #expect(try !repository.git.localTagExists("1.3.0"))
  }

  @Test func keepsTheRetainedFilesWhenAttachingFails() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    host.failToAttach = true
    let capture = Capture()
    let error = thrownError { try repository.workflow(host: host, capture: capture).run(bump: nil, date: date, dryRun: false) }
    #expect(error?.message == "Attaching the assets failed. The tag 1.3.0 is pushed, so run spr release 1.3.0 to finish the release.")
    let line = try #require(capture.lines.first { $0.hasPrefix("The retained assets are in ") })
    let directory = String(line.dropFirst("The retained assets are in ".count).dropLast())
    #expect(FileManager.default.fileExists(atPath: "\(directory)/App-1.3.0.zip"))
    #expect(FileManager.default.fileExists(atPath: "\(directory)/remote-1.3.0.assets.json"))
    try? FileManager.default.removeItem(atPath: directory)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") != nil)
  }

  @Test func refusesToReplaceADifferentAsset() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    host.assets = ["1.3.0": ["App-1.3.0.zip": String(repeating: "0", count: 64)]]
    let capture = Capture()
    let error = thrownError { try repository.workflow(host: host, capture: capture).run(bump: nil, date: date, dryRun: false) }
    #expect(error?.message.hasPrefix("The asset App-1.3.0.zip differs.") == true)
    #expect(host.uploads.isEmpty)
    removeRetained(capture)
  }

  /// Removes the copies a failed release kept and printed.
  private func removeRetained(_ capture: Capture) {
    if let line = capture.lines.first(where: { $0.hasPrefix("The retained assets are in ") }) {
      try? FileManager.default.removeItem(atPath: String(line.dropFirst("The retained assets are in ".count).dropLast()))
    }
  }

  @Test func needsAHostThatAttachesAssets() throws {
    let repository = try repository()
    defer { repository.remove() }
    let capture = Capture()
    let error = thrownError { try repository.workflow(host: MinimalHost(), capture: capture).run(bump: nil, date: date, dryRun: false) }
    #expect(error?.message.hasPrefix("This release host cannot attach assets.") == true)
    removeRetained(capture)
  }
}

/// Notes that never change, for releases without a changelog.
struct StaticNotes: ReleaseNotesProvider {
  func notes(for request: ReleaseNotesRequest) throws -> String { "- Notes." }
}
