import Foundation
import SwiftPackageRelease

/// A release host in memory, in place of GitHub.
public final class SimulatedReleaseHost: ReleaseHost, @unchecked Sendable {
  public struct Release: Equatable, Sendable {
    public let tag: String
    public let title: String
    public let notes: String
    public let latest: Bool
    public let prerelease: Bool
  }

  private let lock = NSLock()
  private var releaseStorage: [Release] = []
  private var assetStorage: [String: [ReleaseAsset]] = [:]
  private var failureStorage: String?
  private var proposalStorage: [PullRequestProposal] = []
  private var pullRequestStorage: [HostedPullRequest] = []
  private var pullRequestFailureStorage: String?

  public init() {}

  /// The pull requests that releases opened, oldest first.
  public var pullRequests: [PullRequestProposal] { lock.withLock { proposalStorage } }

  /// When set, opening a pull request fails with this message, to test a release that is published without one.
  public var pullRequestFailure: String? {
    get { lock.withLock { pullRequestFailureStorage } }
    set { lock.withLock { pullRequestFailureStorage = newValue } }
  }

  /// Merges, closes, or reopens the pull requests from a branch. It does not change the repository, so a test merges the commits, and
  /// can give the commit that merged them.
  public func setPullRequests(from branch: String, to state: HostedPullRequest.State, mergeCommit: String? = nil) {
    lock.withLock {
      for index in proposalStorage.indices where proposalStorage[index].branch == branch {
        let current = pullRequestStorage[index]
        pullRequestStorage[index] = HostedPullRequest(
          url: current.url, base: current.base, state: state, mergeCommit: mergeCommit)
      }
    }
  }

  public func pullRequests(from branch: String) throws -> [HostedPullRequest] {
    lock.withLock { zip(proposalStorage, pullRequestStorage).filter { $0.0.branch == branch }.map(\.1).reversed() }
  }

  public func createPullRequest(_ proposal: PullRequestProposal) throws -> HostedPullRequest {
    try lock.withLock {
      if let pullRequestFailureStorage { throw ReleaseError(pullRequestFailureStorage) }
      proposalStorage.append(proposal)
      let opened = HostedPullRequest(
        url: "https://github.com/example/package/pull/\(proposalStorage.count)", base: proposal.base, state: .open)
      pullRequestStorage.append(opened)
      return opened
    }
  }

  /// The releases, oldest first.
  public var releases: [Release] { lock.withLock { releaseStorage } }

  /// When set, creating a release and attaching assets fail with this message, to test a release that stops after the push.
  public var failure: String? {
    get { lock.withLock { failureStorage } }
    set { lock.withLock { failureStorage = newValue } }
  }

  /// The assets attached to the release of a tag.
  public func assets(tag: String) -> [ReleaseAsset] { lock.withLock { assetStorage[tag] ?? [] } }

  public func createRelease(tag: String, title: String, notes: String, latest: Bool, prerelease: Bool) throws {
    try lock.withLock {
      if let failureStorage { throw ReleaseError(failureStorage) }
      releaseStorage.append(Release(tag: tag, title: title, notes: notes, latest: latest, prerelease: prerelease))
    }
  }

  public func releaseExists(tag: String) throws -> Bool { releases.contains { $0.tag == tag } }

  public func releaseFlags(tag: String) throws -> ReleaseFlags? {
    let releases = releases
    guard let release = releases.last(where: { $0.tag == tag }) else { return nil }
    let latest = releases.last { $0.latest && !$0.prerelease }
    return ReleaseFlags(latest: latest?.tag == tag, prerelease: release.prerelease)
  }

  public func latestReleaseTag() throws -> String? { releases.last { $0.latest && !$0.prerelease }?.tag }

  public func updateRelease(tag: String, latest: Bool, prerelease: Bool) throws {
    try lock.withLock {
      if let failureStorage { throw ReleaseError(failureStorage) }
      releaseStorage = releaseStorage.map { release in
        let changed = release.tag == tag
        return Release(
          tag: release.tag, title: release.title, notes: release.notes,
          latest: changed ? latest : release.latest && !latest, prerelease: changed ? prerelease : release.prerelease)
      }
    }
  }

  public func attachAssets(tag: String, assets: [ReleaseAsset], from directory: URL) throws -> [String] {
    try lock.withLock {
      if let failureStorage { throw ReleaseError(failureStorage) }
      var uploaded: [String] = []
      for asset in assets {
        if let existing = assetStorage[tag]?.first(where: { $0.name == asset.name }) {
          guard existing == asset else { throw ReleaseError("The asset \(asset.name) differs from the one that is attached.") }
          continue
        }
        assetStorage[tag, default: []].append(asset)
        uploaded.append(asset.name)
      }
      return uploaded
    }
  }

  public func assetNames(tag: String) throws -> [String] { assets(tag: tag).map(\.name) }

  public func publishedReleases() throws -> [HostedRelease] {
    releases.map { HostedRelease(tag: $0.tag, prerelease: $0.prerelease) }
  }

  public func deleteRelease(tag: String) throws {
    lock.withLock {
      releaseStorage.removeAll { $0.tag == tag }
      assetStorage[tag] = nil
    }
  }
}

/// A package index that already lists the package, and records what was asked to be listed.
public final class SimulatedPackageIndex: PackageIndex, @unchecked Sendable {
  private let lock = NSLock()
  private var statusStorage = PackageIndexStatus.indexed
  private var submissionStorage: [PackageRepository] = []

  public init() {}

  /// What the index says about the package, `indexed` by default.
  public var status: PackageIndexStatus {
    get { lock.withLock { statusStorage } }
    set { lock.withLock { statusStorage = newValue } }
  }

  public var submissions: [PackageRepository] { lock.withLock { submissionStorage } }

  public func status(of repository: PackageRepository) throws -> PackageIndexStatus { status }

  public func shows(tag: String, of repository: PackageRepository) throws -> Bool { true }

  public func submit(_ repository: PackageRepository) throws -> PackageSubmission {
    lock.withLock { submissionStorage.append(repository) }
    return PackageSubmission(url: "https://github.com/SwiftPackageIndex/PackageList/issues/1", acknowledged: true)
  }
}

/// Records the versions whose container images a release would publish, without reading images or reaching a registry.
public final class SimulatedContainers: ContainerPublishing, @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [Version] = []

  public init() {}

  public var published: [Version] { lock.withLock { storage } }

  public func preview(_ version: Version) throws {}

  public func check(_ version: Version, directory: URL, assets: [String]) throws {}

  public func attestationSubjects(_ version: Version, directory: URL, assets: [String]) throws -> [AttestationSubject] { [] }

  public func publish(_ version: Version, directory: URL, assets: [String]) throws {
    lock.withLock { storage.append(version) }
  }
}

struct SimulatedReleaseNotes: ReleaseNotesProvider {
  func notes(for request: ReleaseNotesRequest) throws -> String { "Release notes of \(request.version)." }
}
