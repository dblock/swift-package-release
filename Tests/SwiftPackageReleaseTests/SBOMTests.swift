import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct SBOMTests {
  static let spdx = #"{ "spdxVersion": "SPDX-2.3", "SPDXID": "SPDXRef-DOCUMENT", "name": "widget" }"#
  static let cycloneDX =
    #"{ "bomFormat": "CycloneDX", "specVersion": "1.6", "serialNumber": "urn:uuid:3e671687-395b-41f5-a30f-a58921a69b79" }"#

  private func temporary() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("spr-sbom-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func predicateType(_ text: String) throws -> String {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("a.json")
    try text.write(to: file, atomically: true, encoding: .utf8)
    return try SBOM(contentsOf: file).predicateType
  }

  // MARK: Documents

  @Test func readsTheTypeOfADocument() throws {
    #expect(try predicateType(Self.spdx) == "https://spdx.dev/Document/v2.3")
    #expect(try predicateType(Self.spdx.replacingOccurrences(of: "2.3", with: "2.2")) == "https://spdx.dev/Document/v2.2")
    #expect(try predicateType(Self.cycloneDX) == "https://cyclonedx.org/bom")
  }

  @Test(arguments: [
    "", "{}", "[]", "SPDXVersion: SPDX-2.3", #"{ "spdxVersion": "SPDX-2.3" }"#, #"{ "spdxVersion": "SPDX-3.0", "SPDXID": "a" }"#,
    #"{ "spdxVersion": "SPDX-2.", "SPDXID": "a" }"#, #"{ "spdxVersion": "SPDX-2.3 x", "SPDXID": "a" }"#,
    #"{ "spdxVersion": 2, "SPDXID": "a" }"#, #"{ "bomFormat": "CycloneDX", "specVersion": "1.6" }"#,
    #"{ "bomFormat": "CycloneDX", "serialNumber": "urn:uuid:1" }"#,
    #"{ "bomFormat": "CycloneDX", "specVersion": "1.6", "serialNumber": "" }"#,
    #"{ "bomFormat": "Other", "specVersion": "1.6", "serialNumber": "a" }"#,
  ])
  func refusesAnotherDocument(_ text: String) {
    #expect(
      thrownError { _ = try predicateType(text) }?.message
        == "The SBOM a.json is not SPDX 2 JSON, or CycloneDX JSON with a serialNumber and a specVersion.")
  }

  @Test func takesADocumentOfUpToSixteenMebibytes() throws {
    let padding = String(repeating: " ", count: SBOM.limit - Self.spdx.utf8.count)
    #expect(try predicateType(Self.spdx + padding) == "https://spdx.dev/Document/v2.3")
    #expect(
      thrownError { _ = try predicateType(Self.spdx + padding + " ") }?.message
        == "The SBOM a.json is larger than 16 MiB, the most that GitHub attests.")
  }

  @Test func refusesWhatIsNotAFile() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    for file in [directory, directory.appendingPathComponent("missing.json")] {
      #expect(
        thrownError { _ = try SBOM(contentsOf: file) }?.message == "The SBOM \(file.lastPathComponent) is not a regular file.")
    }
  }

  // MARK: Configuration

  static func json(_ sbom: String? = ".build/a.spdx.json", assets: String = ".build/*.zip", extra: String = "") -> String {
    let key = sbom.map { #""sbom": "\#($0)", "# } ?? ""
    return """
      { \(key)"assets": ["\(assets)"], "artifact-check-command": ["true"],\(extra)
        "package-command": ["sh", "-c", "mkdir -p .build && echo zip > .build/a.zip && cp $(git rev-parse --git-common-dir)/../../sbom.json .build/a.spdx.json"] }
      """
  }

  private func decode(_ json: String) throws -> Configuration {
    try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
  }

  @Test func readsThePathOfTheSBOM() throws {
    #expect(try decode(Self.json()).sbom == .path(".build/a.spdx.json"))
    #expect(try decode(Self.json("./.build/./a.spdx.json")).sbom == .path(".build/a.spdx.json"))
    #expect(try decode(Self.json(nil)).sbom == nil)
  }

  @Test(arguments: ["", "/tmp/a.json", "../a.json", "out/../a.json", "out//a.json", "out/", "out\\\\a.json", ".git/a.json", "."])
  func refusesAPathOutsideThePackage(_ path: String) {
    #expect(
      thrownError { _ = try decode(Self.json(path)) }?.message
        == "Invalid spr.json: sbom must be the path of a file inside the package, such as .build/release.spdx.json.")
  }

  @Test func refusesANameThatGitHubWouldChange() {
    let message = thrownError { _ = try decode(Self.json("out/my sbom.json")) }?.message
    #expect(message?.hasPrefix("Invalid spr.json: sbom has a name that GitHub would change.") == true)
  }

  @Test func needsAssets() {
    #expect(thrownError { _ = try decode(#"{ "sbom": "a.spdx.json" }"#) }?.message == "Invalid spr.json: sbom needs assets.")
  }

  // MARK: Releasing

  private let date = "2026/12/15"

  private func repository(_ configuration: String = SBOMTests.json(), document: String = SBOMTests.spdx) throws -> TestRepository {
    let repository = try TestRepository(files: [".gitignore": ".build/\n"], configuration: configuration)
    try document.write(to: repository.directory.appendingPathComponent("sbom.json"), atomically: true, encoding: .utf8)
    return repository
  }

  private func workflow(
    _ repository: TestRepository, host: FakeHost = FakeHost(), attester: Attester? = nil, hooks: LifecycleHooks = LifecycleHooks(),
    capture: Capture = Capture()
  ) throws -> ReleaseWorkflow {
    ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: host,
      attester: attester, hooks: hooks, report: capture.reporter)
  }

  /// The SBOM is a release asset without an attestation too, once also when a pattern selects it, and the inventory lists it.
  @Test(arguments: [".build/*.zip", ".build/*"])
  func attachesTheSBOMOnce(_ assets: String) throws {
    let repository = try repository(Self.json(assets: assets))
    defer { repository.remove() }
    let host = FakeHost()
    let attester = FakeAttester()
    let inventory = Capture()
    attester.during = { subjects in
      inventory.reporter(try String(contentsOf: #require(subjects.last?.file), encoding: .utf8))
    }
    try workflow(repository, host: host, attester: attester).run(bump: nil, date: date, dryRun: false)
    #expect(host.uploads.sorted() == ["a.spdx.json", "a.zip", "remote-1.3.0.assets.json"])
    #expect(host.assets["1.3.0"]?["a.spdx.json"] == SHA256.hex(Data(Self.spdx.utf8)))
    #expect(attester.attested.map { $0.sorted() } == [["a.spdx.json", "a.zip", "remote-1.3.0.assets.json"]])
    #expect(inventory.text.components(separatedBy: #""a.spdx.json""#).count == 2)
  }

  @Test func attachesTheSBOMWithoutAttestations() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false)
    #expect(host.uploads == ["a.zip", "a.spdx.json", "remote-1.3.0.assets.json"])
  }

  /// An SBOM that cannot be attested stops the release before anything is published, also without the `sbom` kind.
  @Test(arguments: [true, false])
  func stopsBeforeAnythingIsPublishedWithoutAValidSBOM(_ dryRun: Bool) throws {
    let missing = Self.json("missing.spdx.json")
    let linked = Self.json("linked.json").replacingOccurrences(of: "mkdir -p .build", with: "mkdir -p .build && ln -s spr.json linked.json")
    let inside = Self.json("linked/a.spdx.json").replacingOccurrences(of: "mkdir -p .build", with: "mkdir -p .build && ln -s .build linked")
    for (configuration, document, expected) in [
      (Self.json(), "{}", "The SBOM a.spdx.json is not SPDX 2 JSON"),
      (Self.json(), Self.spdx + String(repeating: " ", count: SBOM.limit), "The SBOM a.spdx.json is larger than 16 MiB"),
      (missing, Self.spdx, "The SBOM missing.spdx.json does not exist."),
      (linked, Self.spdx, "The SBOM linked.json is a symbolic link"),
      (inside, Self.spdx, "The SBOM linked/a.spdx.json is a symbolic link, or in one."),
    ] {
      let repository = try repository(configuration, document: document)
      defer { repository.remove() }
      try repository.write(".gitignore", ".build/\nlinked*\n")
      try repository.commit("Ignore links")
      let host = FakeHost()
      let head = try repository.git.head()
      let error = thrownError { try workflow(repository, host: host).run(bump: nil, date: date, dryRun: dryRun) }
      #expect(error?.message.hasPrefix(expected) == true, "\(error?.message ?? "No error.")")
      #expect(try repository.git.head() == head)
      #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") == nil)
      #expect(host.releases.isEmpty)
    }
  }

  /// Releases through the handoff, and answers with the outcome. Returns the handoff files and the calls of `gh`.
  private func handOver(
    _ kinds: [Attestation], in repository: TestRepository, host: FakeHost, refuse: String? = nil
  ) throws -> (files: [String: String], calls: [[String]], error: ReleaseError?) {
    struct Refusing: CommandRunner {
      let gh: ScriptedRunner
      let refuse: String?
      func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
        _ = try gh.run(executable, arguments, in: directory)
        return CommandResult(status: refuse.map(arguments.contains) == true ? 1 : 0, output: "", error: "none")
      }
    }
    let directory = repository.directory.appendingPathComponent("handoff-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let gh = ScriptedRunner()
    let attester = WorkflowAttester(
      directory: directory,
      verifier: AttestationVerifier(
        repository: "example/widget", signerRepository: "o/n", kinds: kinds, runner: Refusing(gh: gh, refuse: refuse),
        root: repository.work), interval: 0.01)
    let signed = directory.appendingPathComponent("signed")
    Thread.detachNewThread {
      func file(_ name: String) -> URL { directory.appendingPathComponent(name) }
      for _ in 0..<3000 where !FileManager.default.fileExists(atPath: file("ready").path) { Thread.sleep(forTimeInterval: 0.01) }
      // The step reads the SBOM at the path in the handoff.
      if let path = try? String(contentsOf: file("sbom"), encoding: .utf8) {
        try? FileManager.default.copyItem(atPath: String(path.dropLast()), toPath: signed.path)
      }
      FileManager.default.createFile(atPath: file("attested").path, contents: nil)
    }
    let error = thrownError { try workflow(repository, host: host, attester: attester).run(bump: nil, date: date, dryRun: false) }
    var files: [String: String] = [:]
    for name in ["kinds", "signed"] { files[name] = try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8) }
    return (files, gh.calls.map(\.arguments), error)
  }

  @Test(arguments: [([Attestation.sbom], "sbom\n"), ([.buildProvenance, .sbom], "build-provenance\nsbom\n")], [spdx, cycloneDX])
  func signsTheRetainedSBOM(_ kinds: ([Attestation], String), _ document: String) throws {
    let repository = try repository(document: document)
    defer { repository.remove() }
    let host = FakeHost()
    let (files, calls, error) = try handOver(kinds.0, in: repository, host: host)
    #expect(error == nil)
    #expect(files == ["kinds": kinds.1, "signed": document])
    let type = document == Self.spdx ? "https://spdx.dev/Document/v2.3" : "https://cyclonedx.org/bom"
    let signer = ["--repo", "example/widget", "--signer-repo", "o/n"]
    let checks = kinds.0.map { $0 == .sbom ? signer + ["--predicate-type", type] : signer }
    // Each of the three files, with every kind.
    #expect(calls.map { Array($0.dropFirst(3)) } == checks + checks + checks)
    #expect(host.uploads == ["a.zip", "a.spdx.json", "remote-1.3.0.assets.json"])
  }

  @Test func handsOverNoSBOMForBuildProvenanceAlone() throws {
    let repository = try repository()
    defer { repository.remove() }
    let (files, calls, error) = try handOver([.buildProvenance], in: repository, host: FakeHost())
    #expect(error == nil)
    #expect(files == ["kinds": "build-provenance\n"])
    #expect(calls.count == 3)
    #expect(calls.allSatisfy { !$0.contains("--predicate-type") })
  }

  @Test(arguments: [[Attestation.sbom], [.buildProvenance, .sbom]])
  func publishesNothingWithoutTheSBOMAttestation(_ kinds: [Attestation]) throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    let head = try repository.git.head()
    let (_, _, error) = try handOver(kinds, in: repository, host: host, refuse: "https://spdx.dev/Document/v2.3")
    #expect(error?.message.hasPrefix("a.zip has no valid SBOM attestation from example/widget. ") == true, "\(error?.message ?? "")")
    #expect(try repository.git.head() == head)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") == nil)
    #expect(host.releases.isEmpty)
  }

  @Test func needsAnSBOMToAttest() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = ScriptedRunner()
    let verifier = AttestationVerifier(repository: "o/n", kinds: [.sbom], runner: runner, root: directory)
    let attester = WorkflowAttester(directory: directory, verifier: verifier)
    #expect(thrownError { try attester.attest([.file("a.zip")], sbom: nil) }?.message == "The release has no SBOM to attest.")
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    #expect(
      thrownError { try verifier.verify([.file("a.zip")]) }?.message == "There is no SBOM to check the attestations with.")
    #expect(runner.calls.isEmpty)
  }

  /// Without the key, the kind stops the release before anything changes, and before the attester starts.
  @Test func needsTheKeyForTheKind() throws {
    let repository = try repository(Self.json(nil))
    defer { repository.remove() }
    let attester = FakeAttester()
    attester.kinds = [.sbom]
    attester.prepareFailure = "Too late."
    let error = thrownError { try workflow(repository, attester: attester).run(bump: nil, date: date, dryRun: false) }
    #expect(
      error?.message == "The sbom attestation needs the sbom key in spr.json, which names or generates the SBOM of the release.")
    #expect(try repository.read("CHANGELOG.md") == TestRepository.changelog)
  }

  /// The document changes with the time of the build, as the one of a real tool does, and with what the checkout holds.
  private static let dated = json().replacingOccurrences(
    of: "cp $(git rev-parse --git-common-dir)/../../sbom.json .build/a.spdx.json",
    with:
      #"printf '{\"spdxVersion\":\"SPDX-2.3\",\"SPDXID\":\"a\",\"name\":\"%s %s\"}' \"$SOURCE_DATE_EPOCH\" \"$(ls | tr '\\n' ' ')\" > .build/a.spdx.json"#
  )

  /// A rerun builds the tagged commit with the time of its source, so it signs and attaches the same bytes, also with later commits.
  @Test func signsTheSameSBOMInARerun() throws {
    let repository = try repository(Self.dated)
    defer { repository.remove() }
    let host = FakeHost()
    host.failToCreate = true
    let attester = FakeAttester()
    attester.kinds = [.sbom]
    let workflow = try workflow(repository, host: host, attester: attester)
    #expect(thrownError { try workflow.run(bump: nil, date: date, dryRun: false) } != nil)
    host.failToCreate = false
    try repository.write("later.txt", "later")
    try ProcessRunner().output("git", ["add", "later.txt"], in: repository.work)
    try ProcessRunner().output(
      "git", ["commit", "--quiet", "--message", "Later"], in: repository.work, environment: ["GIT_COMMITTER_DATE": "2030-01-01T00:00:00Z"])
    try repository.gitWork("push", "--quiet", "origin", "master")
    let version = try #require(Version("1.3.0"))
    try workflow.run(bump: .exact(version), date: date, dryRun: false)
    #expect(attester.sboms.count == 2)
    let first = try #require(attester.sboms.compactMap { $0 }.first)
    #expect(attester.sboms.last == first)
    #expect(host.assets["1.3.0"]?["a.spdx.json"] == SHA256.hex(first))
    #expect(!String(decoding: first, as: UTF8.self).contains("later.txt"))
  }

  /// GitHub keeps the SBOM that a release already has.
  @Test func neverReplacesAnotherSBOM() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    try workflow(repository, host: host).run(bump: nil, date: date, dryRun: false)
    host.assets["1.3.0"]?["a.spdx.json"] = "0"
    host.assets["1.3.0"]?["remote-1.3.0.assets.json"] = nil
    let version = try #require(Version("1.3.0"))
    let message = thrownError { try workflow(repository, host: host).run(bump: .exact(version), date: date, dryRun: false) }?.message
    #expect(message?.contains("The asset a.spdx.json differs.") == true, "\(message ?? "")")
    #expect(host.assets["1.3.0"]?["a.spdx.json"] == "0")
  }

  @Test func attestsTheSBOMOfAChannelBuild() throws {
    let repository = try repository(Self.json(extra: #" "channels": { "next": {} },"#))
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let host = FakeHost()
    let attester = FakeAttester()
    attester.kinds = [.sbom]
    try workflow(repository, host: host, attester: attester).run(bump: nil, date: date, dryRun: false, channel: "next")
    #expect(attester.sboms == [Data(Self.spdx.utf8)])
    #expect(host.uploads == ["a.zip", "a.spdx.json", "example-1.3.0-next.1.assets.json"])
  }

  /// A hook that builds the SBOM gets the time that the package command gets, also in a rerun with later commits.
  @Test func givesHooksTheTimeOfTheSourceCommit() throws {
    let repository = try repository(Self.dated)
    defer { repository.remove() }
    let expected = try repository.gitWork("log", "-1", "--format=%ct")
    let dates = Capture()
    var hooks = LifecycleHooks()
    for step in [ReleaseStep.prepare, .validate, .commit, .build] {
      hooks = hooks.before(step) { dates.reporter("\(step) \($0.sourceDateEpoch ?? "none")") }
      hooks = hooks.after(step) { dates.reporter("\(step) \($0.sourceDateEpoch ?? "none")") }
    }
    hooks = hooks.before(.push) { dates.reporter("push \($0.sourceDateEpoch ?? "none")") }
    let host = FakeHost()
    host.failToCreate = true
    let workflow = try workflow(repository, host: host, hooks: hooks)
    #expect(thrownError { try workflow.run(bump: nil, date: date, dryRun: false) } != nil)
    let steps = ["prepare", "validate", "commit", "build"].flatMap { ["\($0) \(expected)", "\($0) \(expected)"] }
    #expect(dates.lines == steps + ["push none"])
    host.failToCreate = false
    try repository.gitWork("commit", "--quiet", "--allow-empty", "--message", "Later")
    try repository.gitWork("push", "--quiet", "origin", "master")
    let version = try #require(Version("1.3.0"))
    try workflow.run(bump: .exact(version), date: date, dryRun: false)
    #expect(Array(dates.lines.dropFirst(steps.count + 1)) == ["build \(expected)", "build \(expected)"])
  }
}
