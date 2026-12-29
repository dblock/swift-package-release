import Foundation

/// The optional, data-only `spr.json` at the root of a package.
public struct Configuration: Equatable, Sendable {
  /// A file and a regular expression with exactly one capture group, which is replaced with a version.
  public struct Reference: Codable, Equatable, Sendable {
    public var file: String
    public var pattern: String

    public init(file: String, pattern: String) {
      self.file = file
      self.pattern = pattern
    }
  }

  /// A place a release is published to, besides the Git tag itself.
  public enum Destination: String, CaseIterable, Sendable {
    /// A GitHub Release with the changelog entries as its notes.
    case github
    /// The Swift Package Index, which lists the package once and finds new tags by itself.
    case swiftPackageIndex = "swift-package-index"
    /// Container registries, which get the images among the assets, as `containers` lists them.
    case container
  }

  /// Where the software bill of materials (SBOM) of a release comes from.
  public enum SBOMSource: Equatable, Sendable {
    /// The path, relative to the root, of the SBOM that the project builds.
    case path(String)
    /// An SBOM that `spr` generates, which lists the Swift packages that the release depends on, and its container images. The
    /// paths or globs in `include` name CycloneDX files of the project, whose components it lists too.
    case generate(SBOMFormat, include: [String] = [])

    static let generatedName = "sbom.cdx.json"

    /// The name of the asset.
    var fileName: String {
      switch self {
      case .path(let path): return (path as NSString).lastPathComponent
      case .generate(.cyclonedx, _): return Self.generatedName
      }
    }
  }

  /// The names of assets without the SBOM, which is never an image, whatever a pattern of `images` matches.
  func withoutSBOM(_ assets: [String]) -> [String] { assets.filter { $0 != sbom?.fileName } }

  /// A format of a generated SBOM.
  public enum SBOMFormat: String, CaseIterable, Sendable {
    /// CycloneDX JSON.
    case cyclonedx
  }

  /// A tag that moves to each release of its line.
  public enum FloatingTag: String, CaseIterable, Sendable {
    /// `v1`, moved by every release of major version 1.
    case major
    /// `v1.2`, moved by every release of version 1.2.
    case minor
  }

  /// What follows a release.
  public enum NextVersion: String, CaseIterable, Sendable {
    /// The next patch version, or the next prerelease after a prerelease, in a second commit.
    case patch
    /// Nothing: the package stays at the released version, and the changelog gets no new section.
    case disabled
  }

  /// What a release pushes besides its tag.
  public enum BranchUpdates: String, CaseIterable, Sendable {
    /// The release commit and the next development version, straight to the release branch.
    case push
    /// Nothing to the release branch, which gets the same commits through a pull request after the release.
    case pullRequest = "pull-request"
    /// Nothing: a tag-only release, which leaves the branch as it is.
    case none
  }

  /// Which commit the tag of a release points at.
  public enum TagUpdates: String, CaseIterable, Sendable {
    /// A commit with the files that the release changes, or the source commit when it changes none.
    case commit
    /// The source commit. A release that would change a file stops.
    case none
  }

  /// Where the notes of a release come from.
  public enum ChangelogFormat: String, CaseIterable, Sendable {
    /// Detects `intridea` or `keep-a-changelog` from the release headings of the changelog file.
    case automatic
    /// A changelog file with a `## Next` or `## <version> (Next)` section, which is dated in the release.
    case intridea
    /// A changelog file in the Keep a Changelog format, with an `## [Unreleased]` section.
    case keepAChangelog = "keep-a-changelog"
    /// GitHub's generated notes, which list merged pull requests. No changelog file is read or written.
    case githubReleaseNotes = "github-release-notes"
  }

  /// How the version and the notes of a release are chosen.
  public enum Workflow: String, CaseIterable, Sendable {
    /// The version comes from the changelog heading or the argument, and the notes from the changelog format.
    case numeric
    /// The version and the notes come from the Conventional Commits since the last release, unless an argument gives the version.
    case semantic
  }

  /// Where the builds of a prerelease channel go.
  public struct Channel: Equatable, Sendable {
    /// Where each build is published besides its tag. Defaults to `["github"]`.
    public var destinations: [Destination] = [.github]
    /// How many builds to keep. After a build, the GitHub Releases and tags of older ones are deleted. Absent keeps every build.
    public var keep: Int?

    public init(destinations: [Destination] = [.github], keep: Int? = nil) {
      self.destinations = destinations
      self.keep = keep
    }

    /// Whether a build is published to the destination.
    public func publishes(to destination: Destination) -> Bool { destinations.contains(destination) }
  }

  public static let fileName = "spr.json"

  /// The changelog, relative to the root.
  public var changelog = "CHANGELOG.md"
  /// Where the notes of a release come from.
  public var changelogFormat = ChangelogFormat.automatic
  /// How the version and the notes of a release are chosen.
  public var workflow = Workflow.numeric
  /// What a release pushes besides its tag.
  public var branchUpdates = BranchUpdates.push
  /// Which commit the tag points at. `none` needs `branchUpdates` to be `none` too.
  public var tagUpdates = TagUpdates.commit
  /// What follows a release: the next patch version by default, and nothing with the semantic workflow, which takes its versions
  /// from the commits, or for a tag-only release, which has no branch to put it on.
  public var nextVersion: NextVersion {
    get { branchUpdates == .none ? .disabled : chosenNextVersion ?? (workflow == .semantic ? .disabled : .patch) }
    set { chosenNextVersion = newValue }
  }
  private var chosenNextVersion: NextVersion?
  /// The floating tags moved to each release. None by default.
  public var floatingTags: [FloatingTag] = []
  /// A prefix for tag names, such as `v`. Empty by default, which is what Swift Package Manager examples use.
  public var tagPrefix = ""
  /// The remote that receives the release.
  public var remote = "origin"
  /// The main release branch. Defaults to the remote's default branch.
  public var defaultBranch: String?
  /// The exact names of the branches a release may be made from. Defaults to only the main release branch.
  public var branches: [String]?
  /// Files whose version follows the package: updated to the release in the release commit and to the next version afterwards.
  public var versionReferences: [Reference] = []
  /// Files that pin the released version, such as installation snippets, updated in the release commit only.
  public var releaseReferences: [Reference] = []
  /// Commands run in the root after the release edits and before anything is committed, such as `["swift", "test"]`.
  public var validation: [[String]] = []
  /// Where a release is announced after the tag is pushed. A release is always a tag, so an empty list only tags.
  public var destinations: [Destination] = [.github]
  /// Globs, relative to the root, of the files the package command builds, which are attached to the GitHub Release.
  public var assets: [String] = []
  /// The SBOM that is attached to the GitHub Release as an asset. None by default.
  public var sbom: SBOMSource?
  /// The command that builds the assets, run in the root on the release commit before it is tagged.
  public var packageCommand: [String]?
  /// The command that checks the retained copies of the assets before the release commit is tagged.
  public var artifactCheckCommand: [String]?
  /// Files built elsewhere, downloaded after the release commit and before the package command, for the assets.
  public var download: [any Download] = []
  /// The command run in the root after a release succeeds, such as a notification.
  public var successCommand: [String]?
  /// The command run in the root after a release fails, with the error in `SPR_ERROR`. Its own failure is only reported.
  public var failureCommand: [String]?
  /// The prerelease channels by name, such as `next`. `spr release next` releases the next build of a channel. None by default.
  public var channels: [String: Channel] = [:]

  /// The registry repositories of the `container` destination.
  public var containers: [ContainerTarget] = []
  /// How many times to look for a release on its page of the Swift Package Index, from 1 to 60.
  public var verificationAttempts = 6
  /// The seconds between those looks, from 0 to 60.
  public var verificationDelaySeconds = 5
  /// The IANA name of the time zone of the release date that `spr release` picks. UTC by default.
  public var timezone = "UTC"

  /// Whether a release is published to the destination.
  public func publishes(to destination: Destination) -> Bool { destinations.contains(destination) }

  public init() {}

  private static func integer(
    _ name: String, _ range: ClosedRange<Int>, _ container: KeyedDecodingContainer<AnyKey>, _ key: (String) -> AnyKey
  ) throws -> Int? {
    guard let value = try container.decodeIfPresent(Int.self, forKey: key(name)) else { return nil }
    guard range.contains(value) else {
      throw ReleaseError("Invalid \(fileName): \(name) must be from \(range.lowerBound) to \(range.upperBound).")
    }
    return value
  }

  // Written out because downloads are of several types. Compare every stored property.
  public static func == (lhs: Configuration, rhs: Configuration) -> Bool {
    lhs.changelog == rhs.changelog && lhs.changelogFormat == rhs.changelogFormat && lhs.tagPrefix == rhs.tagPrefix
      && lhs.remote == rhs.remote && lhs.defaultBranch == rhs.defaultBranch && lhs.branches == rhs.branches
      && lhs.versionReferences == rhs.versionReferences && lhs.releaseReferences == rhs.releaseReferences
      && lhs.validation == rhs.validation && lhs.destinations == rhs.destinations && lhs.assets == rhs.assets && lhs.sbom == rhs.sbom
      && lhs.packageCommand == rhs.packageCommand && lhs.artifactCheckCommand == rhs.artifactCheckCommand
      && lhs.download.elementsEqual(rhs.download) { $0.isEqual(to: $1) } && lhs.successCommand == rhs.successCommand
      && lhs.failureCommand == rhs.failureCommand
      && lhs.workflow == rhs.workflow && lhs.channels == rhs.channels && lhs.containers == rhs.containers
      && lhs.verificationAttempts == rhs.verificationAttempts && lhs.verificationDelaySeconds == rhs.verificationDelaySeconds
      && lhs.timezone == rhs.timezone
      && lhs.branchUpdates == rhs.branchUpdates && lhs.tagUpdates == rhs.tagUpdates && lhs.nextVersion == rhs.nextVersion
      && lhs.floatingTags == rhs.floatingTags
  }

  /// Reads `spr.json` from the root, or returns the defaults when there is none.
  public static func load(from root: URL) throws -> Configuration {
    let url = root.appendingPathComponent(fileName)
    guard FileManager.default.fileExists(atPath: url.path) else { return Configuration() }
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch {
      throw ReleaseError("Cannot read \(fileName): \(error.localizedDescription)")
    }
    do {
      return try JSONDecoder().decode(Configuration.self, from: data)
    } catch let error as ReleaseError {
      throw error
    } catch let DecodingError.keyNotFound(key, _) {
      throw ReleaseError("Invalid \(fileName): missing \"\(key.stringValue)\".")
    } catch let DecodingError.typeMismatch(_, context) {
      throw ReleaseError("Invalid \(fileName): \(context.codingPath.map(\.stringValue).joined(separator: ".")) has the wrong type.")
    } catch {
      throw ReleaseError("Invalid \(fileName): \(error.localizedDescription)")
    }
  }
}

extension Configuration: Decodable {
  private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
  }

  private static let knownKeys: Set<String> = [
    "changelog", "changelog-format", "tag-prefix", "remote", "default-branch", "branches", "version-references", "release-references",
    "validation",
    "destinations", "assets", "sbom", "package-command", "artifact-check-command", "download", "success-command", "failure-command",
    "workflow",
    "channels", "containers", "verification-attempts", "verification-delay-seconds", "timezone",
    "next-version", "branch-updates", "tag-updates", "floating-tags",
  ]

  public init(from decoder: Decoder) throws {
    self.init()
    let container = try decoder.container(keyedBy: AnyKey.self)
    // Reject unknown keys so that a typo is not silently ignored.
    for key in container.allKeys where !Configuration.knownKeys.contains(key.stringValue) {
      throw ReleaseError("Invalid \(Configuration.fileName): unknown key \"\(key.stringValue)\".")
    }
    func key(_ name: String) -> AnyKey { AnyKey(stringValue: name)! }
    changelog = try container.decodeIfPresent(String.self, forKey: key("changelog")) ?? changelog
    if let name = try container.decodeIfPresent(String.self, forKey: key("next-version")) {
      guard let value = NextVersion(rawValue: name) else {
        let known = NextVersion.allCases.map(\.rawValue).joined(separator: ", ")
        throw ReleaseError("Invalid \(Configuration.fileName): unknown next-version \"\(name)\". Use \(known).")
      }
      nextVersion = value
    }
    if let name = try container.decodeIfPresent(String.self, forKey: key("branch-updates")) {
      guard let value = BranchUpdates(rawValue: name) else {
        let known = BranchUpdates.allCases.map(\.rawValue).joined(separator: ", ")
        throw ReleaseError("Invalid \(Configuration.fileName): unknown branch-updates \"\(name)\". Use \(known).")
      }
      branchUpdates = value
      guard value != .none || (chosenNextVersion ?? .disabled) == .disabled else {
        throw ReleaseError(
          "Invalid \(Configuration.fileName): next-version must be \"disabled\" when branch-updates is \"none\", since such a release changes no branch."
        )
      }
    }
    if let name = try container.decodeIfPresent(String.self, forKey: key("tag-updates")) {
      guard let value = TagUpdates(rawValue: name) else {
        let known = TagUpdates.allCases.map(\.rawValue).joined(separator: ", ")
        throw ReleaseError("Invalid \(Configuration.fileName): unknown tag-updates \"\(name)\". Use \(known).")
      }
      tagUpdates = value
      guard value != .none || branchUpdates == .none else {
        throw ReleaseError(
          "Invalid \(Configuration.fileName): branch-updates must be \"none\" when tag-updates is \"none\", since \"\(branchUpdates.rawValue)\" brings a release commit to the branch."
        )
      }
    }
    if let names = try container.decodeIfPresent([String].self, forKey: key("floating-tags")) {
      floatingTags = names.compactMap(FloatingTag.init)
      guard !names.isEmpty, floatingTags.count == names.count, Set(names).count == names.count else {
        throw ReleaseError("Invalid \(Configuration.fileName): floating-tags must list \"major\", \"minor\", or both, once each.")
      }
    }
    if let name = try container.decodeIfPresent(String.self, forKey: key("timezone")) {
      guard TimeZone(identifier: name) != nil else {
        throw ReleaseError("Invalid \(Configuration.fileName): unknown timezone \"\(name)\". Use a name such as America/New_York.")
      }
      timezone = name
    }
    if let name = try container.decodeIfPresent(String.self, forKey: key("changelog-format")) {
      guard let format = ChangelogFormat(rawValue: name) else {
        let known = ChangelogFormat.allCases.map(\.rawValue).joined(separator: ", ")
        throw ReleaseError("Invalid \(Configuration.fileName): unknown changelog-format \"\(name)\". Use \(known).")
      }
      changelogFormat = format
    }
    if let name = try container.decodeIfPresent(String.self, forKey: key("workflow")) {
      guard let workflow = Workflow(rawValue: name) else {
        let known = Workflow.allCases.map(\.rawValue).joined(separator: ", ")
        throw ReleaseError("Invalid \(Configuration.fileName): unknown workflow \"\(name)\". Use \(known).")
      }
      self.workflow = workflow
      if workflow == .semantic {
        // The notes come from the commits, and a maintenance branch could choose a version that belongs to a newer line.
        for name in ["changelog", "changelog-format", "branches"] where container.contains(key(name)) {
          throw ReleaseError("Invalid \(Configuration.fileName): the semantic workflow does not take \"\(name)\".")
        }
      }
    }
    tagPrefix = try container.decodeIfPresent(String.self, forKey: key("tag-prefix")) ?? tagPrefix
    remote = try container.decodeIfPresent(String.self, forKey: key("remote")) ?? remote
    defaultBranch = try container.decodeIfPresent(String.self, forKey: key("default-branch"))
    branches = try container.decodeIfPresent([String].self, forKey: key("branches"))
    if let branches, branches.isEmpty {
      throw ReleaseError("Invalid \(Configuration.fileName): branches lists no branch.")
    }
    versionReferences = try container.decodeIfPresent([Reference].self, forKey: key("version-references")) ?? []
    releaseReferences = try container.decodeIfPresent([Reference].self, forKey: key("release-references")) ?? []
    validation = try container.decodeIfPresent([[String]].self, forKey: key("validation")) ?? []
    if let names = try container.decodeIfPresent([String].self, forKey: key("destinations")) {
      var destinations: [Destination] = []
      for name in names {
        guard let destination = Destination(rawValue: name) else {
          let known = Destination.allCases.map(\.rawValue).joined(separator: ", ")
          throw ReleaseError("Invalid \(Configuration.fileName): unknown destination \"\(name)\". Use \(known).")
        }
        guard !destinations.contains(destination) else {
          throw ReleaseError("Invalid \(Configuration.fileName): destination \"\(name)\" is listed twice.")
        }
        destinations.append(destination)
      }
      self.destinations = destinations
    }
    verificationAttempts = try Self.integer("verification-attempts", 1...60, container, key) ?? verificationAttempts
    verificationDelaySeconds = try Self.integer("verification-delay-seconds", 0...60, container, key) ?? verificationDelaySeconds
    try decodeAssets(container, key)
    successCommand = try Self.command("success-command", container, key)
    failureCommand = try Self.command("failure-command", container, key)
    try decodeChannels(container, key)
    try decodeContainers(container, key)
    if changelogFormat == .githubReleaseNotes {
      // The format never reads a changelog file, so a path for one would be silently ignored.
      if container.contains(key("changelog")) {
        throw ReleaseError(
          "Invalid \(Configuration.fileName): the github-release-notes changelog-format reads no changelog, so remove \"changelog\".")
      }
      guard publishes(to: .github) else {
        throw ReleaseError("Invalid \(Configuration.fileName): the github-release-notes changelog-format needs the github destination.")
      }
    }
  }

  private static let channelKeys: Set<String> = ["destinations", "keep"]

  private mutating func decodeChannels(_ container: KeyedDecodingContainer<AnyKey>, _ key: (String) -> AnyKey) throws {
    guard container.contains(key("channels")) else { return }
    let channels = try container.nestedContainer(keyedBy: AnyKey.self, forKey: key("channels"))
    for name in channels.allKeys.map(\.stringValue).sorted() {
      guard PrereleaseChannel.isValid(name) else {
        throw ReleaseError(
          "Invalid \(Configuration.fileName): the channel \"\(name)\" must be lowercase letters, digits, and hyphens, and start with a letter."
        )
      }
      guard !PrereleaseChannel.reserved.contains(name) else {
        throw ReleaseError("Invalid \(Configuration.fileName): \(name) is a bump, so it cannot name a channel.")
      }
      guard try !channels.decodeNil(forKey: key(name)) else {
        throw ReleaseError("Invalid \(Configuration.fileName): channels.\(name) must be an object, such as {}.")
      }
      let settings = try channels.nestedContainer(keyedBy: AnyKey.self, forKey: key(name))
      for setting in settings.allKeys where !Self.channelKeys.contains(setting.stringValue) {
        throw ReleaseError("Invalid \(Configuration.fileName): unknown key \"\(setting.stringValue)\" in channels.\(name).")
      }
      var channel = Channel()
      if let names = try settings.decodeIfPresent([String].self, forKey: key("destinations")) {
        channel.destinations = try Self.destinations(names, in: "channels.\(name).destinations")
      }
      if let keep = try settings.decodeIfPresent(Int.self, forKey: key("keep")) {
        guard keep >= 1 else { throw ReleaseError("Invalid \(Configuration.fileName): channels.\(name).keep must be 1 or more.") }
        guard channel.publishes(to: .github) else {
          throw ReleaseError(
            "Invalid \(Configuration.fileName): channels.\(name).keep deletes old GitHub Releases, so the channel needs the github destination."
          )
        }
        channel.keep = keep
      }
      guard !channel.publishes(to: .container) else {
        throw ReleaseError(
          "Invalid \(Configuration.fileName): a channel build publishes no image, so channels.\(name) cannot have the container destination."
        )
      }
      if !assets.isEmpty, !channel.publishes(to: .github) {
        throw ReleaseError(
          "Invalid \(Configuration.fileName): assets are attached to the GitHub Release, so channels.\(name) needs the github destination.")
      }
      self.channels[name] = channel
    }
  }

  private static let containerKeys: Set<String> = [
    "registry", "repository", "images", "auth", "username-variable", "token-variable",
  ]

  private mutating func decodeContainers(_ container: KeyedDecodingContainer<AnyKey>, _ key: (String) -> AnyKey) throws {
    func invalid(_ message: String) -> ReleaseError { ReleaseError("Invalid \(Configuration.fileName): \(message)") }
    guard publishes(to: .container) else {
      if container.contains(key("containers")) { throw invalid("containers needs the container destination.") }
      return
    }
    guard publishes(to: .github) else { throw invalid("the container destination needs the github destination.") }
    guard !assets.isEmpty else { throw invalid("the container destination needs assets, which hold the images.") }
    guard container.contains(key("containers")) else { throw invalid("the container destination needs containers.") }
    var list = try container.nestedUnkeyedContainer(forKey: key("containers"))
    var seen: Set<String> = []
    while !list.isAtEnd {
      let entry = try list.nestedContainer(keyedBy: AnyKey.self)
      for setting in entry.allKeys where !Self.containerKeys.contains(setting.stringValue) {
        throw invalid("unknown key \"\(setting.stringValue)\" in containers.")
      }
      func text(_ name: String) throws -> String? { try entry.decodeIfPresent(String.self, forKey: AnyKey(stringValue: name)!) }
      guard let registry = try text("registry"), Self.isRegistry(registry) else {
        throw invalid("each entry of containers needs a registry that is a host, such as ghcr.io.")
      }
      guard let repository = try text("repository"), Self.isRepository(repository) else {
        throw invalid("each entry of containers needs a repository in lowercase, such as owner/name.")
      }
      let images = try entry.decodeIfPresent([String].self, forKey: AnyKey(stringValue: "images")!) ?? []
      var target = ContainerTarget(registry: registry, repository: repository, images: images)
      guard !images.isEmpty, images.allSatisfy({ !$0.isEmpty }) else { throw invalid("\(target.name) needs images.") }
      for pattern in images {
        do {
          _ = try Glob(pattern)
        } catch let error as ReleaseError {
          throw invalid(error.message)
        }
      }
      if let name = try text("auth") {
        guard let auth = ContainerAuth(rawValue: name) else {
          let known = ContainerAuth.allCases.map(\.rawValue).joined(separator: ", ")
          throw invalid("unknown auth \"\(name)\" in containers. Use \(known).")
        }
        target.auth = auth
      }
      guard target.auth != .githubToken || target.acceptsGitHubToken else {
        throw invalid(
          "the github-token auth logs in only to ghcr.io, so use \"auth\": \"variables\" for the registry \(registry) in containers.")
      }
      target.usernameVariable = try text("username-variable")
      target.tokenVariable = try text("token-variable")
      let variables = [target.usernameVariable, target.tokenVariable]
      if target.auth == .variables {
        guard variables.allSatisfy({ !($0 ?? "").isEmpty }) else {
          throw invalid("\(target.name) needs username-variable and token-variable with \"auth\": \"variables\".")
        }
      } else if variables.contains(where: { $0 != nil }) {
        throw invalid("\(target.name) takes username-variable and token-variable only with \"auth\": \"variables\".")
      }
      guard seen.insert("\(registry.lowercased())/\(repository)").inserted else {
        throw invalid("containers lists \(target.name) twice.")
      }
      containers.append(target)
    }
    guard !containers.isEmpty else { throw invalid("containers lists no registry.") }
  }

  /// A host with an optional port, and nothing else of a URL.
  private static func isRegistry(_ text: String) -> Bool {
    let parts = text.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count <= 2, let host = parts.first, !host.isEmpty, host.first != "-", host.first != ".",
      host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
    else { return false }
    return parts.count == 1 || UInt16(parts[1]) != nil
  }

  private static func isRepository(_ text: String) -> Bool {
    text.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
      part != "." && part != ".." && !part.isEmpty
        && part.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") }
    }
  }

  /// Parses a list of destination names, which must be known and listed once.
  private static func destinations(_ names: [String], in field: String) throws -> [Destination] {
    var destinations: [Destination] = []
    for name in names {
      guard let destination = Destination(rawValue: name) else {
        let known = Destination.allCases.filter { $0 != .container }.map(\.rawValue).joined(separator: ", ")
        throw ReleaseError("Invalid \(Configuration.fileName): unknown destination \"\(name)\" in \(field). Use \(known).")
      }
      guard !destinations.contains(destination) else {
        throw ReleaseError("Invalid \(Configuration.fileName): destination \"\(name)\" is listed twice in \(field).")
      }
      destinations.append(destination)
    }
    return destinations
  }

  /// A program with its arguments, which must name a program.
  private static func command(_ name: String, _ container: KeyedDecodingContainer<AnyKey>, _ key: (String) -> AnyKey) throws
    -> [String]?
  {
    guard let command = try container.decodeIfPresent([String].self, forKey: key(name)) else { return nil }
    guard let program = command.first, !program.isEmpty else {
      throw ReleaseError("Invalid \(Configuration.fileName): \(name) is empty.")
    }
    return command
  }

  private static func sbom(_ container: KeyedDecodingContainer<AnyKey>, _ key: AnyKey) throws -> SBOMSource? {
    guard container.contains(key), try !container.decodeNil(forKey: key) else { return nil }
    if let path = try? container.decode(String.self, forKey: key) { return .path(try SBOM.path(path)) }
    let generate = AnyKey(stringValue: "generate")!
    let include = AnyKey(stringValue: "include")!
    if let object = try? container.nestedContainer(keyedBy: AnyKey.self, forKey: key),
      object.allKeys.allSatisfy({ [generate.stringValue, include.stringValue].contains($0.stringValue) }),
      let format = (try? object.decode(String.self, forKey: generate)).flatMap(SBOMFormat.init),
      let entries = try? object.decodeIfPresent([String].self, forKey: include) ?? []
    {
      let entries = try entries.map(IncludedSBOM.entry)
      do {
        try IncludedSBOM.checkNames(entries.filter { !Glob.isPattern($0) })
      } catch let error as ReleaseError {
        throw ReleaseError("Invalid \(fileName): \(error.message)")
      }
      return .generate(format, include: entries)
    }
    throw ReleaseError(
      "Invalid \(fileName): sbom must be a path, such as .build/release.spdx.json, or { \"generate\": \"cyclonedx\" }, which can have \"include\": [\".build/portal.cdx.json\"]."
    )
  }

  private mutating func decodeAssets(_ container: KeyedDecodingContainer<AnyKey>, _ key: (String) -> AnyKey) throws {
    packageCommand = try Self.command("package-command", container, key)
    artifactCheckCommand = try Self.command("artifact-check-command", container, key)
    download = try container.decodeIfPresent([AnyDownload].self, forKey: key("download"))?.map(\.download) ?? []
    if let assets = try container.decodeIfPresent([String].self, forKey: key("assets")) {
      guard !assets.isEmpty else { throw ReleaseError("Invalid \(Configuration.fileName): assets lists no file.") }
      for pattern in assets { try ReleaseAssets.validate(pattern: pattern) }
      self.assets = assets
    }
    sbom = try Self.sbom(container, key("sbom"))
    guard !assets.isEmpty else {
      // Without assets, the commands would run for nothing, and Swift has no package that downloads could go into.
      for name in ["sbom", "package-command", "artifact-check-command", "download"] where container.contains(key(name)) {
        throw ReleaseError("Invalid \(Configuration.fileName): \(name) needs assets.")
      }
      return
    }
    guard packageCommand != nil || !download.isEmpty else {
      throw ReleaseError("Invalid \(Configuration.fileName): assets need a package-command or a download.")
    }
    guard artifactCheckCommand != nil else {
      throw ReleaseError("Invalid \(Configuration.fileName): assets need an artifact-check-command.")
    }
    guard publishes(to: .github) else {
      throw ReleaseError(
        "Invalid \(Configuration.fileName): assets are attached to the GitHub Release, so they need the github destination.")
    }
  }
}
