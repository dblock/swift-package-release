import Foundation

/// A glob over `/`-separated paths. `*` and `?` stay within one path segment, `**` as a whole segment matches any number of segments,
/// `[abc]`, `[a-z]`, and `[!a]` match one character, and `{a,b}` matches either alternative.
struct Glob: Equatable, Sendable {
  let pattern: String
  /// The pattern with its braces expanded.
  let expanded: [String]
  /// The pattern with its braces expanded, each split into segments.
  private let alternatives: [[[Character]]]

  init(_ pattern: String) throws {
    self.pattern = pattern
    expanded = try Self.expand(Array(pattern))
    alternatives = expanded.map { alternative in
      alternative.split(separator: "/", omittingEmptySubsequences: false).map { Array($0) }
    }
    for alternative in alternatives {
      for segment in alternative { try Self.checkClasses(segment, in: pattern) }
    }
  }

  /// Whether a name has any of the characters that make it a glob, `*`, `?`, `[`, or `{`.
  static func isPattern(_ text: String) -> Bool {
    text.contains { "*?[{".contains($0) }
  }

  /// Whether the pattern, with each of its alternatives, is relative to the root and stays inside it. Braces can hold a whole path.
  var isRelative: Bool {
    ([pattern] + expanded).allSatisfy { alternative in
      let segments = alternative.split(separator: "/", omittingEmptySubsequences: false)
      return !alternative.contains("\\") && !segments.contains("..") && !segments.contains("")
    }
  }

  /// Whether a `**` is only part of a segment, where it matches as `*` does.
  var hasPartialRecursion: Bool {
    expanded.contains { $0.split(separator: "/").contains { $0.contains("**") && $0 != "**" } }
  }

  /// Whether the whole path matches.
  func matches(_ path: String) -> Bool {
    let segments = path.split(separator: "/", omittingEmptySubsequences: false).map { Array($0) }
    return alternatives.contains { Self.match($0[...], segments[...]) }
  }

  /// Whether a path below a directory can match, so that a search can skip directories that cannot.
  func mayMatch(below directory: String) -> Bool {
    let segments = directory.isEmpty ? [] : directory.split(separator: "/", omittingEmptySubsequences: false).map { Array($0) }
    return alternatives.contains { Self.matchPrefix($0[...], segments[...]) }
  }

  private static func match(_ pattern: ArraySlice<[Character]>, _ path: ArraySlice<[Character]>) -> Bool {
    guard let first = pattern.first else { return path.isEmpty }
    if first == ["*", "*"] {
      // Zero or more whole segments.
      for skip in 0...path.count where match(pattern.dropFirst(), path.dropFirst(skip)) { return true }
      return false
    }
    guard let segment = path.first, matchSegment(first[...], segment[...]) else { return false }
    return match(pattern.dropFirst(), path.dropFirst())
  }

  private static func matchPrefix(_ pattern: ArraySlice<[Character]>, _ directory: ArraySlice<[Character]>) -> Bool {
    guard let first = pattern.first else { return false }
    if first == ["*", "*"] { return true }
    guard let segment = directory.first else { return true }
    return matchSegment(first[...], segment[...]) && matchPrefix(pattern.dropFirst(), directory.dropFirst())
  }

  private static func matchSegment(_ pattern: ArraySlice<Character>, _ name: ArraySlice<Character>) -> Bool {
    guard let first = pattern.first else { return name.isEmpty }
    switch first {
    case "*":
      let rest = pattern.drop { $0 == "*" }
      for skip in 0...name.count where matchSegment(rest, name.dropFirst(skip)) { return true }
      return false
    case "?":
      return !name.isEmpty && matchSegment(pattern.dropFirst(), name.dropFirst())
    case "[":
      guard let character = name.first, let (matched, rest) = matchClass(pattern.dropFirst(), character) else { return false }
      return matched && matchSegment(rest, name.dropFirst())
    default:
      return name.first == first && matchSegment(pattern.dropFirst(), name.dropFirst())
    }
  }

  /// Matches one character against the class that starts after `[`, and returns the pattern after its `]`.
  private static func matchClass(_ pattern: ArraySlice<Character>, _ character: Character) -> (Bool, ArraySlice<Character>)? {
    var rest = pattern
    let negated = rest.first == "!" || rest.first == "^"
    if negated { rest = rest.dropFirst() }
    var matched = false
    var first = true
    while let next = rest.first {
      if next == "]" && !first { return (matched != negated, rest.dropFirst()) }
      first = false
      rest = rest.dropFirst()
      if rest.count >= 2, rest.first == "-", let upper = rest.dropFirst().first, upper != "]" {
        if next <= character && character <= upper { matched = true }
        rest = rest.dropFirst(2)
      } else if next == character {
        matched = true
      }
    }
    return nil
  }

  private static func checkClasses(_ segment: [Character], in pattern: String) throws {
    var index = segment.startIndex
    while index < segment.endIndex {
      if segment[index] == "[" {
        guard let (_, rest) = matchClass(segment[(index + 1)...], " ") else {
          throw ReleaseError("The glob \"\(pattern)\" has a [ without a closing ].")
        }
        index = rest.startIndex
      } else {
        index += 1
      }
    }
  }

  /// Expands the first top-level `{a,b}`, and then the rest, recursively.
  private static func expand(_ pattern: [Character]) throws -> [String] {
    guard let open = pattern.firstIndex(of: "{") else {
      if pattern.contains("}") { throw ReleaseError("The glob \"\(String(pattern))\" has a } without an opening {.") }
      return [String(pattern)]
    }
    var depth = 0
    var parts: [[Character]] = [[]]
    var close: Int?
    for index in (open + 1)..<pattern.count {
      let character = pattern[index]
      if character == "{" { depth += 1 }
      if character == "}" {
        if depth == 0 {
          close = index
          break
        }
        depth -= 1
      }
      if character == "," && depth == 0 {
        parts.append([])
      } else {
        parts[parts.count - 1].append(character)
      }
    }
    guard let close else { throw ReleaseError("The glob \"\(String(pattern))\" has a { without a closing }.") }
    let prefix = Array(pattern[..<open])
    let suffix = Array(pattern[(close + 1)...])
    return try parts.flatMap { try expand(prefix + $0 + suffix) }
  }
}
