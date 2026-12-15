import Foundation

/// A changelog in the Intridea style: an unreleased section on top, then `## <version> (<date>)` sections.
///
/// The unreleased section is `## Next` or `## <version> (Next)`. A trailing placeholder entry such as
/// `- Your contribution here.` is kept in the next section, and never reaches a release.
public struct Changelog: Equatable, Sendable {
  public enum Style: Equatable, Sendable {
    /// `## Next`.
    case plain
    /// `## 1.2.3 (Next)`, which names the version being worked on.
    case versioned
  }

  /// The unreleased section.
  public struct Section: Equatable, Sendable {
    public let style: Style
    /// The version in a `## 1.2.3 (Next)` heading.
    public let version: Version?
    /// The entries, without the placeholder, with surrounding blank lines removed.
    public let entries: [String]
    /// The placeholder line, such as `- Your contribution here.`, when the section has one.
    public let placeholder: String?
    let headingIndex: Int
    let endIndex: Int
  }

  private static let placeholders: Set<String> = ["- Your contribution here.", "* Your contribution here."]

  private let lines: [String]
  private let endsWithNewline: Bool
  private let lineEnding: String

  public init(_ text: String) {
    lineEnding = text.contains("\r\n") ? "\r\n" : "\n"
    var lines = text.components(separatedBy: lineEnding)
    if lines.last == "" {
      lines.removeLast()
      endsWithNewline = true
    } else {
      endsWithNewline = false
    }
    self.lines = lines
  }

  public var text: String {
    lines.joined(separator: lineEnding) + (endsWithNewline ? lineEnding : "")
  }

  /// Finds the unreleased section, or throws when there is none.
  public func nextSection() throws -> Section {
    for (index, line) in lines.enumerated() {
      guard let (style, version) = Changelog.parseNextHeading(line) else { continue }
      var end = lines.count
      for (offset, candidate) in lines.enumerated().dropFirst(index + 1) where candidate.hasPrefix("## ") {
        end = offset
        break
      }
      let body = Array(lines[(index + 1)..<end])
      let placeholder = body.first { Changelog.placeholders.contains($0) }
      let entries = Changelog.trimBlank(body.filter { !Changelog.placeholders.contains($0) })
      return Section(style: style, version: version, entries: entries, placeholder: placeholder, headingIndex: index, endIndex: end)
    }
    throw ReleaseError("The changelog has no \"## Next\" or \"## <version> (Next)\" section.")
  }

  /// Renames the unreleased section to the release and drops its placeholder.
  public func releasing(_ section: Section, version: Version, date: String) -> Changelog {
    var result = Array(lines[..<section.headingIndex])
    result.append("## \(version) (\(date))")
    result.append("")
    result.append(contentsOf: section.entries)
    if section.endIndex < lines.count {
      result.append("")
      result.append(contentsOf: lines[section.endIndex...])
    }
    return Changelog(lines: result, endsWithNewline: endsWithNewline, lineEnding: lineEnding)
  }

  /// Adds an empty unreleased section above the newest release, in the style the changelog already uses.
  public func addingNextSection(like section: Section, version: Version) -> Changelog {
    var next = [section.style == .plain ? "## Next" : "## \(version) (Next)", ""]
    if let placeholder = section.placeholder {
      next.append(placeholder)
      next.append("")
    }
    let index = lines.firstIndex { $0.hasPrefix("## ") } ?? lines.count
    var result = Array(lines[..<index])
    if index == lines.count, let last = result.last, !last.isEmpty {
      result.append("")
    }
    result.append(contentsOf: next)
    result.append(contentsOf: lines[index...])
    if index == lines.count {
      // Nothing follows, so drop the blank line that separates the new section from what is not there.
      while result.last == "" { result.removeLast() }
    }
    return Changelog(lines: result, endsWithNewline: endsWithNewline, lineEnding: lineEnding)
  }

  /// The release notes of a section as Markdown.
  public static func notes(for section: Section) -> String {
    section.entries.joined(separator: "\n")
  }

  private init(lines: [String], endsWithNewline: Bool, lineEnding: String) {
    self.lines = lines
    self.endsWithNewline = endsWithNewline
    self.lineEnding = lineEnding
  }

  private static func parseNextHeading(_ line: String) -> (Style, Version?)? {
    if line == "## Next" { return (.plain, nil) }
    guard line.hasPrefix("## "), line.hasSuffix(" (Next)") else { return nil }
    let name = line.dropFirst(3).dropLast(" (Next)".count)
    guard let version = Version(String(name)) else { return nil }
    return (.versioned, version)
  }

  private static func trimBlank(_ lines: [String]) -> [String] {
    var result = lines[...]
    while result.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { result = result.dropFirst() }
    while result.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { result = result.dropLast() }
    return Array(result)
  }
}
