import Foundation

/// Attests the files a release attaches, after they are built and checked and before anything is tagged or pushed.
public protocol Attester: Sendable {
  /// Checks that attesting can work, before the release changes anything.
  func prepare() throws
  /// Attests the files and checks the attestations. Throws when either fails, so that the release stops before the tag.
  func attest(_ files: [URL]) throws
}

extension Attester {
  public func prepare() throws {}
}

/// Hands the files to an attestation step of the workflow through a directory, waits for its outcome, then checks each file with
/// `gh attestation verify`. GitHub creates attestations only from a workflow step, such as `actions/attest-build-provenance`, so
/// `spr` writes the paths to `subjects`, creates `ready`, and waits until the step's job creates `attested` or `failed`.
public struct WorkflowAttester: Attester {
  public static let subjects = "subjects"
  public static let ready = "ready"
  public static let attested = "attested"
  public static let failed = "failed"

  public let directory: URL
  /// The repository the attestations belong to, as `owner/name`.
  public let repository: String
  /// The repository of the reusable workflow that signs the attestations, when it is not `repository`.
  public let signerRepository: String?
  public let runner: CommandRunner
  public let root: URL
  public let timeout: TimeInterval
  public let interval: TimeInterval

  public init(
    directory: URL, repository: String, signerRepository: String? = nil, runner: CommandRunner, root: URL,
    timeout: TimeInterval = 30 * 60, interval: TimeInterval = 1
  ) {
    self.directory = directory
    self.repository = repository
    self.signerRepository = signerRepository
    self.runner = runner
    self.root = root
    self.timeout = timeout
    self.interval = interval
  }

  public func prepare() throws {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
      throw ReleaseError("The attestation directory \(directory.path) does not exist.")
    }
    for name in [Self.subjects, Self.ready, Self.attested, Self.failed] {
      guard !FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) else {
        throw ReleaseError("The attestation directory \(directory.path) already has \(name). Use an empty directory for each release.")
      }
    }
  }

  public func attest(_ files: [URL]) throws {
    try prepare()
    let text = files.map { $0.path + "\n" }.joined()
    do {
      try Data(text.utf8).write(to: directory.appendingPathComponent(Self.subjects), options: .withoutOverwriting)
      // Created after the list is complete, so that the step never reads a partial list.
      try Data().write(to: directory.appendingPathComponent(Self.ready), options: .withoutOverwriting)
    } catch {
      throw ReleaseError("Cannot write to the attestation directory \(directory.path): \(error.localizedDescription)")
    }
    let deadline = Date().addingTimeInterval(timeout)
    while true {
      if FileManager.default.fileExists(atPath: directory.appendingPathComponent(Self.failed).path) {
        throw ReleaseError("The attestation step failed.")
      }
      if FileManager.default.fileExists(atPath: directory.appendingPathComponent(Self.attested).path) { break }
      guard Date() < deadline else {
        throw ReleaseError("The attestation step did not finish within \(Int(timeout)) seconds.")
      }
      Thread.sleep(forTimeInterval: interval)
    }
    // Read back from GitHub, instead of trusting the step, as the uploads of the assets are.
    for file in files {
      let signer = signerRepository.map { ["--signer-repo", $0] } ?? []
      try runner.output("gh", ["attestation", "verify", file.path, "--repo", repository] + signer, in: root)
    }
  }
}
