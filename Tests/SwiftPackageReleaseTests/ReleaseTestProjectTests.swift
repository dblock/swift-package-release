import Foundation
import SwiftPackageRelease
import SwiftPackageReleaseTesting
import Testing

@Suite struct ReleaseTestProjectTests {
  private let changelog = "# Changelog\n\n## 1.0.0 (Next)\n\n- First release.\n- Your contribution here.\n"

  private func project(_ configuration: String? = nil, branch: String = "master") throws -> ReleaseTestProject {
    let project = try ReleaseTestProject(branch: branch)
    try project.write("CHANGELOG.md", changelog)
    if let configuration { try project.write("spr.json", configuration) }
    try project.commit()
    return project
  }

  @Test func releasesToTheSimulatedServices() throws {
    let project = try project(#"{ "destinations": ["github", "swift-package-index"] }"#, branch: "main")
    defer { project.remove() }
    project.index.status = .unknown
    let hooks = LifecycleHooks().after(.prepare) {
      try "\($0.plan.version)\n".write(to: $0.root.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
    }

    try project.release(hooks: hooks)

    #expect(project.host.releases.map(\.tag) == ["1.0.0"])
    #expect(project.index.submissions == [PackageRepository(owner: "example", name: "example")])
    #expect(try project.remoteFile("1.0.0", "VERSION") == "1.0.0\n")
    #expect(try project.remoteFile("main", "CHANGELOG.md").contains("## 1.0.1 (Next)"))
  }

  @Test func changesNothingInADryRun() throws {
    let project = try project()
    defer { project.remove() }

    try project.release(dryRun: true)

    #expect(project.host.releases.isEmpty)
    #expect(try project.git("tag", "--list").isEmpty)
  }

  @Test func finishesAReleaseThatTheHostRefused() throws {
    let project = try project()
    defer { project.remove() }
    project.host.failure = "GitHub is down."

    let error = thrownError { try project.release() }
    project.host.failure = nil
    let version = try #require(Version("1.0.0"))
    try project.release(bump: .exact(version))

    #expect(error?.message.hasPrefix("GitHub is down.") == true)
    #expect(project.host.releases.map(\.tag) == ["1.0.0"])
  }

  @Test func attachesAssetsAndPublishesContainers() throws {
    let project = try project(
      #"""
      { "destinations": ["github", "container"],
        "package-command": ["sh", "-c", "mkdir -p dist && echo image > dist/tool.tar"],
        "assets": ["dist/*.tar"],
        "artifact-check-command": ["true"],
        "containers": [{ "registry": "ghcr.io", "repository": "example/example", "images": ["tool.tar"] }] }
      """#)
    defer { project.remove() }
    try project.write(".gitignore", "dist/\n")
    try project.commit()

    try project.release()

    #expect(project.host.assets(tag: "1.0.0").map(\.name).contains("tool.tar"))
    let version = try #require(Version("1.0.0"))
    #expect(project.containers.published == [version])
  }

  @Test func runsNoGhCommands() throws {
    let project = try project()
    defer { project.remove() }

    let result = try project.runner.run("gh", ["auth", "status"], in: project.root)

    #expect(result.status == 1)
  }

  @Test func followsNoLinkAndProtectsTheGitDirectory() throws {
    let project = try project()
    defer { project.remove() }
    let outside = project.directory.appendingPathComponent("outside")
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: project.root.appendingPathComponent("link"), withDestinationURL: outside)

    for path in ["link/file", "link", ".GIT/config", "a/.git/b"] {
      #expect(throws: ReleaseError.self) { try project.write(path, "x") }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
  }

  @Test func copiesFilesOfAProject() throws {
    let source = try project()
    let target = try ReleaseTestProject()
    defer {
      source.remove()
      target.remove()
    }

    try target.copy(["CHANGELOG.md"], from: source.root)

    #expect(try String(contentsOf: target.root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8) == changelog)
    for path in ["../work/CHANGELOG.md", "/etc/hosts", ".git/config", "", "missing"] {
      #expect(throws: ReleaseError.self) { try target.copy([path], from: source.root) }
    }
  }
}
