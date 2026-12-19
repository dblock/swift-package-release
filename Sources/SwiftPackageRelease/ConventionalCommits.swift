import Foundation

/// A commit since the last release: its full hash and its whole message.
public struct SemanticCommit: Equatable, Sendable {
  public let sha: String
  public let message: String

  public init(sha: String, message: String) {
    self.sha = sha
    self.message = message
  }
}

/// How much a commit changes the version.
public enum ReleaseType: Int, Comparable, Sendable {
  case patch, minor, major

  public static func < (lhs: ReleaseType, rhs: ReleaseType) -> Bool { lhs.rawValue < rhs.rawValue }

  /// The bump this release type makes.
  public var bump: Bump {
    switch self {
    case .patch: return .patch
    case .minor: return .minor
    case .major: return .major
    }
  }
}

/// A commit message read as a Conventional Commit, such as `feat(parser)!: read tabs`.
public struct ParsedCommit: Equatable, Sendable {
  public let sha: String
  /// The type, such as `feat`, or nil when the header is not conventional.
  public let type: String?
  public let scope: String?
  /// The text after the type, or the whole header when it is not conventional.
  public let subject: String
  public let breaking: Bool
  /// The text of the `BREAKING CHANGE:` footers, or the subject for a `!` header without one.
  public let breakingNotes: [String]
  /// The abbreviated or full hash from `This reverts commit <sha>.`, when the commit is a revert.
  public let reverts: String?

  /// What the commit does to the version on its own.
  public var releaseType: ReleaseType? {
    if breaking { return .major }
    if type == "feat" { return .minor }
    if reverts != nil || type == "fix" || type == "perf" { return .patch }
    return nil
  }
}

/// Reads [Conventional Commits](https://www.conventionalcommits.org/): `feat` is a minor release, `fix`, `perf`, and reverts a patch, and
/// a `!` header or a `BREAKING CHANGE:` footer a major one, also from `0.x`. A revert cancels the commit it reverts when both are new.
public enum ConventionalCommits {
  /// Parses the commits, oldest first, and leaves out a revert and its original when both are in the list.
  public static func parse(_ commits: [SemanticCommit]) throws -> [ParsedCommit] {
    let parsed = commits.filter { !$0.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map(parse)
    var cancelled = Set<Int>()
    // From the newest, so that reverting a revert restores the original.
    for index in parsed.indices.reversed() {
      guard !cancelled.contains(index), let reverted = parsed[index].reverts else { continue }
      let originals = parsed.indices.filter { $0 != index && !cancelled.contains($0) && parsed[$0].sha.hasPrefix(reverted) }
      guard originals.count <= 1 else {
        throw ReleaseError("Commit \(parsed[index].sha.prefix(7)) reverts \(reverted), which names more than one commit.")
      }
      if let original = originals.first {
        cancelled.insert(index)
        cancelled.insert(original)
      }
    }
    return parsed.indices.filter { !cancelled.contains($0) }.map { parsed[$0] }
  }

  /// The largest release type of the commits, or nil when none of them releases anything.
  public static func releaseType(of commits: [ParsedCommit]) -> ReleaseType? {
    commits.compactMap(\.releaseType).max()
  }

  static func parse(_ commit: SemanticCommit) -> ParsedCommit {
    let lines = Self.lines(commit.message)
    let header = lines.first ?? ""
    let conventional = Self.header(header)
    let subject = conventional?.subject ?? header
    var notes: [String] = []
    var footer = false
    var index = 1
    while index < lines.count {
      guard let text = breakingFooter(lines[index]) else {
        index += 1
        continue
      }
      footer = true
      var note = [text]
      // A footer continues until the next footer token.
      while index + 1 < lines.count, breakingFooter(lines[index + 1]) == nil, !isFooterToken(lines[index + 1]) {
        index += 1
        note.append(lines[index])
      }
      let joined = note.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
      if !joined.isEmpty { notes.append(joined) }
      index += 1
    }
    let breaking = conventional?.bang == true || footer
    if breaking && notes.isEmpty { notes.append(subject) }
    return ParsedCommit(
      sha: commit.sha, type: conventional?.type, scope: conventional?.scope, subject: subject, breaking: breaking, breakingNotes: notes,
      reverts: reverted(commit.message))
  }

  /// The lines of a message, with LF or CRLF line breaks.
  static func lines(_ message: String) -> [String] {
    // Swift counts a CRLF pair as one character, so it is replaced before splitting on LF.
    message.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
  }

  /// `type(scope)!: subject`, where the scope and the `!` are optional.
  static func header(_ line: String) -> (type: String, scope: String?, bang: Bool, subject: String)? {
    guard let colon = line.range(of: ": ") else { return nil }
    var head = Substring(line[..<colon.lowerBound])
    let subject = String(line[colon.upperBound...])
    guard !subject.isEmpty else { return nil }
    let bang = head.hasSuffix("!")
    if bang { head = head.dropLast() }
    var scope: String?
    if head.hasSuffix(")"), let open = head.firstIndex(of: "(") {
      let inner = head[head.index(after: open)..<head.index(before: head.endIndex)]
      guard !inner.isEmpty, !inner.contains("("), !inner.contains(")") else { return nil }
      scope = String(inner)
      head = head[..<open]
    }
    let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
    guard !head.isEmpty, head.allSatisfy({ allowed.contains($0) }) else { return nil }
    return (String(head), scope, bang, subject)
  }

  /// The text after `BREAKING CHANGE:` or `BREAKING-CHANGE:` at the start of a line.
  static func breakingFooter(_ line: String) -> String? {
    for token in ["BREAKING CHANGE:", "BREAKING-CHANGE:"] where line.hasPrefix(token) {
      return String(line.dropFirst(token.count)).trimmingCharacters(in: .whitespaces)
    }
    return nil
  }

  /// A trailer such as `Co-Authored-By: ` or `Refs #12`, which ends a breaking change footer.
  static func isFooterToken(_ line: String) -> Bool {
    guard let first = line.first, first.isASCII, first.isLetter else { return false }
    let token = line.prefix { $0.isASCII && ($0.isLetter || $0 == "-") }
    let rest = line.dropFirst(token.count)
    return rest.hasPrefix(": ") || rest.hasPrefix(" #")
  }

  /// The hash in `This reverts commit <sha>.`, lowercased.
  static func reverted(_ message: String) -> String? {
    for line in Self.lines(message) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard trimmed.lowercased().hasPrefix("this reverts commit "), trimmed.hasSuffix(".") else { continue }
      let sha = trimmed.dropFirst("this reverts commit ".count).dropLast().lowercased()
      if (7...64).contains(sha.count), sha.allSatisfy({ $0.isHexDigit && ($0.isNumber || $0.isLowercase) }) { return String(sha) }
    }
    return nil
  }

  /// Release notes grouped as breaking changes, features, bug fixes, performance improvements, and other changes, oldest first.
  public static func notes(for commits: [ParsedCommit]) -> String {
    var sections: [String] = []
    let breaking = commits.flatMap(\.breakingNotes)
    if !breaking.isEmpty {
      sections.append(
        "### Breaking Changes\n\n" + breaking.map { "- " + escape($0).replacingOccurrences(of: "\n", with: "\n  ") }.joined(separator: "\n")
      )
    }
    let groups: [(String, (ParsedCommit) -> Bool)] = [
      ("Features", { $0.type == "feat" }), ("Bug Fixes", { $0.type == "fix" }), ("Performance Improvements", { $0.type == "perf" }),
      ("Other Changes", { !["feat", "fix", "perf"].contains($0.type ?? "") }),
    ]
    for (title, member) in groups {
      let group = commits.filter(member)
      guard !group.isEmpty else { continue }
      let lines = group.map { commit in
        "- " + (commit.scope.map { "**\(escape($0)):** " } ?? "") + escape(commit.subject) + " (\(commit.sha.prefix(7)))"
      }
      sections.append("### \(title)\n\n" + lines.joined(separator: "\n"))
    }
    return sections.joined(separator: "\n\n")
  }

  /// Escapes the characters that Markdown would read as formatting, links, or HTML.
  static func escape(_ text: String) -> String {
    var result = ""
    for character in text {
      if "\\`*_[]<>#!|".contains(character) { result.append("\\") }
      result.append(character)
    }
    return result
  }
}
