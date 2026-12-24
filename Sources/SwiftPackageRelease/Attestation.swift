import Foundation

/// A file or a container image that a release publishes, and that an attestation covers.
public struct AttestationSubject: Equatable, Sendable {
  /// What `gh attestation verify` reads to find the attestation, which GitHub looks up by SHA-256.
  public enum Content: Equatable, Sendable {
    case file(URL)
    /// The bytes of the image index. Their SHA-256 is the digest of the image in the registry, which does not have it yet.
    case image(index: Data)
  }

  /// The name of a file, or the `registry/repository` of an image.
  public let name: String
  public let sha256: String
  public let content: Content

  /// A retained asset or inventory, in the directory that holds it.
  public init(asset: ReleaseAsset, in directory: URL) {
    self.name = asset.name
    self.sha256 = asset.sha256
    self.content = .file(directory.appendingPathComponent(asset.name))
  }

  /// A container image, by the digest of its index.
  public init(image name: String, index: Data) {
    self.name = name
    self.sha256 = SHA256.hex(index)
    self.content = .image(index: index)
  }

  /// The subjects in the format of `sha256sum`, which `actions/attest` reads as `subject-checksums`.
  static func checksums(_ subjects: [AttestationSubject]) -> String {
    subjects.map { "\($0.sha256)  \($0.name)\n" }.joined()
  }
}

/// Checks attestations on GitHub, instead of trusting the step that made them.
public struct AttestationVerifier: Sendable {
  /// The repository the attestations belong to, as `owner/name`.
  public let repository: String
  /// The repository of the reusable workflow that signs the attestations, when it is not `repository`.
  public let signerRepository: String?
  public let runner: CommandRunner
  public let root: URL

  public init(repository: String, signerRepository: String? = nil, runner: CommandRunner, root: URL) {
    self.repository = repository
    self.signerRepository = signerRepository
    self.runner = runner
    self.root = root
  }

  /// Throws at the first subject without a valid attestation.
  public func verify(_ subjects: [AttestationSubject]) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-attested-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    for (position, subject) in subjects.enumerated() {
      let file: URL
      switch subject.content {
      case .file(let url): file = url
      case .image(let index):
        // `gh` reads an `oci://` image from its registry, which has none before the push, so it gets the index as a file.
        file = directory.appendingPathComponent("index-\(position).json")
        try index.write(to: file, options: .withoutOverwriting)
      }
      let signer = signerRepository.map { ["--signer-repo", $0] } ?? []
      do {
        try runner.output("gh", ["attestation", "verify", file.path, "--repo", repository] + signer, in: root)
      } catch let error as ReleaseError {
        throw ReleaseError("\(subject.name) has no valid build provenance attestation from \(repository). \(error.message)")
      }
    }
  }
}

/// Attests the files a release attaches and the images it publishes, before anything is tagged or pushed.
public protocol Attester: Sendable {
  /// Checks that attesting can work, before the release changes anything.
  func prepare() throws
  /// Attests the subjects and checks the attestations. Throws when either fails, so that the release stops before the tag.
  func attest(_ subjects: [AttestationSubject]) throws
}

extension Attester {
  public func prepare() throws {}
}

/// Hands the subjects to an attestation step of the workflow through a directory, waits for its outcome, then checks each subject
/// with `gh attestation verify`. GitHub creates attestations only from a workflow step, such as `actions/attest`, so `spr` writes
/// the checksums to `subjects`, creates `ready`, and waits until the step's job creates `attested` or `failed`.
public struct WorkflowAttester: Attester {
  public static let subjects = "subjects"
  public static let ready = "ready"
  public static let attested = "attested"
  public static let failed = "failed"
  /// The most subjects that one `actions/attest` step takes.
  static let limit = 1024

  public let directory: URL
  public let verifier: AttestationVerifier
  public let timeout: TimeInterval
  public let interval: TimeInterval

  public init(
    directory: URL, verifier: AttestationVerifier, timeout: TimeInterval = 30 * 60, interval: TimeInterval = 1
  ) {
    self.directory = directory
    self.verifier = verifier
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

  public func attest(_ subjects: [AttestationSubject]) throws {
    try prepare()
    guard subjects.count <= Self.limit else {
      throw ReleaseError("The release has \(subjects.count) files and images, and GitHub attests at most \(Self.limit) at once.")
    }
    do {
      try Data(AttestationSubject.checksums(subjects).utf8).write(
        to: directory.appendingPathComponent(Self.subjects), options: .withoutOverwriting)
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
    try verifier.verify(subjects)
  }
}
