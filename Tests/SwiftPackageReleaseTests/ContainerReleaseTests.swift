import Foundation
import Testing

@testable import SwiftPackageRelease

struct ContainerReleaseTests {
  private static func json(_ extra: String = "") -> String {
    """
    {
      "destinations": ["github", "container"],
      "package-command": ["sh", "-c", "mkdir -p .build/dist && cp $(git rev-parse --git-common-dir)/../../image.tar .build/dist/image.tar"],
      "artifact-check-command": ["true"],
      "assets": [".build/dist/*.tar"],
      "containers": [{ "registry": "ghcr.io", "repository": "me/tool", "images": ["*.tar"] }]\(extra)
    }
    """
  }

  private func repository(_ configuration: String = ContainerReleaseTests.json(), changelog: String = TestRepository.changelog) throws
    -> TestRepository
  {
    let repository = try TestRepository(changelog: changelog, files: [".gitignore": ".build/\n"], configuration: configuration)
    try ImageArchive.saved().write(to: repository.directory.appendingPathComponent("image.tar"))
    return repository
  }

  private func workflow(
    _ repository: TestRepository, registry: FakeRegistry, host: FakeHost = FakeHost(), fetcher: Fetcher? = nil, capture: Capture = Capture()
  ) throws -> ReleaseWorkflow {
    let configuration = try Configuration.load(from: repository.work)
    return ReleaseWorkflow(
      root: repository.work, configuration: configuration, runner: ProcessRunner(), host: host, fetcher: fetcher,
      containers: ContainerPublisher(
        targets: configuration.containers, runner: ProcessRunner(), registry: { _ in registry }, report: capture.reporter),
      report: capture.reporter)
  }

  private func invalid(_ json: String) -> String {
    thrownError { _ = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8)) }?.message ?? ""
  }

  @Test func readsTheContainersOfTheConfiguration() throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(Self.json().utf8))
    #expect(configuration.containers == [ContainerTarget(registry: "ghcr.io", repository: "me/tool", images: ["*.tar"])])
    #expect(configuration.publishes(to: .container))
  }

  @Test func refusesAnIncompleteOrAmbiguousConfiguration() {
    let entry = #"{ "registry": "ghcr.io", "repository": "me/tool", "images": ["*.tar"] }"#
    func config(_ destinations: String = #"["github", "container"]"#, _ containers: String? = nil, assets: Bool = true) -> String {
      let list = containers ?? "[\(entry)]"
      let attached = assets ? #", "assets": ["a.tar"], "package-command": ["true"], "artifact-check-command": ["true"]"# : ""
      return #"{ "destinations": \#(destinations), "containers": \#(list)\#(attached) }"#
    }
    let cases = [
      (config(#"["github"]"#), "containers needs the container destination."),
      (config(#"["container"]"#), "need the github destination."),
      (config(assets: false), "needs assets"),
      (config(#"["github", "container"]"#, "[]"), "containers"),
      (config(#"["github", "container"]"#, "[\(entry), \(entry.replacingOccurrences(of: "ghcr.io", with: "GHCR.io"))]"), "twice"),
      (config(#"["github", "container"]"#, "[\(entry.replacingOccurrences(of: "me/tool", with: "Me/Tool"))]"), "repository"),
      (config(#"["github", "container"]"#, "[\(entry.replacingOccurrences(of: "ghcr.io", with: "https://ghcr.io"))]"), "registry"),
      (config(#"["github", "container"]"#, #"[{ "registry": "ghcr.io", "repository": "me/tool" }]"#), "images"),
      (config(#"["github", "container"]"#, "[\(entry.dropLast()), \"auth\": \"variables\" }]"), "username-variable"),
      (config(#"["github", "container"]"#, "[\(entry.dropLast()), \"token-variable\": \"T\" }]"), "token-variable"),
      (config(#"["github", "container"]"#, "[\(entry.dropLast()), \"auth\": \"password\" }]"), "unknown auth"),
      (config(#"["github", "container"]"#, "[\(entry.dropLast()), \"tags\": [] }]"), "tags"),
      (
        Self.json(#", "channels": { "next": { "destinations": ["github", "container"] } }"#),
        "channels.next cannot have the container destination."
      ),
    ]
    for (json, expected) in cases {
      let message = invalid(json)
      #expect(message.contains(expected), "\(json): \(message)")
    }
  }

  @Test func checksBeforeTheTagAndPublishesAfterTheRelease() throws {
    let repository = try repository()
    defer { repository.remove() }
    let registry = FakeRegistry()
    let capture = Capture()
    _ = try workflow(repository, registry: registry, capture: capture).run(bump: nil, date: "2026/12/15", dryRun: false)
    #expect(registry.digest("latest") != nil)
    #expect(registry.digest("latest") == registry.digest("1.3.0"))
    let lines = capture.lines
    func position(_ prefix: String) throws -> Int { try #require(lines.firstIndex { $0.hasPrefix(prefix) }, "\(prefix)") }
    #expect(try position("Checked the container images for ghcr.io/me/tool, linux/amd64.") < position("Committed "))
    #expect(try position("Created the GitHub Release") < position("Published ghcr.io/me/tool"))
    #expect(try position("Published ghcr.io/me/tool") < position("Released 1.3.0."))
  }

  @Test func undoesTheReleaseCommitWhenARegistryHoldsAnotherImage() throws {
    let repository = try repository()
    defer { repository.remove() }
    let registry = FakeRegistry()
    registry.seed("1.3.0")
    let head = try repository.gitWork("rev-parse", "HEAD")
    let host = FakeHost()
    let message = thrownError {
      _ = try workflow(repository, registry: registry, host: host).run(bump: nil, date: "2026/12/15", dryRun: false)
    }?.message
    #expect(message?.contains("is never replaced. Undid the release commit") == true, "\(message ?? "")")
    #expect(try repository.gitWork("rev-parse", "HEAD") == head)
    #expect(try !repository.git.localTagExists("1.3.0"))
    #expect(host.releases.isEmpty)
    #expect(registry.writes.isEmpty)
  }

  @Test func keepsTheReleaseWhenARegistryFails() throws {
    let repository = try repository()
    defer { repository.remove() }
    let registry = FakeRegistry()
    registry.onUpload = { $0.seed("1.3.0") }
    let host = FakeHost()
    let capture = Capture()
    let message = thrownError {
      _ = try workflow(repository, registry: registry, host: host, capture: capture).run(bump: nil, date: "2026/12/15", dryRun: false)
    }?.message
    #expect(message?.hasPrefix("Released 1.3.0, but container publication failed for 1 of 1 registries;") == true, "\(message ?? "")")
    #expect(message?.hasSuffix("Run spr containers 1.3.0 to publish what is missing.") == true)
    #expect(host.releases.map(\.tag) == ["1.3.0"])
    #expect(!capture.lines.contains("Released 1.3.0."))
  }

  @Test func dryRunOnlyReadsTheTags() throws {
    let repository = try repository()
    defer { repository.remove() }
    let registry = FakeRegistry()
    _ = try workflow(repository, registry: registry).run(bump: nil, date: "2026/12/15", dryRun: true)
    #expect(registry.writes.isEmpty)
    registry.seed("1.3.0")
    #expect(thrownError { _ = try workflow(repository, registry: registry).run(bump: nil, date: "2026/12/15", dryRun: true) } != nil)
  }

  @Test func publishesTheImagesOfAReleasedVersionThatTheInventoryLists() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    let broken = FakeRegistry()
    broken.failure = ReleaseError("The registry is down.")
    #expect(
      thrownError { _ = try workflow(repository, registry: broken, host: host).run(bump: nil, date: "2026/12/15", dryRun: false) } != nil)
    // The release stops at the check, so release without the registry, as when it fails only afterwards.
    let down = FakeRegistry()
    down.onUpload = { $0.failure = ReleaseError("The registry is down.") }
    #expect(
      thrownError { _ = try workflow(repository, registry: down, host: host).run(bump: nil, date: "2026/12/15", dryRun: false) } != nil)

    let commit = try #require(try repository.git.remoteTag(remote: "origin", tag: "1.3.0"))
    let image = ImageArchive.saved()
    func fetcher(_ file: Data, commit: String) throws -> FakeFetcher {
      let inventory = AssetInventory(
        name: "remote", version: "1.3.0", commit: commit,
        assets: [ReleaseAsset(name: "image.tar", size: image.count, sha256: SHA256.hex(image))])
      let fetcher = FakeFetcher()
      fetcher.releaseFiles = [
        FetchedFile(name: "image.tar", data: file),
        FetchedFile(name: "remote-1.3.0.assets.json", data: try JSONEncoder().encode(inventory)),
      ]
      return fetcher
    }
    let registry = FakeRegistry()
    let version = Version("1.3.0")!
    for (bad, expected) in [
      (try fetcher(ImageArchive.saved(content: "changed"), commit: commit), "is not the file"),
      (try fetcher(image, commit: String(repeating: "0", count: 40)), "is not for 1.3.0"), (FakeFetcher(), "has no readable"),
    ] {
      let message = thrownError {
        try workflow(repository, registry: registry, fetcher: bad).publishContainers(version: version, dryRun: false)
      }?.message
      #expect(message?.contains(expected) == true, "\(message ?? "")")
    }
    #expect(registry.writes.isEmpty)

    let narrowed = Self.json().replacingOccurrences(of: #""images": ["*.tar"]"#, with: #""images": ["image.tar"]"#)
    try repository.write("spr.json", narrowed)
    let changed = thrownError {
      try workflow(repository, registry: registry, fetcher: try fetcher(image, commit: commit))
        .publishContainers(version: version, dryRun: false)
    }?.message
    #expect(changed?.contains("has other images patterns for ghcr.io/me/tool") == true, "\(changed ?? "")")
    try repository.write("spr.json", Self.json())

    let good = try fetcher(image, commit: commit)
    try workflow(repository, registry: registry, fetcher: good).publishContainers(version: version, dryRun: true)
    #expect(registry.writes.isEmpty)
    try workflow(repository, registry: registry, fetcher: good).publishContainers(version: version, dryRun: false)
    #expect(registry.digest("latest") != nil)
    #expect(
      thrownError {
        try workflow(repository, registry: registry, fetcher: good).publishContainers(version: Version("9.0.0")!, dryRun: false)
      }?
      .message.contains("is not released") == true)
  }

  @Test(arguments: ["registry.example.com", "ghrc.io", "ghcr.io.example.com", "ghcr.io:443", "containers.github.com"])
  func refusesTheGitHubTokenForAnotherRegistry(_ registry: String) throws {
    for auth in ["", #", "auth": "github-token""#] {
      let json = Self.json().replacingOccurrences(of: #""registry": "ghcr.io""#, with: #""registry": "\#(registry)"\#(auth)"#)
      let repository = try repository(json)
      defer { repository.remove() }
      let message = thrownError { _ = try Configuration.load(from: repository.work) }?.message
      #expect(
        message
          == "Invalid spr.json: the github-token auth logs in only to ghcr.io, so use \"auth\": \"variables\" for the registry \(registry) in containers."
      )
    }
    let target = ContainerTarget(registry: registry, repository: "me/tool", images: ["*.tar"])
    #expect(target.credentials(["GH_TOKEN": "secret"]) == nil)
  }

  @Test func acceptsGitHubsRegistryAndVariablesForOthers() throws {
    let variables = #""auth": "variables", "username-variable": "U", "token-variable": "T""#
    for entry in [#""registry": "GHCR.io""#, #""registry": "registry.example.com:5000", \#(variables)"#] {
      let repository = try repository(Self.json().replacingOccurrences(of: #""registry": "ghcr.io""#, with: entry))
      defer { repository.remove() }
      #expect(try Configuration.load(from: repository.work).containers.count == 1)
    }
    let target = ContainerTarget(registry: "GHCR.io", repository: "me/tool", images: ["*.tar"])
    #expect(target.credentials(["GH_TOKEN": "secret"])?.token == "secret")
  }

  /// Runs the built `spr` with a stand-in `gh`, on configurations that fail or release before any registry is read.
  @Test func wiresContainersIntoTheExecutable() throws {
    let prerelease = TestRepository.changelog.replacingOccurrences(of: "1.3.0 (Next)", with: "1.3.0-rc.1 (Next)")
    let repository = try repository(changelog: prerelease)
    defer { repository.remove() }
    let bin = repository.directory.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let gh = bin.appendingPathComponent("gh")
    try #"""
    #!/bin/sh
    dir=$(dirname "$0")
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
    func spr(_ arguments: String...) throws -> CommandResult {
      try ProcessRunner().run("env", ["PATH=\(path)", ExecutableTests.executable.path] + arguments, in: repository.work)
    }

    let usage = try spr("containers", "latest")
    #expect(usage.status == 64)
    #expect(usage.error.contains("containers takes one released version, such as 1.2.3."))

    let preview = try spr("release", "--dry-run")
    #expect(preview.status == 0, "\(preview.error)")
    #expect(preview.output.contains("1.3.0-rc.1 is a prerelease, so no container image would be published."))

    // A prerelease releases, checks its image, and reads and writes no registry.
    let released = try spr("release")
    #expect(released.status == 0, "\(released.error)")
    #expect(released.output.contains("Checked the container images for ghcr.io/me/tool, linux/amd64."))
    #expect(released.output.contains("1.3.0-rc.1 is a prerelease, so no container image is published."))
  }

  @Test func stopsBeforeTheTagWhenNoAssetIsAnImage() throws {
    let repository = try repository(Self.json().replacingOccurrences(of: #""images": ["*.tar"]"#, with: #""images": ["*.oci"]"#))
    defer { repository.remove() }
    let head = try repository.gitWork("rev-parse", "HEAD")
    let result = try ProcessRunner().run(ExecutableTests.executable.path, ["release"], in: repository.work)
    #expect(result.status == 1)
    #expect(result.error.contains("The images pattern \"*.oci\" of ghcr.io/me/tool matches no asset."), "\(result.error)")
    #expect(try repository.gitWork("rev-parse", "HEAD") == head)
    #expect(try !repository.git.localTagExists("1.3.0"))
  }

  @Test func givesAChannelBuildNoImage() throws {
    let repository = try repository(Self.json(#", "channels": { "next": { "destinations": ["github"] } }"#))
    defer { repository.remove() }
    let registry = FakeRegistry()
    registry.failure = ReleaseError("A channel build reads no registry.")
    let capture = Capture()
    let workflow = try workflow(repository, registry: registry, capture: capture)
    _ = try workflow.run(bump: nil, date: "2026/12/15", dryRun: true, channel: "next")
    #expect(registry.writes.isEmpty)
    #expect(!capture.text.contains("container"))
  }
}
