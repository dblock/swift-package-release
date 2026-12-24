import Foundation
import Testing

@testable import SwiftPackageRelease

/// Reads each file that `gh attestation verify` is given, when it is given. It refuses the file with one SHA-256, if any.
final class ReadingRunner: CommandRunner, @unchecked Sendable {
  private(set) var arguments: [[String]] = []
  private(set) var read: [Data?] = []
  private let refused: String?

  init(refusing sha256: String? = nil) { refused = sha256 }

  func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
    self.arguments.append(arguments)
    let data = try? Data(contentsOf: URL(fileURLWithPath: arguments[2]))
    read.append(data)
    return CommandResult(status: refused != nil && data.map(SHA256.hex) == refused ? 1 : 0, output: "", error: "")
  }
}

/// Records the subjects it is asked to attest, and can fail or change a file, standing in for the workflow's attestation step.
final class FakeAttester: Attester, @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [[String]] = []
  private var documents: [Data?] = []
  var kinds: [Attestation] = [.buildProvenance]
  var failure: String?
  var prepareFailure: String?
  /// Runs while attesting, such as to look at the release state or change a file.
  var during: @Sendable ([AttestationSubject]) throws -> Void = { _ in }

  var attested: [[String]] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  /// The bytes of the SBOM of each call.
  var sboms: [Data?] {
    lock.lock()
    defer { lock.unlock() }
    return documents
  }

  func prepare() throws {
    if let prepareFailure { throw ReleaseError(prepareFailure) }
  }

  func attest(_ subjects: [AttestationSubject], sbom: SBOM?) throws {
    lock.lock()
    storage.append(subjects.map(\.name))
    documents.append(sbom.flatMap { try? Data(contentsOf: $0.file) })
    lock.unlock()
    try during(subjects)
    if let failure { throw ReleaseError(failure) }
  }
}

extension AttestationSubject {
  /// The file of a subject that is a file.
  var file: URL? { if case .file(let url) = content { url } else { nil } }

  static func file(_ name: String, sha256: String = String(repeating: "a", count: 64)) -> AttestationSubject {
    AttestationSubject(asset: ReleaseAsset(name: name, size: 1, sha256: sha256), in: URL(fileURLWithPath: "/tmp/a"))
  }
}

@Suite struct WorkflowAttesterTests {
  private func temporary() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("spr-attest-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  /// Plays the workflow: waits for `ready`, reads the subjects, and creates the outcome.
  private func answer(in directory: URL, with outcome: String, subjects: Capture) {
    Thread.detachNewThread {
      let ready = directory.appendingPathComponent(WorkflowAttester.ready).path
      for _ in 0..<500 where !FileManager.default.fileExists(atPath: ready) { Thread.sleep(forTimeInterval: 0.01) }
      if let text = try? String(contentsOf: directory.appendingPathComponent(WorkflowAttester.subjects), encoding: .utf8) {
        subjects.reporter(text)
      }
      FileManager.default.createFile(atPath: directory.appendingPathComponent(outcome).path, contents: nil)
    }
  }

  private func attester(_ directory: URL, runner: CommandRunner = ScriptedRunner(), signer: String? = nil, timeout: TimeInterval = 10)
    -> WorkflowAttester
  {
    WorkflowAttester(
      directory: directory,
      verifier: AttestationVerifier(repository: "example/widget", signerRepository: signer, runner: runner, root: directory),
      timeout: timeout, interval: 0.01)
  }

  @Test func handsOverTheFilesAndChecksEachAttestation() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = ScriptedRunner()
    let attester = attester(directory, runner: runner)
    let subjects = Capture()
    answer(in: directory, with: WorkflowAttester.attested, subjects: subjects)
    let (one, two) = (String(repeating: "1", count: 64), String(repeating: "2", count: 64))
    try attester.attest([.file("App.zip", sha256: one), .file("widget-1.3.0.assets.json", sha256: two)], sbom: nil)
    #expect(subjects.text == "\(one)  App.zip\n\(two)  widget-1.3.0.assets.json\n")
    #expect(
      runner.calls.map(\.arguments) == [
        ["attestation", "verify", "/tmp/a/App.zip", "--repo", "example/widget"],
        ["attestation", "verify", "/tmp/a/widget-1.3.0.assets.json", "--repo", "example/widget"],
      ])
    #expect(runner.calls.allSatisfy { $0.executable == "gh" })
  }

  @Test func checksTheSignerRepository() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = ScriptedRunner()
    let attester = attester(directory, runner: runner, signer: "dblock/swift-package-release")
    answer(in: directory, with: WorkflowAttester.attested, subjects: Capture())
    try attester.attest([.file("App.zip")], sbom: nil)
    #expect(
      runner.calls.map(\.arguments) == [
        ["attestation", "verify", "/tmp/a/App.zip", "--repo", "example/widget", "--signer-repo", "dblock/swift-package-release"]
      ])
  }

  @Test func stopsWhenTheStepFails() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = ScriptedRunner()
    let attester = attester(directory, runner: runner)
    answer(in: directory, with: WorkflowAttester.failed, subjects: Capture())
    #expect(thrownError { try attester.attest([.file("App.zip")], sbom: nil) }?.message == "The attestation step failed.")
    #expect(runner.calls.isEmpty)
  }

  @Test func stopsWhenTheStepNeverAnswers() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let attester = attester(directory, timeout: 1)
    #expect(
      thrownError { try attester.attest([.file("App.zip")], sbom: nil) }?.message
        == "The attestation step did not finish within 1 seconds.")
  }

  @Test func stopsWhenAnAttestationDoesNotVerify() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = ScriptedRunner()
    runner.status = 1
    let attester = attester(directory, runner: runner)
    answer(in: directory, with: WorkflowAttester.attested, subjects: Capture())
    #expect(
      thrownError { try attester.attest([.file("App.zip")], sbom: nil) }?.message
        == "App.zip has no valid build provenance attestation from example/widget. gh attestation verify /tmp/a/App.zip --repo example/widget failed with status 1: boom"
    )
  }

  /// `gh` gets the index of an image as a file, since no registry has the image yet, and the file is gone afterwards.
  @Test func checksAnImageByTheBytesOfItsIndex() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let index = Data("an index".utf8)
    let runner = ReadingRunner()
    let subjects = Capture()
    answer(in: directory, with: WorkflowAttester.attested, subjects: subjects)
    try attester(directory, runner: runner, signer: "o/n").attest(
      [
        .file("App.zip"), AttestationSubject(image: "ghcr.io/me/tool", index: index),
      ], sbom: nil)
    #expect(subjects.text.split(separator: "\n").last.map(String.init) == "\(SHA256.hex(index))  ghcr.io/me/tool")
    #expect(runner.read.last == index)
    let call = try #require(runner.arguments.last)
    #expect(Array(call.dropFirst(3)) == ["--repo", "example/widget", "--signer-repo", "o/n"])
    #expect(!FileManager.default.fileExists(atPath: call[2]))
  }

  @Test func namesAnImageWithoutAnAttestation() throws {
    let runner = ScriptedRunner()
    runner.status = 1
    let verifier = AttestationVerifier(repository: "example/widget", runner: runner, root: FileManager.default.temporaryDirectory)
    let message = thrownError { try verifier.verify([AttestationSubject(image: "ghcr.io/me/tool", index: Data())]) }?.message
    #expect(message?.hasPrefix("ghcr.io/me/tool has no valid build provenance attestation from example/widget. ") == true)
  }

  @Test func stopsWithMoreSubjectsThanAStepTakes() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let subjects = (0...1024).map { AttestationSubject.file("\($0).zip") }
    #expect(
      thrownError { try attester(directory).attest(subjects, sbom: nil) }?.message
        == "The release has 1025 files and images, and GitHub attests at most 1024 at once.")
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
  }

  @Test func needsAnExistingDirectory() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-attest-missing-\(UUID().uuidString)")
    let attester = attester(directory)
    #expect(thrownError { try attester.prepare() }?.message == "The attestation directory \(directory.path) does not exist.")
  }

  @Test(arguments: [
    WorkflowAttester.subjects, WorkflowAttester.kinds, WorkflowAttester.sbom, WorkflowAttester.ready, WorkflowAttester.attested,
    WorkflowAttester.failed,
  ])
  func needsAFreshDirectory(_ name: String) throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    FileManager.default.createFile(atPath: directory.appendingPathComponent(name).path, contents: nil)
    let attester = attester(directory)
    #expect(
      thrownError { try attester.prepare() }?.message
        == "The attestation directory \(directory.path) already has \(name). Use an empty directory for each release.")
  }
}

@Suite struct AttestedReleaseTests {
  let date = "2026/12/15"

  private func repository(configuration: String = ReleaseAssetsTests.configuration) throws -> TestRepository {
    try TestRepository(files: [".gitignore": ".build/\n"], configuration: configuration)
  }

  private func workflow(_ repository: TestRepository, attester: Attester, host: FakeHost = FakeHost(), capture: Capture = Capture())
    throws -> ReleaseWorkflow
  {
    ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: host,
      attester: attester, report: capture.reporter)
  }

  @Test func attestsTheAssetsAndTheInventoryBeforeTheTag() throws {
    let repository = try repository()
    defer { repository.remove() }
    let attester = FakeAttester()
    let state = Capture()
    let work = repository.work
    attester.during = { subjects in
      let files = subjects.compactMap(\.file)
      // Nothing is tagged or pushed yet, and the files are the retained copies.
      let tags = try ProcessRunner().output("git", ["tag", "--list", "1.3.0"], in: work)
      state.reporter("tags=\(tags)")
      state.reporter("exists=\(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })")
      state.reporter("retained=\(files.allSatisfy { $0.path.contains("spr-assets-") })")
    }
    let host = FakeHost()
    let capture = Capture()
    try workflow(repository, attester: attester, host: host, capture: capture).run(bump: nil, date: date, dryRun: false)
    #expect(attester.attested == [["App-1.3.0.zip", "remote-1.3.0.assets.json"]])
    #expect(state.lines == ["tags=", "exists=true", "retained=true"])
    #expect(host.uploads == ["App-1.3.0.zip", "remote-1.3.0.assets.json"])
    #expect(capture.text.contains("Attested App-1.3.0.zip, remote-1.3.0.assets.json, and checked the attestations."))
    let lines = capture.lines
    let attested = try #require(lines.firstIndex { $0.hasPrefix("Attested ") })
    let tagged = try #require(lines.firstIndex { $0.hasPrefix("Committed ") })
    #expect(attested < tagged)
  }

  @Test func publishesNothingWhenAttestingFails() throws {
    let repository = try repository()
    defer { repository.remove() }
    let attester = FakeAttester()
    attester.failure = "The attestation step failed."
    let host = FakeHost()
    let head = try repository.git.head()
    let error = thrownError { try workflow(repository, attester: attester, host: host).run(bump: nil, date: date, dryRun: false) }
    #expect(error?.message == "The attestation step failed. Undid the release commit, which was not pushed.")
    #expect(try repository.git.head() == head)
    #expect(try !repository.git.localTagExists("1.3.0"))
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") == nil)
    #expect(try repository.gitRemote("rev-parse", "master") == head)
    #expect(host.releases.isEmpty)
    #expect(host.uploads.isEmpty)
  }

  @Test func detectsAFileThatChangedWhileAttesting() throws {
    let repository = try repository()
    defer { repository.remove() }
    let attester = FakeAttester()
    attester.during = { subjects in try Data("changed".utf8).write(to: #require(subjects[0].file)) }
    let error = thrownError { try workflow(repository, attester: attester).run(bump: nil, date: date, dryRun: false) }
    #expect(
      error?.message == "The retained asset App-1.3.0.zip changed after it was retained. Undid the release commit, which was not pushed.")
    #expect(try !repository.git.localTagExists("1.3.0"))
  }

  @Test func needsAssets() throws {
    let repository = try TestRepository()
    defer { repository.remove() }
    let attester = FakeAttester()
    let error = thrownError { try workflow(repository, attester: attester).run(bump: nil, date: date, dryRun: false) }
    #expect(
      error?.message
        == "Attestations cover release assets, and spr.json has none. Swift Package Manager resolves the release from its tag, so there is no package archive to attest."
    )
    #expect(attester.attested.isEmpty)
    #expect(try repository.read("CHANGELOG.md") == TestRepository.changelog)
  }

  @Test func checksTheAttesterBeforeAnyChange() throws {
    let repository = try repository()
    defer { repository.remove() }
    let attester = FakeAttester()
    attester.prepareFailure = "Not ready."
    let error = thrownError { try workflow(repository, attester: attester).run(bump: nil, date: date, dryRun: false) }
    #expect(error?.message == "Not ready.")
    #expect(try repository.read("CHANGELOG.md") == TestRepository.changelog)
    #expect(!FileManager.default.fileExists(atPath: repository.work.appendingPathComponent(".build").path))
  }

  @Test func aDryRunSaysItWouldAttest() throws {
    let repository = try repository()
    defer { repository.remove() }
    let attester = FakeAttester()
    let capture = Capture()
    try workflow(repository, attester: attester, capture: capture).run(bump: nil, date: date, dryRun: true)
    #expect(capture.text.contains("Before the tag, the assets and their inventory would be attested, and the attestations checked."))
    #expect(attester.attested.isEmpty)
  }

  @Test func releasesThroughTheWorkflowHandoff() throws {
    let repository = try repository()
    defer { repository.remove() }
    let directory = repository.directory.appendingPathComponent("handoff")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let gh = ScriptedRunner()
    let attester = WorkflowAttester(
      directory: directory, verifier: AttestationVerifier(repository: "example/widget", runner: gh, root: repository.work), interval: 0.01)
    Thread.detachNewThread {
      let ready = directory.appendingPathComponent(WorkflowAttester.ready).path
      for _ in 0..<3000 where !FileManager.default.fileExists(atPath: ready) { Thread.sleep(forTimeInterval: 0.01) }
      FileManager.default.createFile(atPath: directory.appendingPathComponent(WorkflowAttester.attested).path, contents: nil)
    }
    let host = FakeHost()
    try workflow(repository, attester: attester, host: host).run(bump: nil, date: date, dryRun: false)
    let subjects = try String(contentsOf: directory.appendingPathComponent(WorkflowAttester.subjects), encoding: .utf8)
    #expect(
      subjects.split(separator: "\n").map { String($0.split(separator: " ").last ?? "") } == ["App-1.3.0.zip", "remote-1.3.0.assets.json"])
    #expect(gh.calls.map { Array($0.arguments.prefix(2)) } == [["attestation", "verify"], ["attestation", "verify"]])
    #expect(host.uploads == ["App-1.3.0.zip", "remote-1.3.0.assets.json"])
  }
}
