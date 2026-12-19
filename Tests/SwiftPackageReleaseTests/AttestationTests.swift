import Foundation
import Testing

@testable import SwiftPackageRelease

/// Records the files it is asked to attest, and can fail or change a file, standing in for the workflow's attestation step.
final class FakeAttester: Attester, @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [[String]] = []
  var failure: String?
  var prepareFailure: String?
  /// Runs while attesting, such as to look at the release state or change a file.
  var during: @Sendable ([URL]) throws -> Void = { _ in }

  var attested: [[String]] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  func prepare() throws {
    if let prepareFailure { throw ReleaseError(prepareFailure) }
  }

  func attest(_ files: [URL]) throws {
    lock.lock()
    storage.append(files.map(\.lastPathComponent))
    lock.unlock()
    try during(files)
    if let failure { throw ReleaseError(failure) }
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

  @Test func handsOverTheFilesAndChecksEachAttestation() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = ScriptedRunner()
    let attester = WorkflowAttester(
      directory: directory, repository: "example/widget", runner: runner, root: directory, timeout: 10, interval: 0.01)
    let subjects = Capture()
    answer(in: directory, with: WorkflowAttester.attested, subjects: subjects)
    try attester.attest([URL(fileURLWithPath: "/tmp/a/App.zip"), URL(fileURLWithPath: "/tmp/a/widget-1.3.0.assets.json")])
    #expect(subjects.text == "/tmp/a/App.zip\n/tmp/a/widget-1.3.0.assets.json\n")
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
    let attester = WorkflowAttester(
      directory: directory, repository: "example/widget", signerRepository: "dblock/swift-package-release", runner: runner,
      root: directory, interval: 0.01)
    answer(in: directory, with: WorkflowAttester.attested, subjects: Capture())
    try attester.attest([URL(fileURLWithPath: "/tmp/a/App.zip")])
    #expect(
      runner.calls.map(\.arguments) == [
        ["attestation", "verify", "/tmp/a/App.zip", "--repo", "example/widget", "--signer-repo", "dblock/swift-package-release"]
      ])
  }

  @Test func stopsWhenTheStepFails() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = ScriptedRunner()
    let attester = WorkflowAttester(directory: directory, repository: "example/widget", runner: runner, root: directory, interval: 0.01)
    answer(in: directory, with: WorkflowAttester.failed, subjects: Capture())
    #expect(thrownError { try attester.attest([URL(fileURLWithPath: "/tmp/a/App.zip")]) }?.message == "The attestation step failed.")
    #expect(runner.calls.isEmpty)
  }

  @Test func stopsWhenTheStepNeverAnswers() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let attester = WorkflowAttester(
      directory: directory, repository: "example/widget", runner: ScriptedRunner(), root: directory, timeout: 1, interval: 0.05)
    #expect(
      thrownError { try attester.attest([URL(fileURLWithPath: "/tmp/a/App.zip")]) }?.message
        == "The attestation step did not finish within 1 seconds.")
  }

  @Test func stopsWhenAnAttestationDoesNotVerify() throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = ScriptedRunner()
    runner.status = 1
    let attester = WorkflowAttester(directory: directory, repository: "example/widget", runner: runner, root: directory, interval: 0.01)
    answer(in: directory, with: WorkflowAttester.attested, subjects: Capture())
    #expect(
      thrownError { try attester.attest([URL(fileURLWithPath: "/tmp/a/App.zip")]) }?.message
        == "gh attestation verify /tmp/a/App.zip --repo example/widget failed with status 1: boom")
  }

  @Test func needsAnExistingDirectory() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-attest-missing-\(UUID().uuidString)")
    let attester = WorkflowAttester(directory: directory, repository: "example/widget", runner: ScriptedRunner(), root: directory)
    #expect(thrownError { try attester.prepare() }?.message == "The attestation directory \(directory.path) does not exist.")
  }

  @Test(arguments: [WorkflowAttester.subjects, WorkflowAttester.ready, WorkflowAttester.attested, WorkflowAttester.failed])
  func needsAFreshDirectory(_ name: String) throws {
    let directory = try temporary()
    defer { try? FileManager.default.removeItem(at: directory) }
    FileManager.default.createFile(atPath: directory.appendingPathComponent(name).path, contents: nil)
    let attester = WorkflowAttester(directory: directory, repository: "example/widget", runner: ScriptedRunner(), root: directory)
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
    attester.during = { files in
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
    attester.during = { files in try Data("changed".utf8).write(to: files[0]) }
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
    let attester = WorkflowAttester(directory: directory, repository: "example/widget", runner: gh, root: repository.work, interval: 0.01)
    Thread.detachNewThread {
      let ready = directory.appendingPathComponent(WorkflowAttester.ready).path
      for _ in 0..<3000 where !FileManager.default.fileExists(atPath: ready) { Thread.sleep(forTimeInterval: 0.01) }
      FileManager.default.createFile(atPath: directory.appendingPathComponent(WorkflowAttester.attested).path, contents: nil)
    }
    let host = FakeHost()
    try workflow(repository, attester: attester, host: host).run(bump: nil, date: date, dryRun: false)
    let subjects = try String(contentsOf: directory.appendingPathComponent(WorkflowAttester.subjects), encoding: .utf8)
    #expect(
      subjects.split(separator: "\n").map { String($0.split(separator: "/").last ?? "") } == ["App-1.3.0.zip", "remote-1.3.0.assets.json"])
    #expect(gh.calls.map { Array($0.arguments.prefix(2)) } == [["attestation", "verify"], ["attestation", "verify"]])
    #expect(host.uploads == ["App-1.3.0.zip", "remote-1.3.0.assets.json"])
  }
}
