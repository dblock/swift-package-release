import Foundation

/// Where the login of a `containers` entry comes from.
public enum ContainerAuth: String, CaseIterable, Sendable {
  /// `GITHUB_ACTOR` with `GH_TOKEN` or `GITHUB_TOKEN`, for `ghcr.io` only.
  case githubToken = "github-token"
  /// The environment variables that `username-variable` and `token-variable` name.
  case variables
}

/// An entry of `containers` in `spr.json`: a registry repository and the release assets that are its images.
public struct ContainerTarget: Equatable, Sendable {
  /// The host of the registry, such as `ghcr.io`.
  public var registry: String
  /// The repository in the registry, such as `owner/name`.
  public var repository: String
  /// Globs over asset names. Each file they match is one platform's image.
  public var images: [String]
  public var auth: ContainerAuth
  public var usernameVariable: String?
  public var tokenVariable: String?

  public var name: String { "\(registry)/\(repository)" }

  public init(
    registry: String, repository: String, images: [String], auth: ContainerAuth = .githubToken, usernameVariable: String? = nil,
    tokenVariable: String? = nil
  ) {
    self.registry = registry
    self.repository = repository
    self.images = images
    self.auth = auth
    self.usernameVariable = usernameVariable
    self.tokenVariable = tokenVariable
  }

  /// The GitHub token is only for GitHub's registry, named exactly, without a port.
  var acceptsGitHubToken: Bool { registry.lowercased() == "ghcr.io" }

  func matches(_ asset: String) throws -> Bool {
    let matchers = try images.map { try DownloadEntry.matcher($0) }
    return matchers.contains { $0(asset) }
  }

  /// The names of the assets that are its images. Fails when a pattern matches none.
  func assets(among names: [String]) throws -> [String] {
    var matching: Set<String> = []
    for pattern in images {
      let matched = names.filter(try DownloadEntry.matcher(pattern))
      guard !matched.isEmpty else { throw ReleaseError("The images pattern \"\(pattern)\" of \(name) matches no asset.") }
      matching.formUnion(matched)
    }
    return matching.sorted()
  }

  /// The login to publish with. Fails when a variable that the entry names is not set, because a registry such as Docker Hub lets
  /// anyone read a public repository, and would refuse only the images, after the release is published.
  func login(_ environment: [String: String]) throws -> RegistryCredentials? {
    if auth == .variables {
      let missing = [usernameVariable, tokenVariable].compactMap { $0 }.filter { (environment[$0] ?? "").isEmpty }
      guard missing.isEmpty else {
        throw ReleaseError("Set \(missing.joined(separator: " and ")) to log in to the registry of \(name).")
      }
    }
    return credentials(environment)
  }

  func credentials(_ environment: [String: String]) -> RegistryCredentials? {
    func value(_ name: String?) -> String? { name.flatMap { environment[$0] }.flatMap { $0.isEmpty ? nil : $0 } }
    switch auth {
    case .githubToken:
      // Also for a target that did not come through `spr.json`.
      guard acceptsGitHubToken else { return nil }
      guard let token = value("GH_TOKEN") ?? value("GITHUB_TOKEN") else { return nil }
      return RegistryCredentials(username: value("GITHUB_ACTOR") ?? "x-access-token", token: token)
    case .variables:
      guard let username = value(usernameVariable), let token = value(tokenVariable) else { return nil }
      return RegistryCredentials(username: username, token: token)
    }
  }
}

/// Publishes the images among a release's assets to container registries.
public protocol ContainerPublishing: Sendable {
  /// For a dry run, which has no assets: checks that no registry holds the version yet.
  func preview(_ version: Version) throws
  /// Before the tag: checks that the images can be read, and that publishing them would not replace a version.
  func check(_ version: Version, directory: URL, assets: [String]) throws
  /// The images that `publish` pushes for these assets, by the digest that each has in its registry. Contacts no registry. Empty for
  /// a prerelease, which publishes none.
  func attestationSubjects(_ version: Version, directory: URL, assets: [String]) throws -> [AttestationSubject]
  /// After the GitHub Release: pushes the images and their tags, and reads the tags back.
  func publish(_ version: Version, directory: URL, assets: [String]) throws
}

/// Publishes to each entry of `containers`. A prerelease gets no tag and no image.
public struct ContainerPublisher: ContainerPublishing {
  private let targets: [ContainerTarget]
  private let runner: CommandRunner
  private let registry: @Sendable (ContainerTarget) throws -> ContainerRegistry
  private let report: @Sendable (String) -> Void

  public init(
    targets: [ContainerTarget], runner: CommandRunner = ProcessRunner(),
    environment: [String: String] = ProcessInfo.processInfo.environment, report: @escaping @Sendable (String) -> Void = { _ in }
  ) {
    self.init(
      targets: targets, runner: runner,
      registry: {
        try RegistryClient(registry: $0.registry, repository: $0.repository, credentials: $0.login(environment))
      }, report: report)
  }

  init(
    targets: [ContainerTarget], runner: CommandRunner, registry: @escaping @Sendable (ContainerTarget) throws -> ContainerRegistry,
    report: @escaping @Sendable (String) -> Void
  ) {
    self.targets = targets
    self.runner = runner
    self.registry = registry
    self.report = report
  }

  public func preview(_ version: Version) throws {
    guard !version.isPrerelease else {
      report("\(version) is a prerelease, so no container image would be published.")
      return
    }
    for target in targets {
      let registry = try registry(target)
      _ = try registry.tags()
      if try registry.manifestDigest(version.description) != nil {
        throw ReleaseError("\(target.name) already has the tag \(version), and a published version is never replaced.")
      }
      report("Before the tag, the images for \(target.name) would be checked, and after the release published.")
    }
  }

  public func check(_ version: Version, directory: URL, assets: [String]) throws {
    for target in targets {
      let (images, index) = try read(target, directory: directory, assets: assets)
      if !version.isPrerelease { _ = try plan(version, index: index, in: registry(target), name: target.name) }
      report("Checked the container images for \(target.name), \(images.map(\.platform).sorted().joined(separator: ", ")).")
    }
  }

  public func attestationSubjects(_ version: Version, directory: URL, assets: [String]) throws -> [AttestationSubject] {
    guard !version.isPrerelease else { return [] }
    return try targets.map { target in
      AttestationSubject(image: target.name, index: try read(target, directory: directory, assets: assets).1.data)
    }
  }

  public func publish(_ version: Version, directory: URL, assets: [String]) throws {
    guard !version.isPrerelease else {
      report("\(version) is a prerelease, so no container image is published.")
      return
    }
    var failures: [String] = []
    for target in targets {
      do {
        try publish(version, to: target, directory: directory, assets: assets)
      } catch {
        failures.append("\(target.name): \((error as? ReleaseError)?.message ?? error.localizedDescription)")
      }
    }
    guard failures.isEmpty else {
      throw ReleaseError(
        "container publication failed for \(failures.count) of \(targets.count) registries; read each registry before retrying: \(failures.joined(separator: " "))"
      )
    }
  }

  private func publish(_ version: Version, to target: ContainerTarget, directory: URL, assets: [String]) throws {
    let (images, index) = try read(target, directory: directory, assets: assets)
    let registry = try registry(target)
    _ = try plan(version, index: index, in: registry, name: target.name)
    var uploaded: Set<String> = []
    for blob in images.flatMap(\.blobs) where uploaded.insert(blob.digest).inserted {
      if try !registry.hasBlob(blob.digest) { try registry.putBlob(blob) }
    }
    for manifest in images.map(\.manifest) + [index] where try registry.manifestDigest(manifest.digest) != manifest.digest {
      try registry.putManifest(manifest.digest, manifest)
    }
    // Planned again, since uploads take long, and a newer version may have been published meanwhile.
    let tags = try plan(version, index: index, in: registry, name: target.name)
    for tag in tags where try registry.manifestDigest(tag) != index.digest {
      try registry.putManifest(tag, index)
    }
    for tag in tags where try registry.manifestDigest(tag) != index.digest {
      throw ReleaseError("The tag \(tag) does not hold \(index.digest) after it was written.")
    }
    report("Published \(target.name) as \(tags.joined(separator: ", ")), \(index.digest).")
  }

  /// The tags to give an index: the version, and `major.minor` and `latest` unless a newer version is published.
  private func plan(_ version: Version, index: ContainerBlob, in registry: ContainerRegistry, name: String) throws -> [String] {
    let published = try registry.tags().compactMap { Version($0) }.filter { !$0.isPrerelease }
    if let existing = try registry.manifestDigest(version.description), existing != index.digest {
      throw ReleaseError("\(name):\(version) already holds \(existing), not \(index.digest), and a published version is never replaced.")
    }
    var tags = [version.description]
    if !published.contains(where: { $0.major == version.major && $0.minor == version.minor && $0 > version }) {
      tags.append("\(version.major).\(version.minor)")
    }
    if !published.contains(where: { $0 > version }) { tags.append("latest") }
    return tags
  }

  /// The images of the assets an entry names, and their index.
  private func read(_ target: ContainerTarget, directory: URL, assets: [String]) throws -> ([ContainerImage], ContainerBlob) {
    let reader = ContainerArchiveReader(runner: runner)
    let images = try target.assets(among: assets).map { name in
      try ContainerImage.naming(name) { try reader.read(directory.appendingPathComponent(name)) }
    }
    return (images, try ContainerImage.index(images))
  }
}
