import Foundation

/// A package repository on GitHub, as the Swift Package Index names it.
public struct PackageRepository: Equatable, Sendable {
  public let owner: String
  public let name: String

  public init(owner: String, name: String) {
    self.owner = owner
    self.name = name
  }

  /// Reads a GitHub remote URL such as `git@github.com:owner/repo.git` or `https://github.com/owner/repo`.
  public init?(remoteURL: String) {
    var text = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
    for prefix in ["https://github.com/", "http://github.com/", "ssh://git@github.com/", "git@github.com:", "git://github.com/"]
    where text.hasPrefix(prefix) {
      text = String(text.dropFirst(prefix.count))
      let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
      guard parts.count == 2 else { return nil }
      let name = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
      guard !parts[0].isEmpty, !name.isEmpty else { return nil }
      self.init(owner: parts[0], name: name)
      return
    }
    return nil
  }

  /// The form the package list wants: with a protocol and the `.git` extension.
  public var cloneURL: String { "https://github.com/\(owner)/\(name).git" }
  /// A link that opens the index's "Add Package" form with this package filled in, for a person to submit.
  public var submissionURL: String {
    var components = URLComponents(string: "https://github.com/\(SwiftPackageIndexClient.listRepository)/issues/new")!
    components.queryItems = [
      URLQueryItem(name: "template", value: "add_package.yml"),
      URLQueryItem(name: "title", value: "Add \(name)"),
      URLQueryItem(name: "list", value: cloneURL),
    ]
    return components.string!
  }
  /// The package's page on the Swift Package Index, which exists once the package is indexed.
  public var pageURL: String { "https://swiftpackageindex.com/\(owner)/\(name)" }
}

/// Where a package stands on the Swift Package Index.
public enum PackageIndexStatus: Equatable, Sendable {
  /// The package has a page, so new tags are picked up on their own.
  case indexed
  /// The package is in the package list, but has no page yet.
  case listed
  /// A request to list the package is open, with its issue URL.
  case submitted(String)
  case unknown
}

/// The result of asking the index to list a package.
public struct PackageSubmission: Equatable, Sendable {
  public let url: String
  /// Whether the index's automated check replied, which shows the request reached it.
  public let acknowledged: Bool

  public init(url: String, acknowledged: Bool) {
    self.url = url
    self.acknowledged = acknowledged
  }
}

/// The Swift Package Index lists packages from a public list and discovers new versions from their tags, so a release only needs the first submission.
public protocol PackageIndex: Sendable {
  func status(of repository: PackageRepository) throws -> PackageIndexStatus
  /// Whether the package's page links to the release of a tag.
  func shows(tag: String, of repository: PackageRepository) throws -> Bool
  func submit(_ repository: PackageRepository) throws -> PackageSubmission
}

/// Talks to the index with `curl` and the GitHub CLI, through the injectable command runner.
public struct SwiftPackageIndexClient: PackageIndex {
  public static let listRepository = "SwiftPackageIndex/PackageList"
  public static let listURL = "https://raw.githubusercontent.com/SwiftPackageIndex/PackageList/main/packages.json"

  public let runner: CommandRunner
  public let root: URL
  public let attempts: Int
  public let interval: TimeInterval

  /// - Parameters:
  ///   - attempts: How many times to look for the automated reply after submitting.
  ///   - interval: Seconds between those looks.
  public init(runner: CommandRunner, root: URL, attempts: Int = 6, interval: TimeInterval = 10) {
    self.runner = runner
    self.root = root
    self.attempts = attempts
    self.interval = interval
  }

  public func status(of repository: PackageRepository) throws -> PackageIndexStatus {
    let page = try runner.output(
      "curl", ["--silent", "--output", "/dev/null", "--write-out", "%{http_code}", "--location", repository.pageURL], in: root)
    if page == "200" { return .indexed }

    let list = try runner.output("curl", ["--fail", "--silent", "--show-error", "--location", SwiftPackageIndexClient.listURL], in: root)
    guard let urls = try? JSONDecoder().decode([String].self, from: Data(list.utf8)) else {
      throw ReleaseError("The Swift Package Index package list is not valid JSON.")
    }
    let wanted = Self.normalized(repository.cloneURL)
    if urls.contains(where: { Self.normalized($0) == wanted }) { return .listed }

    let existing = try runner.output(
      "gh",
      [
        "issue", "list", "--repo", Self.listRepository, "--state", "all", "--search", "\"\(repository.cloneURL)\" in:body", "--json", "url",
        "--jq",
        ".[0].url // empty",
      ], in: root)
    return existing.isEmpty ? .unknown : .submitted(existing)
  }

  public func shows(tag: String, of repository: PackageRepository) throws -> Bool {
    let page = try runner.output(
      "curl", ["--fail", "--silent", "--show-error", "--location", "--max-time", "30", repository.pageURL], in: root)
    return page.contains("/releases/tag/\(tag)\"")
  }

  public func submit(_ repository: PackageRepository) throws -> PackageSubmission {
    let body = FileManager.default.temporaryDirectory.appendingPathComponent("spr-index-\(UUID().uuidString).md")
    // The index's issue form reads this heading and lists one URL per line.
    try "### New Packages\n\n\(repository.cloneURL)".write(to: body, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: body) }

    let base = ["issue", "create", "--repo", Self.listRepository, "--title", "Add \(repository.name)", "--body-file", body.path]
    // The form labels its issues, but only people with triage access may set labels, so ask and fall back.
    var result = try runner.run("gh", base + ["--label", "Add Package"], in: root)
    if result.status != 0 { result = try runner.run("gh", base, in: root) }
    guard result.status == 0, let url = result.output.split(separator: "\n").last.map(String.init), url.hasPrefix("https://") else {
      let detail = result.error.trimmingCharacters(in: .whitespacesAndNewlines)
      throw ReleaseError("Could not open the request to list \(repository.cloneURL)\(detail.isEmpty ? "." : ": \(detail)")")
    }

    for attempt in 0..<attempts {
      if attempt > 0 { Thread.sleep(forTimeInterval: interval) }
      let comments = try runner.output("gh", ["issue", "view", url, "--json", "comments", "--jq", ".comments[].body"], in: root)
      if comments.contains("automated check") { return PackageSubmission(url: url, acknowledged: true) }
    }
    return PackageSubmission(url: url, acknowledged: false)
  }

  /// The URL without its protocol, extension, case, or trailing slash, so equivalent spellings compare equal.
  static func normalized(_ url: String) -> String {
    var text = url.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    for prefix in ["https://", "http://", "git://", "ssh://git@"] where text.hasPrefix(prefix) {
      text = String(text.dropFirst(prefix.count))
    }
    while text.hasSuffix("/") { text.removeLast() }
    if text.hasSuffix(".git") { text.removeLast(4) }
    return text
  }
}
