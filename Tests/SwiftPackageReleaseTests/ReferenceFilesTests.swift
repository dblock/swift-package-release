import Foundation
import Testing

@testable import SwiftPackageRelease

/// References whose file is a glob, and references to workflows.
@Suite struct ReferenceFilesTests {
  let date = "2026/12/15"
  let old = "\"version\": \"1.2.0\"\n"

  private func configuration(version: [String] = [], release: [String] = [], nextVersion: String = "patch") -> String {
    func references(_ files: [String]) -> String {
      files.map { "{ \"file\": \"\($0)\", \"pattern\": \"\\\"version\\\": \\\"([^\\\"]+)\\\"\" }" }.joined(separator: ", ")
    }
    return """
      { "version-references": [\(references(version))], "release-references": [\(references(release))], "next-version": "\(nextVersion)" }
      """
  }

  private func repository(_ glob: String, files: [String]) throws -> TestRepository {
    try TestRepository(
      files: Dictionary(uniqueKeysWithValues: files.map { ($0, old) }), configuration: configuration(version: [glob]))
  }

  /// The message that stops a release, after checking that it changed and pushed nothing.
  private func failure(_ repository: TestRepository, dryRun: Bool = false) throws -> String? {
    let head = try repository.git.head()
    let error = try thrownError { [workflow = try repository.workflow()] in
      _ = try workflow.run(bump: nil, date: date, dryRun: dryRun)
    }
    #expect(try repository.git.isClean())
    #expect(try repository.git.head() == head)
    #expect(try repository.gitRemote("rev-parse", "master") == head)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") == nil)
    return error?.message
  }

  @Test func releasesWithGlobsInBothKindsOfReferences() throws {
    let repository = try TestRepository(
      files: [
        "package.json": old, "web/app/package.json": old, "web/.hidden/package.json": old, "web/empty/package.json": "{}\n",
        "docs/a.md": old, "docs/deep/b.md": old, "docs/deep/c.md": "Nothing.\n",
      ], configuration: configuration(version: ["**/package.json"], release: ["docs/**"]))
    defer { repository.remove() }
    try repository.write(".gitignore", "node_modules/\n")
    // Bytes that are not UTF-8 around a version that the pattern would match.
    let binary = Data([0xE9]) + Data(old.utf8)
    try binary.write(to: repository.work.appendingPathComponent("docs/latin-1.md"))
    try repository.commit("Add files")
    try repository.write("node_modules/x/package.json", old)

    let capture = Capture()
    try repository.workflow(capture: capture).run(bump: nil, date: date, dryRun: false)

    for file in ["package.json", "web/app/package.json", "web/.hidden/package.json"] {
      #expect(try repository.gitRemote("show", "1.3.0:\(file)") == "\"version\": \"1.3.0\"")
      #expect(try repository.gitRemote("show", "master:\(file)") == "\"version\": \"1.3.1\"")
    }
    for file in ["docs/a.md", "docs/deep/b.md"] {
      #expect(try repository.gitRemote("show", "master:\(file)") == "\"version\": \"1.3.0\"")
    }
    #expect(
      try repository.gitRemote("diff", "--name-only", "1.3.0~1", "1.3.0")
        == "CHANGELOG.md\ndocs/a.md\ndocs/deep/b.md\npackage.json\nweb/.hidden/package.json\nweb/app/package.json")
    #expect(try repository.read("web/empty/package.json") == "{}\n")
    #expect(try repository.read("node_modules/x/package.json") == old)
    #expect(try Data(contentsOf: repository.work.appendingPathComponent("docs/latin-1.md")) == binary)
    #expect(try repository.git.isClean())

    #expect(capture.lines.contains("**/package.json sets 1.3.0 in package.json, web/.hidden/package.json, web/app/package.json."))
    #expect(capture.lines.contains("**/package.json skips files that the pattern does not match: web/empty/package.json."))
    #expect(capture.lines.contains("docs/** sets 1.3.0 in docs/a.md, docs/deep/b.md."))
    #expect(capture.lines.contains("docs/** skips files that the pattern does not match: docs/deep/c.md, docs/latin-1.md."))
    #expect(capture.lines.contains("**/package.json sets 1.3.1 in package.json, web/.hidden/package.json, web/app/package.json."))
    #expect(!capture.text.contains("docs/** sets 1.3.1"))
  }

  @Test func aDryRunNamesTheFiles() throws {
    let repository = try TestRepository(
      files: ["a.json": old, "b.json": "{}\n"], configuration: configuration(version: ["*.json"]))
    defer { repository.remove() }
    let capture = Capture()
    try repository.workflow(capture: capture).run(bump: nil, date: date, dryRun: true)
    #expect(capture.lines.contains("*.json sets 1.3.0 in a.json."))
    #expect(capture.lines.contains("*.json skips files that the pattern does not match: b.json, spr.json."))
    #expect(try repository.read("a.json") == old)
    #expect(try repository.git.isClean())
  }

  @Test func aPrereleaseLeavesTheFilesOfReleaseReferences() throws {
    let repository = try TestRepository(
      files: ["a.json": old, "a.md": old], configuration: configuration(version: ["*.json"], release: ["a.m[d]"]))
    defer { repository.remove() }
    try repository.workflow().run(bump: .exact(#require(Version("1.3.0-rc.1"))), date: date, dryRun: false)
    #expect(try repository.gitRemote("show", "1.3.0-rc.1:a.json") == "\"version\": \"1.3.0-rc.1\"")
    #expect(try repository.gitRemote("show", "1.3.0-rc.1:a.md") == "\"version\": \"1.2.0\"")
  }

  @Test func aChannelBuildSetsTheFilesOfAGlob() throws {
    let repository = try TestRepository(
      files: ["web/a.json": old, "web/b.json": old],
      configuration: """
        {
          "version-references": [{ "file": "web/*.json", "pattern": "\\"version\\": \\"([^\\"]+)\\"" }],
          "channels": { "beta": {} }
        }
        """)
    defer { repository.remove() }
    let plan = try repository.workflow().run(bump: nil, date: date, dryRun: false, channel: "beta")
    #expect(
      try repository.gitRemote("diff", "--name-only", "\(plan.tag)~1", plan.tag) == "web/a.json\nweb/b.json")
    #expect(try repository.gitRemote("show", "\(plan.tag):web/b.json") == "\"version\": \"\(plan.version)\"")
    #expect(try repository.git.isClean())
  }

  @Test(arguments: [
    ("*/package.json", ["web/package.json"]),
    ("web/*", ["web/[id].json", "web/i.json", "web/package.json"]),
    // An existing name is not a glob, even when it would match another file.
    ("web/[id].json", ["web/[id].json"]),
    ("web/[i].json", ["web/i.json"]),
    ("web/**/*.json", ["web/[id].json", "web/a/b/package.json", "web/a/package.json", "web/i.json", "web/package.json"]),
    ("{,web/}pack[a-b]ge.jso?", ["package.json", "web/package.json"]),
  ])
  func setsOnlyTheFilesThatMatch(_ glob: String, _ expected: [String]) throws {
    let files = [
      "package.json", "web/package.json", "web/a/package.json", "web/a/b/package.json", "web/[id].json", "web/i.json",
      "other/a/package.json",
    ]
    let repository = try repository(glob, files: files)
    defer { repository.remove() }
    try repository.workflow().run(bump: nil, date: date, dryRun: false)
    let changed = try repository.gitRemote("-c", "core.quotePath=false", "diff", "--name-only", "1.3.0~1", "1.3.0")
    #expect(changed.split(separator: "\n").map(String.init) == ["CHANGELOG.md"] + expected)
  }

  @Test func aFileThatSeveralReferencesMatchIsChangedOnce() throws {
    let repository = try TestRepository(
      files: ["a.json": old + "\"other\": \"1.2.0\"\n"],
      configuration: """
        {
          "version-references": [
            { "file": "*.json", "pattern": "\\"version\\": \\"([^\\"]+)\\"" },
            { "file": "./a.json", "pattern": "\\"other\\": \\"([^\\"]+)\\"" },
            { "file": "a.*", "pattern": "\\"other\\": \\"([^\\"]+)\\"" }
          ]
        }
        """)
    defer { repository.remove() }
    try repository.workflow().run(bump: nil, date: date, dryRun: false)
    #expect(try repository.gitRemote("show", "1.3.0:a.json") == "\"version\": \"1.3.0\"\n\"other\": \"1.3.0\"")
  }

  @Test func matchesTheFilesOfAPackageInADirectory() throws {
    let configuration = configuration(version: ["**/*.json"])
    let repository = try TestRepository(files: [
      "top.json": old, "package/a.json": old, "package/.github/workflows/a.json": old, "package/spr.json": configuration,
      "package/CHANGELOG.md": TestRepository.changelog,
    ])
    defer { repository.remove() }
    let root = repository.work.appendingPathComponent("package")
    let workflow = ReleaseWorkflow(
      root: root, configuration: try Configuration.load(from: root), runner: ProcessRunner(), host: FakeHost())
    try workflow.run(bump: nil, date: date, dryRun: false)
    #expect(
      try repository.gitRemote("diff", "--name-only", "1.3.0~1", "1.3.0")
        == "package/.github/workflows/a.json\npackage/CHANGELOG.md\npackage/a.json")
  }

  @Test(arguments: [
    ("*.toml", "The reference file *.toml matches no file that Git tracks."),
    ("node_modules/*.json", "The reference file node_modules/*.json matches no file that Git tracks."),
    (".git/*", "The reference file .git/* matches no file that Git tracks."),
    ("*.md", "The pattern for *.md does not match in any file: \"version\": \"([^\"]+)\""),
    ("web/**.json", "The reference file \"web/**.json\" has a ** that is not a whole segment."),
    ("{a,b**}/a.json", "The reference file \"{a,b**}/a.json\" has a ** that is not a whole segment."),
    ("[a.json", "The glob \"[a.json\" has a [ without a closing ]."),
    ("{a.json", "The glob \"{a.json\" has a { without a closing }."),
    ("../*.json", "The reference file \"../*.json\" must be relative to the package root, without .., backslashes, or empty segments."),
    (
      "{a,/tmp}/*.json",
      "The reference file \"{a,/tmp}/*.json\" must be relative to the package root, without .., backslashes, or empty segments."
    ),
    ("/tmp/*.json", "The reference file \"/tmp/*.json\" must be relative to the package root, without .., backslashes, or empty segments."),
    (
      #"web\\*.json"#,
      #"The reference file "web\*.json" must be relative to the package root, without .., backslashes, or empty segments."#
    ),
  ])
  func stopsOnAGlobThatCannotSetAFile(_ glob: String, _ message: String) throws {
    let repository = try repository(glob, files: ["a.json", "web/a.json"])
    defer { repository.remove() }
    try repository.write(".gitignore", "node_modules/\n")
    try repository.commit("Ignore")
    try repository.write("node_modules/a.json", old)
    #expect(try failure(repository) == message)
    #expect(try failure(repository, dryRun: true) == message)
  }

  @Test func stopsOnALiteralFileThatDoesNotMatch() throws {
    let repository = try TestRepository(files: ["a.json": "{}\n"], configuration: configuration(version: ["a.json"]))
    defer { repository.remove() }
    #expect(try failure(repository) == "The pattern for a.json does not match: \"version\": \"([^\"]+)\"")
  }

  @Test(arguments: ["run.sh", "*.sh"])
  func keepsTheExecutableBit(_ file: String) throws {
    let repository = try repository(file, files: ["run.sh"])
    defer { repository.remove() }
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: repository.work.appendingPathComponent("run.sh").path)
    try repository.commit("Make it executable")
    try repository.workflow().run(bump: nil, date: date, dryRun: false)
    #expect(try repository.gitRemote("ls-tree", "master", "run.sh").hasPrefix("100755 "))
  }

  @Test(arguments: [(0o644, "100644 "), (0o755, "100755 ")])
  func aLiteralSymbolicLinkGetsThePermissionsOfItsTarget(_ permissions: Int, _ mode: String) throws {
    let repository = try repository("link.sh", files: ["run.sh"])
    defer { repository.remove() }
    let target = repository.work.appendingPathComponent("run.sh").path
    try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: target)
    try FileManager.default.createSymbolicLink(
      atPath: repository.work.appendingPathComponent("link.sh").path, withDestinationPath: "run.sh")
    try repository.commit("Add a link")
    try repository.workflow().run(bump: nil, date: date, dryRun: false)
    #expect(try repository.gitRemote("ls-tree", "1.3.0", "link.sh").hasPrefix(mode))
    #expect(try repository.gitRemote("show", "1.3.0:link.sh").contains("1.3.0"))
    #expect(try repository.gitRemote("show", "1.3.0:run.sh").contains("1.2.0"))
  }

  @Test func stopsOnATrackedSymbolicLink() throws {
    let repository = try repository("*.json", files: ["a.json"])
    defer { repository.remove() }
    try FileManager.default.createSymbolicLink(
      atPath: repository.work.appendingPathComponent("z.json").path, withDestinationPath: "a.json")
    try repository.commit("Add a link")
    #expect(try failure(repository) == "The reference file z.json, which *.json matches, is not a regular file.")
  }

  @Test func skipsASubmodule() throws {
    let repository = try repository("**", files: ["a.json"])
    defer { repository.remove() }
    let commit = try repository.git.head()
    try repository.gitWork("update-index", "--add", "--cacheinfo", "160000,\(commit),module")
    try FileManager.default.createDirectory(
      at: repository.work.appendingPathComponent("module"), withIntermediateDirectories: true)
    try repository.gitWork("commit", "--quiet", "-m", "Add a submodule")
    try repository.gitWork("push", "--quiet", "origin", "master")
    try repository.workflow().run(bump: nil, date: date, dryRun: false)
    #expect(try repository.gitRemote("diff", "--name-only", "1.3.0~1", "1.3.0") == "CHANGELOG.md\na.json")
  }

  @Test func writesNothingWhenOneFileCannotBeSet() throws {
    let repository = try TestRepository(
      files: ["a.txt": "version 1.2.0\n", "b.txt": "version\n"],
      configuration: #"{ "version-references": [{ "file": "*.txt", "pattern": "version(?: ([0-9.]+))?" }] }"#)
    defer { repository.remove() }
    #expect(try failure(repository) == "The pattern for b.txt matched without capturing a version: version(?: ([0-9.]+))?")
  }

  // MARK: Deleted Files

  private func workflow(_ repository: TestRepository, hooks: LifecycleHooks) throws -> ReleaseWorkflow {
    ReleaseWorkflow(
      root: repository.work, configuration: try .load(from: repository.work), runner: ProcessRunner(), host: FakeHost(), hooks: hooks)
  }

  /// Hooks that delete files before a step, without staging that.
  private func deleting(_ files: [String], before step: ReleaseStep) -> LifecycleHooks {
    LifecycleHooks().before(step) { context in
      for file in files { try FileManager.default.removeItem(at: context.root.appendingPathComponent(file)) }
    }
  }

  @Test func skipsAFileThatAHookDeletesBeforeTheNextVersion() throws {
    let repository = try repository("web/*.json", files: ["web/a.json", "web/b.json", "web/c.json"])
    defer { repository.remove() }
    try workflow(repository, hooks: deleting(["web/b.json"], before: .next)).run(bump: nil, date: date, dryRun: false)
    #expect(try repository.gitRemote("show", "1.3.0:web/b.json") == "\"version\": \"1.3.0\"")
    #expect(try repository.gitRemote("ls-tree", "-r", "--name-only", "master", "web") == "web/a.json\nweb/c.json")
    for file in ["web/a.json", "web/c.json"] {
      #expect(try repository.gitRemote("show", "master:\(file)") == "\"version\": \"1.3.1\"")
    }
    #expect(try repository.git.isClean())
  }

  @Test func skipsAFileThatAHookDeletesBeforeTheRelease() throws {
    let repository = try TestRepository(
      files: ["web/a.json": old, "web/b.json": old, "docs/a.md": old, "docs/b.md": old],
      configuration: configuration(version: ["web/*.json"], release: ["docs/*"]))
    defer { repository.remove() }
    try workflow(repository, hooks: deleting(["web/b.json", "docs/b.md"], before: .prepare)).run(
      bump: nil, date: date, dryRun: false)
    #expect(try repository.gitRemote("ls-tree", "-r", "--name-only", "1.3.0", "docs", "web") == "docs/a.md\nweb/a.json")
    #expect(try repository.gitRemote("show", "1.3.0:docs/a.md") == "\"version\": \"1.3.0\"")
    #expect(try repository.gitRemote("show", "master:web/a.json") == "\"version\": \"1.3.1\"")
    #expect(try repository.git.isClean())
  }

  @Test func stopsWhenAHookDeletesEveryFileThatMatches() throws {
    let repository = try repository("web/*.json", files: ["web/a.json", "web/b.json"])
    defer { repository.remove() }
    let head = try repository.git.head()
    let error = try thrownError { [workflow = try workflow(repository, hooks: deleting(["web/a.json", "web/b.json"], before: .prepare))] in
      _ = try workflow.run(bump: nil, date: date, dryRun: false)
    }
    #expect(error?.message == "The reference file web/*.json matches no file that Git tracks.")
    #expect(try repository.git.isClean())
    #expect(try repository.gitRemote("rev-parse", "master") == head)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") == nil)
  }

  @Test func stopsOnASymbolicLinkToAMissingFile() throws {
    let repository = try repository("*.json", files: ["a.json"])
    defer { repository.remove() }
    try FileManager.default.createSymbolicLink(
      atPath: repository.work.appendingPathComponent("z.json").path, withDestinationPath: "missing.json")
    try repository.commit("Add a link")
    #expect(try failure(repository) == "The reference file z.json, which *.json matches, is not a regular file.")
  }

  /// The release would leave the old version in the file that is not checked out.
  @Test func stopsOnAFileOutsideOfASparseCheckout() throws {
    let repository = try repository("**/a.json", files: ["docs/a.json", "web/a.json"])
    defer { repository.remove() }
    // The repository is a copy, and Git keeps a file that it takes for changed.
    try repository.gitWork("update-index", "--refresh")
    try repository.gitWork("sparse-checkout", "set", "docs")
    #expect(!FileManager.default.fileExists(atPath: repository.work.appendingPathComponent("web/a.json").path))
    #expect(try failure(repository) == "The reference file web/a.json, which **/a.json matches, is not a regular file.")
  }

  // MARK: Workflows

  @Test(arguments: [
    (
      "**/*.yml",
      "The reference file **/*.yml sets a version in .github/workflows/release.yml, which the token of a workflow cannot push. Use a glob that does not match it."
    ),
    (
      ".github/workflows/release.yml",
      "The reference file .github/workflows/release.yml is a workflow, which the token of a workflow cannot push. Remove the reference."
    ),
    (
      "./web/../.github/workflows/release.yml",
      "The reference file ./web/../.github/workflows/release.yml is a workflow, which the token of a workflow cannot push. Remove the reference."
    ),
  ])
  func stopsOnAWorkflow(_ file: String, _ message: String) throws {
    // The second file has the released version already, and only the next development version would change it.
    for content in [old, "\"version\": \"1.3.0\"\n"] {
      for (version, release) in [([file], []), ([], [file])] {
        let repository = try TestRepository(
          files: ["web/app.yml": old, ".github/workflows/release.yml": content],
          configuration: configuration(version: version, release: release))
        defer { repository.remove() }
        #expect(try failure(repository) == message)
        #expect(try failure(repository, dryRun: true) == message)
        #expect(thrownError { _ = try repository.workflow().preflight(bump: nil, date: date) }?.message == message)
      }
    }
  }

  @Test(arguments: [".GitHub/workflows/release.yml", ".github/Workflows/release.yml", "**/release.yml"])
  func stopsOnAWorkflowInAnyCase(_ file: String) throws {
    let path = file.contains("*") ? ".GITHUB/WORKFLOWS/release.yml" : file
    // The file has the released version already, so only the check of the path can stop the release.
    let repository = try TestRepository(
      files: [path: "\"version\": \"1.3.0\"\n"], configuration: configuration(release: [file]))
    defer { repository.remove() }
    #expect(try failure(repository)?.contains("which the token of a workflow cannot push") == true)
  }

  @Test func aLiteralWorkflowOfTheRepositoryStopsAPackageInADirectory() throws {
    let configuration = configuration(release: ["../.github/workflows/release.yml"])
    let repository = try TestRepository(files: [
      ".github/workflows/release.yml": old, "package/spr.json": configuration, "package/CHANGELOG.md": TestRepository.changelog,
    ])
    defer { repository.remove() }
    let root = repository.work.appendingPathComponent("package")
    let workflow = ReleaseWorkflow(
      root: root, configuration: try Configuration.load(from: root), runner: ProcessRunner(), host: FakeHost())
    #expect(thrownError { _ = try workflow.run(bump: nil, date: date, dryRun: false) }?.message.contains("is a workflow") == true)
  }

  @Test func aGlobSkipsAWorkflowThatThePatternDoesNotMatch() throws {
    let repository = try TestRepository(
      files: ["web/app.yml": old, ".github/workflows/release.yml": "on: push\n", ".github/other.yml": old],
      configuration: configuration(version: ["**/*.yml"]))
    defer { repository.remove() }
    let capture = Capture()
    try repository.workflow(capture: capture).run(bump: nil, date: date, dryRun: false)
    #expect(capture.lines.contains("**/*.yml sets 1.3.0 in .github/other.yml, web/app.yml."))
    #expect(capture.lines.contains("**/*.yml skips files that the pattern does not match: .github/workflows/release.yml."))
  }

  @Test(arguments: ["**/*.yml", ".github/workflows/release.yml"])
  func aPrereleaseDoesNotStopOnAWorkflowOfReleaseReferences(_ file: String) throws {
    let repository = try TestRepository(
      files: ["a.json": old, ".github/workflows/release.yml": old],
      configuration: configuration(version: ["*.json"], release: [file]))
    defer { repository.remove() }
    try repository.workflow().run(bump: .exact(#require(Version("1.3.0-rc.1"))), date: date, dryRun: false)
    #expect(try repository.gitRemote("show", "1.3.0-rc.1:a.json") == "\"version\": \"1.3.0-rc.1\"")
    #expect(try repository.gitRemote("show", "master:.github/workflows/release.yml") == "\"version\": \"1.2.0\"")
  }
}
