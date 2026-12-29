import Foundation

/// What a release notes generator is told about the release it writes notes for.
public struct ReleaseNotesRequest: Equatable, Sendable {
  public let version: Version
  /// The tag the release will have. It does not exist yet.
  public let tag: String
  /// The commit the release is made from, before any release edits.
  public let commit: String
  /// The highest release tag in the history of the commit, when there is one.
  public let previousTag: String?

  public init(version: Version, tag: String, commit: String, previousTag: String?) {
    self.version = version
    self.tag = tag
    self.commit = commit
    self.previousTag = previousTag
  }
}

/// Writes the notes of a release instead of the changelog. The workflow asks once, before it changes anything, and uses the same text from then on.
public protocol ReleaseNotesProvider: Sendable {
  func notes(for request: ReleaseNotesRequest) throws -> String
}

/// GitHub's generated release notes, which list the merged pull requests and new contributors, read with the GitHub CLI.
public struct GitHubReleaseNotes: ReleaseNotesProvider {
  public let runner: CommandRunner
  public let root: URL
  public let repository: PackageRepository

  public init(runner: CommandRunner, root: URL, repository: PackageRepository) {
    self.runner = runner
    self.root = root
    self.repository = repository
  }

  public func notes(for request: ReleaseNotesRequest) throws -> String {
    // Fields are sent raw, so a value can never be read as a file or a number.
    var arguments = [
      "api", "--method", "POST", "repos/\(repository.owner)/\(repository.name)/releases/generate-notes",
      "-f", "tag_name=\(request.tag)", "-f", "target_commitish=\(request.commit)",
    ]
    if let previous = request.previousTag { arguments += ["-f", "previous_tag_name=\(previous)"] }
    arguments += ["--jq", ".body"]
    let body: String
    do {
      body = Self.withoutReleases(try runner.output("gh", arguments, in: root))
    } catch let error as ReleaseError {
      throw ReleaseError("GitHub could not generate the release notes. \(error.message)")
    }
    guard Self.hasEntries(body) else {
      throw ReleaseError(
        "GitHub generated empty release notes for \(request.tag). Merge a pull request first, or give the notes in a changelog.")
    }
    return body
  }

  /// Leaves out the pull requests that only brought a release to its branch, a new contributor who opened one, and the headings that
  /// have nothing left under them.
  static func withoutReleases(_ body: String) -> String {
    var lines = body.components(separatedBy: "\n")
    let link = { (line: String) -> String? in
      guard line.hasPrefix("* "), let link = line.range(of: " in https://", options: .backwards) else { return nil }
      return line[link.lowerBound...].trimmingCharacters(in: .whitespaces)
    }
    let releases = Set(
      lines.filter {
        guard $0.hasPrefix("* Release "), let author = $0.range(of: " by @", options: .backwards) else { return false }
        return Version(String($0[..<author.lowerBound].dropFirst("* Release ".count))) != nil
      }.compactMap(link))
    guard !releases.isEmpty else { return body }
    lines.removeAll { link($0).map(releases.contains) ?? false }

    let level = { (line: String) in line.prefix { $0 == "#" }.count }
    var kept: [String] = []
    // From the end, so that a heading whose last subheading goes is empty too.
    for line in lines.reversed() {
      if level(line) > 0 {
        let next = kept.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let next, !next.hasPrefix("**Full Changelog**"), level(next) == 0 || level(next) > level(line) else {
          while kept.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { kept.removeLast() }
          continue
        }
      }
      kept.append(line)
    }
    return kept.reversed().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Whether the notes say anything besides headings, comments, and the `**Full Changelog**` link GitHub always adds.
  static func hasEntries(_ body: String) -> Bool {
    var text = body
    while let start = text.range(of: "<!--") {
      let end = text.range(of: "-->", range: start.upperBound..<text.endIndex)?.upperBound ?? text.endIndex
      text.removeSubrange(start.lowerBound..<end)
    }
    return text.components(separatedBy: .newlines).contains { line in
      let line = line.trimmingCharacters(in: .whitespaces)
      return !line.isEmpty && !line.hasPrefix("#") && !line.hasPrefix("**Full Changelog**")
    }
  }
}
