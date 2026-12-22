import Foundation
import Testing

@testable import SwiftPackageRelease

/// Runs the built `spr` executable, as a user or a workflow would.
@Suite struct ExecutableTests {
  static var executable: URL {
    // Tests/SwiftPackageReleaseTests/ExecutableTests.swift -> the package root.
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return root.appendingPathComponent(".build/debug/spr")
  }

  private func run(_ arguments: [String], in directory: URL) throws -> CommandResult {
    try ProcessRunner().run(Self.executable.path, arguments, in: directory)
  }

  @Test func executableIsBuilt() {
    #expect(FileManager.default.isExecutableFile(atPath: Self.executable.path))
  }

  @Test func printsTheVersion() throws {
    let result = try run(["--version"], in: FileManager.default.temporaryDirectory)
    #expect(result.status == 0)
    #expect(result.output == "spr \(toolVersion)\n")
  }

  @Test func ignoresAReaderThatWentAway() throws {
    // As `spr release --dry-run | grep -q` does, the reader closes the pipe before spr writes its lines.
    let process = Process()
    process.executableURL = Self.executable
    process.arguments = ["--help"]
    let pipe = Pipe()
    process.standardOutput = pipe
    try pipe.fileHandleForReading.close()
    try process.run()
    process.waitUntilExit()
    // Exiting normally, or by SIGPIPE as a C program would, are both fine, but an uncaught exception aborts.
    #expect(process.terminationReason == .exit || process.terminationStatus == SIGPIPE)
    #expect(process.terminationStatus != SIGABRT)
  }

  @Test func exitsWithUsageStatusOnBadUsage() throws {
    let result = try run(["bogus"], in: FileManager.default.temporaryDirectory)
    #expect(result.status == 64)
    #expect(result.error.hasPrefix("Unknown command bogus."))
    #expect(result.output.isEmpty)
  }

  @Test func checksAReleaseInARealCheckout() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [] }"#)
    defer { repository.remove() }
    let version = try run(["version"], in: repository.work)
    #expect(version.output == "1.2.0\n")
    let dryRun = try run(["release", "--dry-run"], in: repository.work)
    #expect(dryRun.status == 0)
    #expect(dryRun.output.contains("Releasing 1.3.0 as tag 1.3.0"))
    let failure = try run(["release", "major", "--dry-run", "--directory", repository.directory.path], in: repository.work)
    #expect(failure.status == 1)
  }

  @Test func releasesInARealCheckout() throws {
    let repository = try TestRepository(configuration: #"{ "destinations": [] }"#)
    defer { repository.remove() }
    let result = try run(["release", "--date", "2026/12/15"], in: repository.work)
    #expect(result.status == 0)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") != nil)
  }

  /// Releases with GitHub release notes through a stand-in `gh` on the `PATH`, which logs each call and never reaches GitHub.
  @Test func releasesWithGitHubReleaseNotesInARealCheckout() throws {
    let repository = try TestRepository(
      files: ["X.podspec": "s.version = \"1.2.0\"\n"],
      configuration: """
        {
          "changelogFormat": "github-release-notes",
          "versionReferences": [{ "file": "X.podspec", "pattern": "s\\\\.version = \\"([^\\"]+)\\"" }]
        }
        """)
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let source = try repository.git.head()
    let changelog = try repository.read("CHANGELOG.md")
    let bin = repository.directory.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let gh = bin.appendingPathComponent("gh")
    try #"""
    #!/bin/sh
    dir=$(dirname "$0")
    printf '%s\n' "$*" >> "$dir/calls.log"
    case "$1" in
      api) printf '%s\n' "## What's Changed" "* Added a thing by @dev in https://github.com/example/example/pull/2" "" \
        "**Full Changelog**: https://github.com/example/example/compare/1.2.0...1.3.0" ;;
      release)
        while [ $# -gt 0 ]; do
          if [ "$1" = --notes-file ]; then cp "$2" "$dir/notes.md"; fi
          shift
        done ;;
    esac
    """#.write(to: gh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
    let path = "\(bin.path):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"

    let result = try ProcessRunner().run(
      "env", ["-u", "GITHUB_ACTIONS", "PATH=\(path)", Self.executable.path, "release", "minor"], in: repository.work)
    #expect(result.status == 0, "\(result.error)")

    let calls = try String(contentsOf: bin.appendingPathComponent("calls.log"), encoding: .utf8).split(separator: "\n")
    #expect(calls.count == 3)
    #expect(
      calls.first
        == "api --method POST repos/example/example/releases/generate-notes -f tag_name=1.3.0 -f target_commitish=\(source) -f previous_tag_name=1.2.0 --jq .body"
    )
    #expect(calls.dropFirst().first?.hasPrefix("release create 1.3.0 --verify-tag --title 1.3.0 --notes-file ") == true)
    #expect(calls.last == "release view 1.3.0")
    let expected = """
      ## What's Changed
      * Added a thing by @dev in https://github.com/example/example/pull/2

      **Full Changelog**: https://github.com/example/example/compare/1.2.0...1.3.0
      """
    #expect(try String(contentsOf: bin.appendingPathComponent("notes.md"), encoding: .utf8) == expected)
    #expect(result.output.contains("Generated the release notes:\n\(expected)\n"))
    #expect(try repository.read("CHANGELOG.md") == changelog)
    #expect(try repository.gitRemote("show", "1.3.0:CHANGELOG.md") + "\n" == changelog)
    #expect(try repository.gitRemote("show", "1.3.0:X.podspec") == "s.version = \"1.3.0\"")
  }

  /// Releases built assets through a stand-in `gh` that keeps the uploaded assets in a file, as GitHub would list them.
  @Test func attachesAssetsInARealCheckout() throws {
    let repository = try TestRepository(
      files: [".gitignore": ".build/\n"],
      configuration: """
        {
          "packageCommand": ["sh", "-c", "mkdir -p .build/dist && echo built > .build/dist/tool-$SPR_RELEASE_VERSION.tar.gz"],
          "artifactCheckCommand": ["test", "-f", "{artifact-directory}/tool-{release-version}.tar.gz"],
          "assets": [".build/dist/*.tar.gz"]
        }
        """)
    defer { repository.remove() }
    let bin = repository.directory.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let gh = bin.appendingPathComponent("gh")
    try #"""
    #!/bin/sh
    dir=$(dirname "$0")
    printf '%s\n' "$*" >> "$dir/calls.log"
    case "$1 $2" in
      "api "*) printf '['; cat "$dir/assets" 2>/dev/null; printf ']\n' ;;
      "release upload")
        file="$4"
        sum=$( (sha256sum "$file" 2>/dev/null || shasum -a 256 "$file") | cut -d' ' -f1)
        size=$(wc -c < "$file" | tr -d ' ')
        [ -s "$dir/assets" ] && printf ',' >> "$dir/assets"
        printf '{"name":"%s","size":%s,"state":"uploaded","digest":"sha256:%s"}' "$(basename "$file")" "$size" "$sum" >> "$dir/assets" ;;
    esac
    """#.write(to: gh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
    let path = "\(bin.path):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"

    let result = try ProcessRunner().run(
      "env", ["-u", "GITHUB_ACTIONS", "PATH=\(path)", Self.executable.path, "release"], in: repository.work)
    #expect(result.status == 0, "\(result.error)")
    let calls = try String(contentsOf: bin.appendingPathComponent("calls.log"), encoding: .utf8).split(separator: "\n")
    #expect(
      calls.filter { $0.hasPrefix("release upload 1.3.0 ") }.map { $0.split(separator: "/").last ?? "" } == [
        "tool-1.3.0.tar.gz", "remote-1.3.0.assets.json",
      ])
    let assets = try String(contentsOf: bin.appendingPathComponent("assets"), encoding: .utf8)
    #expect(
      assets.contains(#""name":"tool-1.3.0.tar.gz","size":6,"state":"uploaded","digest":"sha256:\#(SHA256.hex(Data("built\n".utf8)))""#))
    #expect(result.output.contains("Attached 2 assets to the GitHub Release 1.3.0, 2 uploaded."))
  }
}
