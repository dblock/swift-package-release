import Foundation

/// A changelog in the Intridea or Keep a Changelog style: an unreleased section on top, then released sections.
///
/// Intridea has `## Next` or `## <version> (Next)`, released as `## <version> (<date>)`. Keep a Changelog has
/// `## [Unreleased]`, released as `## [<version>] - <date>`, and may link comparisons below. A placeholder entry such as
/// `- Your contribution here.` is kept in the next section, and never reaches a release.
public struct Changelog: Equatable, Sendable {
  public enum Style: Equatable, Sendable {
    /// `## Next`.
    case plain
    /// `## 1.2.3 (Next)`, which names the version being worked on.
    case versioned
    /// `## [Unreleased]`, from Keep a Changelog.
    case unreleased
  }

  /// The unreleased section.
  public struct Section: Equatable, Sendable {
    public let style: Style
    /// The version in a `## 1.2.3 (Next)` heading.
    public let version: Version?
    /// The entries, without the placeholder, with surrounding blank lines removed. Empty when there are only headings.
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
  private let format: Configuration.ChangelogFormat

  /// Reads a changelog. With `automatic`, the format is detected from the release headings.
  public init(_ text: String, format: Configuration.ChangelogFormat = .automatic) {
    self.format = format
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
    switch try resolvedFormat() {
    case .keepAChangelog: return try unreleasedSection()
    default: return try intrideaSection()
    }
  }

  /// The section that is already released as the version, with its date, or nil when there is none. The links at the bottom of the
  /// file are not part of it.
  public func releasedSection(of version: Version) throws -> Section? {
    let headings = headings()
    let style: Style
    let found: Int?
    if try resolvedFormat() == .keepAChangelog {
      style = .unreleased
      found = headings.first { Changelog.isKeepRelease(lines[$0]) && lines[$0].hasPrefix("## [\(version)]") }
    } else {
      style = .versioned
      found = headings.first { Changelog.isDatedRelease(lines[$0]) && lines[$0].hasPrefix("## \(version) ") }
    }
    guard let index = found else { return nil }
    var end = headings.first { $0 > index } ?? lines.count
    if end == lines.count { end = withoutLinks(end, after: index) }
    return section(style, version: version, from: index, to: end)
  }

  /// The highest version whose section has a date, or nil when there is none.
  func highestDatedVersion() throws -> Version? {
    let keep = try resolvedFormat() == .keepAChangelog
    return headings().compactMap { index -> Version? in
      let line = lines[index]
      guard keep ? Changelog.isKeepRelease(line) : Changelog.isDatedRelease(line) else { return nil }
      return Version(String(line.dropFirst(keep ? 4 : 3).prefix { $0 != "]" && $0 != " " }))
    }.max()
  }

  /// Whether a Keep a Changelog section was already released as the version.
  func hasRelease(of version: Version) -> Bool {
    headings().contains { lines[$0] == "## [\(version)]" || lines[$0].hasPrefix("## [\(version)] ") }
  }

  /// Renames the unreleased section to the release and drops its placeholder. A Keep a Changelog section also updates the
  /// comparison links, naming tags with the prefix.
  public func releasing(_ section: Section, version: Version, date: String, tagPrefix: String = "") -> Changelog {
    var result = Array(lines[..<section.headingIndex])
    var entries = section.entries
    if section.style == .unreleased {
      result.append("## [\(version)] - \(date.replacingOccurrences(of: "/", with: "-"))")
      // A category that only held the placeholder has nothing left to say.
      if section.placeholder != nil { entries = Changelog.removingEmptyCategories(entries) }
    } else {
      result.append("## \(version) (\(date))")
    }
    result.append("")
    result.append(contentsOf: entries)
    if section.endIndex < lines.count {
      result.append("")
      // Above the links at the bottom, the blank lines are already part of the rest.
      result.append(contentsOf: lines[section.endIndex...].drop { $0.isEmpty })
    }
    let released = Changelog(lines: result, endsWithNewline: endsWithNewline, lineEnding: lineEnding, format: format)
    return section.style == .unreleased ? released.linking(version, tag: tagPrefix + version.description) : released
  }

  /// Adds an empty unreleased section above the newest release, in the style the changelog already uses.
  public func addingNextSection(like section: Section, version: Version) -> Changelog {
    let heading: String
    switch section.style {
    case .plain: heading = "## Next"
    case .versioned: heading = "## \(version) (Next)"
    case .unreleased: heading = "## [Unreleased]"
    }
    var next = [heading, ""]
    if let placeholder = section.placeholder {
      next.append(placeholder)
      next.append("")
    }
    let releases = headings()
    // Keep a Changelog files often have other level two headings, so go above the first release.
    let newest = section.style == .unreleased ? releases.first { lines[$0].hasPrefix("## [") } : nil
    let index = newest ?? releases.first ?? lines.count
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
    return Changelog(lines: result, endsWithNewline: endsWithNewline, lineEnding: lineEnding, format: format)
  }

  /// The release notes of a section as Markdown.
  public static func notes(for section: Section) -> String {
    section.entries.joined(separator: "\n")
  }

  private init(lines: [String], endsWithNewline: Bool, lineEnding: String, format: Configuration.ChangelogFormat) {
    self.lines = lines
    self.endsWithNewline = endsWithNewline
    self.lineEnding = lineEnding
    self.format = format
  }

  // MARK: Formats

  private func resolvedFormat() throws -> Configuration.ChangelogFormat {
    guard format == .automatic else { return format }
    let lines = headings().map { self.lines[$0] }
    let intridea = lines.contains { Changelog.parseNextHeading($0) != nil || Changelog.isIntrideaRelease($0) }
    let keep = lines.contains { Changelog.isUnreleasedHeading($0) || Changelog.isKeepRelease($0) }
    switch (intridea, keep) {
    case (true, false): return .intridea
    case (false, true): return .keepAChangelog
    case (true, true):
      throw ReleaseError("The changelog mixes Intridea and Keep a Changelog headings. Set changelog-format to choose one.")
    case (false, false):
      throw ReleaseError("The changelog has no \"## Next\", \"## <version> (Next)\", or \"## [Unreleased]\" section.")
    }
  }

  private func intrideaSection() throws -> Section {
    let headings = headings()
    for (position, index) in headings.enumerated() {
      guard let (style, version) = Changelog.parseNextHeading(lines[index]) else { continue }
      let end = position + 1 < headings.count ? headings[position + 1] : lines.count
      return section(style, version: version, from: index, to: end)
    }
    throw ReleaseError("The changelog has no \"## Next\" or \"## <version> (Next)\" section.")
  }

  private func unreleasedSection() throws -> Section {
    let headings = headings()
    let pending = headings.filter { Changelog.isUnreleasedHeading(lines[$0]) }
    guard let index = pending.first else { throw ReleaseError("The changelog has no \"## [Unreleased]\" section.") }
    guard pending.count == 1 else { throw ReleaseError("The changelog has more than one \"## [Unreleased]\" section.") }
    var end = headings.first { $0 > index } ?? lines.count
    if end == lines.count {
      end = withoutLinks(end, after: index)
    }
    try checkLinks()
    let found = section(.unreleased, version: nil, from: index, to: end)
    guard found.entries.allSatisfy({ $0.isEmpty || $0.hasPrefix("#") }) else { return found }
    return Section(style: .unreleased, version: nil, entries: [], placeholder: found.placeholder, headingIndex: index, endIndex: end)
  }

  /// The end of the last section without the links at the bottom, which belong to the whole file and not to its notes.
  private func withoutLinks(_ end: Int, after index: Int) -> Int {
    var end = end
    while end > index + 1,
      lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty || Changelog.isLinkDefinition(lines[end - 1])
    {
      end -= 1
    }
    return end
  }

  private func section(_ style: Style, version: Version?, from index: Int, to end: Int) -> Section {
    let body = Array(lines[(index + 1)..<end])
    let placeholder = body.first { Changelog.placeholders.contains($0) }
    let entries = Changelog.trimBlank(body.filter { !Changelog.placeholders.contains($0) })
    return Section(style: style, version: version, entries: entries, placeholder: placeholder, headingIndex: index, endIndex: end)
  }

  /// The lines with a level two heading, outside fenced code.
  private func headings() -> [Int] {
    unfenced().filter { lines[$0].hasPrefix("## ") }
  }

  private func unfenced() -> [Int] {
    let fenced = Changelog.fenced(lines)
    return lines.indices.filter { !fenced[$0] }
  }

  /// Which lines are part of a fenced code block, the fences included. A fence can start a list item, and then ends with it.
  private static func fenced(_ lines: [String]) -> [Bool] {
    var open: (marker: Substring, column: Int, listItem: Bool)?
    return lines.map { line in
      var text = line.drop { $0 == " " }
      let indent = line.count - text.count
      if let fence = open {
        if fence.listItem, !text.isEmpty, indent < fence.column {
          open = nil
        } else {
          let marker = text.prefix { $0 == fence.marker.first }
          if marker.count >= fence.marker.count, indent <= fence.column + 3,
            text.dropFirst(marker.count).allSatisfy({ $0.isWhitespace })
          {
            open = nil
          }
          return true
        }
      }
      var column = indent
      let item = text.range(of: #"^([-*+]|[0-9]+[.)]) +"#, options: .regularExpression)
      if let item {
        column += text.distance(from: item.lowerBound, to: item.upperBound)
        text = text[item.upperBound...]
      }
      let marker = text.prefix { $0 == text.first }
      // Backticks in what follows backticks make it inline code, not a fence.
      guard marker.count >= 3, marker.first == "~" || (marker.first == "`" && !text.dropFirst(marker.count).contains("`")) else {
        return false
      }
      open = (marker, column, item != nil)
      return true
    }
  }

  // MARK: Comparison links

  private static let linkPrefix = "[Unreleased]:"

  private func unreleasedLinks() -> [Int] {
    unfenced().filter { lines[$0].lowercased().hasPrefix(Changelog.linkPrefix.lowercased()) }
  }

  private func checkLinks() throws {
    let links = unreleasedLinks()
    guard links.count <= 1 else { throw ReleaseError("The changelog has more than one \"\(Changelog.linkPrefix)\" link.") }
    if let link = links.first, Changelog.parseLink(lines[link]) == nil {
      let shapes = "/compare/<tag>...<branch> or /commits/<branch>"
      throw ReleaseError("The \"\(Changelog.linkPrefix)\" link of the changelog must end in \(shapes).")
    }
  }

  /// Points the unreleased link at the changes since the tag, and adds the link of the release below it.
  private func linking(_ version: Version, tag: String) -> Changelog {
    guard let index = unreleasedLinks().first, let link = Changelog.parseLink(lines[index]) else { return self }
    var result = lines
    result[index] = "\(Changelog.linkPrefix) \(link.repository)/compare/\(tag)...\(link.head)"
    let released = link.previous.map { "\(link.repository)/compare/\($0)...\(tag)" } ?? "\(link.repository)/releases/tag/\(tag)"
    result.insert("[\(version)]: \(released)", at: index + 1)
    return Changelog(lines: result, endsWithNewline: endsWithNewline, lineEnding: lineEnding, format: format)
  }

  private static func parseLink(_ line: String) -> (repository: String, previous: String?, head: String)? {
    let url = String(line.dropFirst(linkPrefix.count)).trimmingCharacters(in: .whitespaces)
    guard url.hasPrefix("https://") || url.hasPrefix("http://"), !url.contains(" ") else { return nil }
    if let compare = url.range(of: "/compare/", options: .backwards) {
      let range = url[compare.upperBound...]
      guard let dots = range.range(of: "..."), dots.lowerBound > range.startIndex, dots.upperBound < range.endIndex else { return nil }
      return (String(url[..<compare.lowerBound]), String(range[..<dots.lowerBound]), String(range[dots.upperBound...]))
    }
    // Before the first release there is no tag to compare with, so the link can list the history of the branch.
    if let commits = url.range(of: "/commits/", options: .backwards), commits.upperBound < url.endIndex {
      return (String(url[..<commits.lowerBound]), nil, String(url[commits.upperBound...]))
    }
    return nil
  }

  // MARK: Lines

  private static func parseNextHeading(_ line: String) -> (Style, Version?)? {
    if line == "## Next" { return (.plain, nil) }
    guard line.hasPrefix("## "), line.hasSuffix(" (Next)") else { return nil }
    let name = line.dropFirst(3).dropLast(" (Next)".count)
    guard let version = Version(String(name)) else { return nil }
    return (.versioned, version)
  }

  private static func isIntrideaRelease(_ line: String) -> Bool {
    let words = line.split(separator: " ")
    return words.count == 3 && words[0] == "##" && Version(String(words[1])) != nil && words[2].hasPrefix("(")
      && words[2].hasSuffix(")")
  }

  /// A release heading with a date, unlike `## 1.2.3 (Next)`.
  private static func isDatedRelease(_ line: String) -> Bool {
    isIntrideaRelease(line) && line.range(of: #"\([0-9]{4}[/-][0-9]{1,2}[/-][0-9]{1,2}\)$"#, options: .regularExpression) != nil
  }

  private static func isUnreleasedHeading(_ line: String) -> Bool {
    line.trimmingCharacters(in: .whitespaces) == "## [Unreleased]"
  }

  private static func isKeepRelease(_ line: String) -> Bool {
    guard line.hasPrefix("## ["), let close = line.firstIndex(of: "]"),
      Version(String(line[line.index(line.startIndex, offsetBy: 4)..<close])) != nil
    else { return false }
    return line[line.index(after: close)...].range(of: #"^ - [0-9]{4}-[0-9]{2}-[0-9]{2}"#, options: .regularExpression) != nil
  }

  private static func isLinkDefinition(_ line: String) -> Bool {
    line.range(of: #"^ {0,3}\[[^\]]+\]:\s*\S"#, options: .regularExpression) != nil
  }

  private static func removingEmptyCategories(_ lines: [String]) -> [String] {
    var result: [String] = []
    let fenced = Changelog.fenced(lines)
    // From the bottom, a category is empty when only blank lines follow it up to a heading of the same or a higher level.
    var content = false
    var level = 0
    for (index, line) in lines.enumerated().reversed() {
      let depth = fenced[index] ? 0 : line.prefix { $0 == "#" }.count
      if depth >= 3 {
        if content || level > depth {
          result.append(line)
        } else {
          while result.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { result.removeLast() }
        }
        level = depth
        content = false
        continue
      }
      if !line.trimmingCharacters(in: .whitespaces).isEmpty { content = true }
      result.append(line)
    }
    return trimBlank(result.reversed())
  }

  private static func trimBlank(_ lines: [String]) -> [String] {
    var result = lines[...]
    while result.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { result = result.dropFirst() }
    while result.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { result = result.dropLast() }
    return Array(result)
  }
}
