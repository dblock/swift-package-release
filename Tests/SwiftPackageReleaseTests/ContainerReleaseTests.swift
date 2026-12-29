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
    _ repository: TestRepository, registry: FakeRegistry, host: FakeHost = FakeHost(), fetcher: Fetcher? = nil, attester: Attester? = nil,
    capture: Capture = Capture()
  ) throws -> ReleaseWorkflow {
    let configuration = try Configuration.load(from: repository.work)
    return ReleaseWorkflow(
      root: repository.work, configuration: configuration, runner: ProcessRunner(), host: host, fetcher: fetcher,
      attester: attester,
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

  /// The digest of the index of `ImageArchive.saved()`. It changes only when the bytes that `spr` pushes change, and then the
  /// attestations of released images no longer match what `spr containers` pushes.
  static let digest = "sha256:409f08ff023f5523796a855c2a05e8a7a6ab6bf97bcbd7d9b30fb9fe92e21255"

  @Test func attestsTheImagesByTheirDigestInTheRegistryBeforeTheTag() throws {
    let repository = try repository()
    defer { repository.remove() }
    let registry = FakeRegistry()
    let attester = FakeAttester()
    let digests = Capture()
    let work = repository.work
    attester.during = { subjects in
      #expect(registry.writes.isEmpty)
      let tags = try ProcessRunner().output("git", ["tag", "--list", "1.3.0"], in: work)
      #expect(tags.isEmpty)
      for subject in subjects where subject.file == nil { digests.reporter("sha256:" + subject.sha256) }
    }
    let capture = Capture()
    _ = try workflow(repository, registry: registry, attester: attester, capture: capture).run(
      bump: nil, date: "2026/12/15", dryRun: false)
    #expect(attester.attested == [["image.tar", "remote-1.3.0.assets.json", "ghcr.io/me/tool"]])
    #expect(digests.lines == [Self.digest])
    #expect(registry.digest("1.3.0") == Self.digest)
    #expect(capture.text.contains("Attested image.tar, remote-1.3.0.assets.json, ghcr.io/me/tool, and checked the attestations."))
  }

  @Test func publishesNothingWhenAttestingAnImageFails() throws {
    let repository = try repository()
    defer { repository.remove() }
    let registry = FakeRegistry()
    let host = FakeHost()
    let attester = FakeAttester()
    attester.failure = "The attestation step failed."
    let error = thrownError {
      _ = try workflow(repository, registry: registry, host: host, attester: attester).run(bump: nil, date: "2026/12/15", dryRun: false)
    }
    #expect(error?.message == "The attestation step failed. Undid the release commit, which was not pushed.")
    #expect(registry.writes.isEmpty)
    #expect(host.releases.isEmpty)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") == nil)
  }

  @Test func signsNothingForAnImageThatARegistryRefuses() throws {
    let repository = try repository()
    defer { repository.remove() }
    let registry = FakeRegistry()
    registry.seed("1.3.0")
    let attester = FakeAttester()
    #expect(
      thrownError { _ = try workflow(repository, registry: registry, attester: attester).run(bump: nil, date: "2026/12/15", dryRun: false) }
        != nil)
    #expect(attester.attested.isEmpty)
  }

  @Test func attestsNoImageOfAPrerelease() throws {
    let repository = try repository()
    defer { repository.remove() }
    let attester = FakeAttester()
    _ = try workflow(repository, registry: FakeRegistry(), attester: attester).run(
      bump: .exact(#require(Version("1.3.0-beta.1"))), date: "2026/12/15", dryRun: false)
    #expect(attester.attested == [["image.tar", "remote-1.3.0-beta.1.assets.json"]])
  }

  /// The rerun builds the assets again from the tagged commit, also after the branch advanced, and attests what it publishes.
  @Test func attestsTheImagesAgainWhenARerunFinishesARelease() throws {
    let repository = try repository()
    defer { repository.remove() }
    let registry = FakeRegistry()
    let host = FakeHost()
    host.failToCreate = true
    let attester = FakeAttester()
    let digests = Capture()
    attester.during = { subjects in
      for subject in subjects where subject.file == nil { digests.reporter(subject.sha256) }
    }
    let error = thrownError {
      _ = try workflow(repository, registry: registry, host: host, attester: attester).run(bump: nil, date: "2026/12/15", dryRun: false)
    }
    #expect(error != nil)
    #expect(registry.writes.isEmpty)
    host.failToCreate = false
    try repository.write("later.txt", "later")
    try repository.commit("Add a file")
    _ = try workflow(repository, registry: registry, host: host, attester: attester).run(
      bump: .exact(#require(Version("1.3.0"))), date: "2026/12/15", dryRun: false)
    #expect(attester.attested == Array(repeating: ["image.tar", "remote-1.3.0.assets.json", "ghcr.io/me/tool"], count: 2))
    #expect(Set(digests.lines.map { "sha256:" + $0 }) == [Self.digest])
    #expect(registry.digest("1.3.0") == Self.digest)
  }

  @Test func aDryRunSaysItWouldAttestTheImages() throws {
    let repository = try repository()
    defer { repository.remove() }
    let attester = FakeAttester()
    let capture = Capture()
    _ = try workflow(repository, registry: FakeRegistry(), attester: attester, capture: capture).run(
      bump: nil, date: "2026/12/15", dryRun: true)
    #expect(
      capture.text.contains(
        "Before the tag, the assets, their inventory, and the container images would be attested, and the attestations checked."))
    #expect(attester.attested.isEmpty)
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

  @Test func fetchesTheCommitOfATagOnlyRelease() throws {
    let repository = try repository(
      Self.json(#", "branch-updates": "none""#), changelog: "# Changelog\n\n## 1.3.0 (2026/12/15)\n\n- Thing.\n")
    defer { repository.remove() }
    // A release commit on no branch, which a pull does not bring.
    try repository.gitWork("switch", "--quiet", "--detach")
    try repository.gitWork("commit", "--quiet", "--allow-empty", "-m", "Release 1.3.0\n\nBranch-Updates: none")
    try repository.gitWork("push", "--quiet", "origin", "HEAD:refs/tags/1.3.0")
    let clone = try repository.clone(named: "single")
    try ProcessRunner().output("git", ["tag", "--delete", "1.3.0"], in: clone)
    try ProcessRunner().output("git", ["reflog", "expire", "--expire=now", "--all"], in: clone)
    try ProcessRunner().output("git", ["gc", "--quiet", "--prune=now"], in: clone)
    let configuration = try Configuration.load(from: clone)
    let workflow = ReleaseWorkflow(
      root: clone, configuration: configuration, runner: ProcessRunner(), host: FakeHost(), fetcher: FakeFetcher(),
      containers: ContainerPublisher(
        targets: configuration.containers, runner: ProcessRunner(), registry: { _ in FakeRegistry() }, report: Capture().reporter),
      report: Capture().reporter)

    // It gets past the configuration of the release, to the assets, which there are none of.
    #expect(
      thrownError { try workflow.publishContainers(version: Version("1.3.0")!, dryRun: false) }?.message.contains("has no readable") == true
    )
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

    // With attestations asked for, an image is only pushed when it and the inventory have one.
    let inventoryName = "remote-1.3.0.assets.json"
    let released = try #require(good.releaseFiles.first { $0.name == inventoryName }).data
    func publish(_ fetcher: FakeFetcher, gh: ReadingRunner) throws {
      try workflow(repository, registry: registry, fetcher: fetcher).publishContainers(
        version: version, dryRun: false,
        attestations: AttestationVerifier(repository: "example/widget", runner: gh, root: repository.work))
    }
    let index = try #require(Self.digest.split(separator: ":").last).description
    for (refused, name) in [(SHA256.hex(released), inventoryName), (index, "ghcr.io/me/tool")] {
      let message = thrownError { try publish(good, gh: ReadingRunner(refusing: refused)) }?.message
      #expect(message?.hasPrefix("\(name) has no valid build provenance attestation from example/widget. ") == true, "\(message ?? "")")
    }
    #expect(registry.writes.isEmpty)

    // The bytes of the release are checked, before they are read and when no image matches.
    for text in ["not an inventory", #"{"name":"remote","version":"1.3.0","commit":"\#(commit)","assets":[]}"#] {
      let replaced = FakeFetcher()
      replaced.releaseFiles = [FetchedFile(name: inventoryName, data: Data(text.utf8))]
      let gh = ReadingRunner(refusing: SHA256.hex(Data(text.utf8)))
      #expect(thrownError { try publish(replaced, gh: gh) }?.message.hasPrefix("\(inventoryName) has no valid") == true)
      #expect(gh.read == [Data(text.utf8)])
    }
    #expect(registry.writes.isEmpty)

    let gh = ReadingRunner()
    try publish(good, gh: gh)
    #expect(gh.read.map { $0.map { SHA256.hex($0) } } == [SHA256.hex(released), index])
    #expect(registry.digest("latest") == Self.digest)
    #expect(
      thrownError {
        try workflow(repository, registry: registry, fetcher: good).publishContainers(version: Version("9.0.0")!, dryRun: false)
      }?
      .message.contains("is not released") == true)
  }

  /// With the `sbom` kind, the SBOM of the release, which its inventory must list, gives the type of the attestation of each image.
  @Test func checksTheSBOMAttestationsOfAReleasedVersion() throws {
    let json = Self.json(#", "sbom": ".build/dist/a.spdx.json""#).replacingOccurrences(
      of: "image.tar .build/dist/image.tar",
      with: "image.tar .build/dist/image.tar && cp $(git rev-parse --git-common-dir)/../../sbom.json .build/dist/a.spdx.json")
    let repository = try repository(json)
    defer { repository.remove() }
    let document = Data(SBOMTests.spdx.utf8)
    try document.write(to: repository.directory.appendingPathComponent("sbom.json"))
    let down = FakeRegistry()
    down.onUpload = { $0.failure = ReleaseError("The registry is down.") }
    #expect(thrownError { _ = try workflow(repository, registry: down).run(bump: nil, date: "2026/12/15", dryRun: false) } != nil)

    let commit = try #require(try repository.git.remoteTag(remote: "origin", tag: "1.3.0"))
    let image = ImageArchive.saved()
    func fetcher(_ sbom: Data?, listed: Bool = true) throws -> FakeFetcher {
      var assets = [ReleaseAsset(name: "image.tar", size: image.count, sha256: SHA256.hex(image))]
      if listed { assets.append(ReleaseAsset(name: "a.spdx.json", size: document.count, sha256: SHA256.hex(document))) }
      let inventory = AssetInventory(name: "remote", version: "1.3.0", commit: commit, assets: assets)
      let fetcher = FakeFetcher()
      fetcher.releaseFiles = [
        FetchedFile(name: "image.tar", data: image),
        FetchedFile(name: "remote-1.3.0.assets.json", data: try JSONEncoder().encode(inventory)),
      ]
      if let sbom { fetcher.releaseFiles.append(FetchedFile(name: "a.spdx.json", data: sbom)) }
      return fetcher
    }
    let registry = FakeRegistry()
    let version = try #require(Version("1.3.0"))
    func publish(
      _ fetcher: FakeFetcher, gh: ReadingRunner = ReadingRunner(), kinds: [Attestation] = [.sbom], to registry: FakeRegistry
    ) throws {
      try workflow(repository, registry: registry, fetcher: fetcher).publishContainers(
        version: version, dryRun: false,
        attestations: AttestationVerifier(repository: "example/widget", kinds: kinds, runner: gh, root: repository.work))
    }
    let changed = Data(SBOMTests.cycloneDX.utf8)
    for (bad, expected) in [
      (try fetcher(document, listed: false), "remote-1.3.0.assets.json does not list the SBOM a.spdx.json."),
      (try fetcher(nil), "The release 1.3.0 does not have the SBOM a.spdx.json, which spr.json"),
      (try fetcher(changed), "The SBOM a.spdx.json of the release 1.3.0 is not the file"),
    ] {
      let message = thrownError { try publish(bad, to: registry) }?.message
      #expect(message?.contains(expected) == true, "\(message ?? "")")
    }
    #expect(registry.writes.isEmpty)

    let good = try fetcher(document)
    let inventory = try #require(good.releaseFiles.first { $0.name == "remote-1.3.0.assets.json" }).data
    let refused = thrownError { try publish(good, gh: ReadingRunner(refusing: SHA256.hex(inventory)), to: registry) }?.message
    #expect(refused?.hasPrefix("remote-1.3.0.assets.json has no valid SBOM attestation from example/widget. ") == true, "\(refused ?? "")")
    #expect(registry.writes.isEmpty)

    // The SBOM is the one that the released configuration names, also when the key is renamed or removed later.
    let provenance = ["--repo", "example/widget"]
    let signed = provenance + ["--predicate-type", "https://spdx.dev/Document/v2.3"]
    for later in [json, json.replacingOccurrences(of: "dist/a.spdx.json\"", with: "dist/b.spdx.json\""), Self.json()] {
      try repository.write("spr.json", later)
      let gh = ReadingRunner()
      let registry = FakeRegistry()
      try publish(good, gh: gh, kinds: [.buildProvenance, .sbom], to: registry)
      #expect(gh.arguments.map { Array($0.dropFirst(3)) } == [provenance, signed, provenance, signed])
      let index = try #require(gh.read.compactMap { $0 }.last)
      #expect(gh.read == [inventory, inventory, index, index])
      #expect("sha256:" + SHA256.hex(index) == Self.digest)
      #expect(registry.digest("latest") == Self.digest)
    }
  }

  @Test func needsAnSBOMInTheReleasedConfigurationForItsAttestations() throws {
    let repository = try repository()
    defer { repository.remove() }
    let down = FakeRegistry()
    down.onUpload = { $0.failure = ReleaseError("The registry is down.") }
    #expect(thrownError { _ = try workflow(repository, registry: down).run(bump: nil, date: "2026/12/15", dryRun: false) } != nil)

    // A key added after the release does not give it an SBOM.
    try repository.write("spr.json", Self.json(#", "sbom": ".build/dist/a.spdx.json""#))
    let registry = FakeRegistry()
    let gh = ReadingRunner()
    let version = try #require(Version("1.3.0"))
    let message = thrownError {
      try workflow(repository, registry: registry, fetcher: FakeFetcher()).publishContainers(
        version: version, dryRun: false,
        attestations: AttestationVerifier(repository: "example/widget", kinds: [.sbom], runner: gh, root: repository.work))
    }?.message
    #expect(message == "spr.json at the tag 1.3.0 has no sbom, so 1.3.0 has no SBOM attestation to check.")
    #expect(gh.arguments.isEmpty)
    #expect(registry.writes.isEmpty)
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
    let attester = FakeAttester()
    _ = try self.workflow(repository, registry: registry, attester: attester).run(
      bump: nil, date: "2026/12/15", dryRun: false, channel: "next")
    #expect(attester.attested == [["image.tar", "remote-1.3.0-next.1.assets.json"]])
  }
}
