import Foundation

/// One section of a Markdown document, from a heading to the next heading of the same or a higher level, whose body can be
/// edited without touching the rest of the document. A validation command or a custom release uses it, for example to keep a
/// status section of the README current.
public struct MarkdownSection: Equatable, Sendable {
  /// The complete heading line, such as `## Status`.
  public let heading: String
  private let level: Int

  /// - Parameter heading: A whole ATX heading line, from `#` to `######`, that starts the line.
  public init(_ heading: String) throws {
    guard let level = MarkdownSection.level(of: heading), !heading.contains("\n"), !heading.contains("\r") else {
      throw ReleaseError("\"\(heading)\" is not a heading line such as \"## Status\".")
    }
    self.heading = heading
    self.level = level
  }

  /// The body of the section: every line after its heading, with its subsections.
  public func body(in document: String) throws -> String {
    let source = try Source(document)
    return source.ending.apply(try locate(in: source).body)
  }

  /// The document with another body in the section, separated from the headings around it by blank lines. An empty body leaves
  /// a blank section.
  public func replacingBody(in document: String, with body: String) throws -> String {
    let source = try Source(document)
    let section = try locate(in: source)
    var text = try Source.normalized(body)
    while text.hasPrefix("\n") { text.removeFirst() }
    while text.hasSuffix("\n") { text.removeLast() }
    var replacement = text.isEmpty ? "" : "\n\(text)\n"
    if !section.after.isEmpty {
      replacement += "\n"
    } else if !text.isEmpty, !source.text.hasSuffix("\n") {
      replacement.removeLast()
    }
    return try rebuild(source, section, body: replacement)
  }

  /// The document with the first occurrence of a text in the section body replaced. Without an occurrence, nothing changes.
  public func replacingFirst(_ search: String, with replacement: String, in document: String) throws -> String {
    try editing(document, search: search, replacement: replacement) { body, search, replacement in
      guard let range = body.range(of: search, options: .literal) else { return body }
      return body.replacingCharacters(in: range, with: replacement)
    }
  }

  /// The document with every occurrence of a text in the section body replaced.
  public func replacingAll(_ search: String, with replacement: String, in document: String) throws -> String {
    try editing(document, search: search, replacement: replacement) { body, search, replacement in
      body.replacingOccurrences(of: search, with: replacement, options: .literal)
    }
  }

  /// The document with every match of a regular expression in the section body replaced, where `$1` in the template stands for
  /// the first captured group. `^` and `$` match at the start and end of each line.
  public func replacingMatches(of pattern: String, with template: String, in document: String) throws -> String {
    let expression: NSRegularExpression
    do {
      expression = try NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
    } catch {
      throw ReleaseError("\"\(pattern)\" is not a regular expression.")
    }
    let source = try Source(document)
    let section = try locate(in: source)
    let body = expression.stringByReplacingMatches(
      in: section.body, range: NSRange(section.body.startIndex..., in: section.body), withTemplate: try Source.normalized(template))
    return try rebuild(source, section, body: body)
  }

  /// Rewrites a file with an edit of its text, such as `try section.edit(url) { try section.replacingBody(in: $0, with: "New.") }`.
  /// An edit that throws, or changes nothing, leaves the file as it is.
  public func edit(_ file: URL, _ change: (String) throws -> String) throws {
    // Writing to a symbolic link would replace it with a file.
    let target = file.resolvingSymlinksInPath()
    let data: Data
    do {
      data = try Data(contentsOf: target)
    } catch {
      throw ReleaseError("Cannot read \(file.lastPathComponent).")
    }
    let document = String(decoding: data, as: UTF8.self)
    guard Data(document.utf8) == data else { throw ReleaseError("\(file.lastPathComponent) is not UTF-8.") }
    let changed = try change(document)
    if !changed.utf8.elementsEqual(document.utf8) { try Data(changed.utf8).write(to: target, options: .atomic) }
  }

  // MARK: Parsing

  private struct Source {
    enum Ending: String {
      case lf = "\n"
      case crlf = "\r\n"

      func apply(_ text: String) -> String {
        self == .lf ? text : text.replacingOccurrences(of: "\n", with: rawValue, options: .literal)
      }
    }

    let ending: Ending
    /// The byte order mark of the document, or nothing.
    let mark: String
    /// The document with LF line endings and no byte order mark.
    let text: String

    func join(_ text: String) -> String {
      mark + ending.apply(text)
    }

    init(_ original: String) throws {
      var document = original
      mark = document.unicodeScalars.first == "\u{FEFF}" ? "\u{FEFF}" : ""
      if !mark.isEmpty { document = String(String.UnicodeScalarView(document.unicodeScalars.dropFirst())) }
      let pairs = document.components(separatedBy: "\r\n")
      if pairs.count > 1 {
        guard pairs.allSatisfy({ !$0.unicodeScalars.contains("\r") && !$0.unicodeScalars.contains("\n") }) else {
          throw ReleaseError("The Markdown mixes line endings.")
        }
        ending = .crlf
        text = pairs.joined(separator: "\n")
      } else {
        text = try Source.normalized(document)
        ending = .lf
      }
    }

    /// Text to put in a document, whose line endings the document decides.
    static func normalized(_ text: String) throws -> String {
      let result = text.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
      guard !result.unicodeScalars.contains("\r") else { throw ReleaseError("The Markdown has a bare carriage return.") }
      return result
    }
  }

  private struct Located {
    /// The document up to and including the heading line.
    let before: String
    let body: String
    /// The document from the heading that ends the section.
    let after: String
    /// The headings up to and including the section's.
    let leading: [Heading]
    /// The headings after the section, whose lines are counted from the end.
    let trailing: [Heading]
  }

  private struct Heading: Equatable {
    let level: Int
    let line: Int
  }

  private static func level(of line: String) -> Int? {
    let marks = line.prefix { $0 == "#" }.count
    guard (1...6).contains(marks) else { return nil }
    let rest = line.dropFirst(marks)
    return rest.isEmpty || rest.first == " " || rest.first == "\t" ? marks : nil
  }

  private struct Fence {
    let mark: Character
    let length: Int
    /// The column of the text of the list item around the fence, or 0.
    let column: Int
    let quoted: Bool

    /// Whether the list item or the quote around the fence ends before this line, which ends the fence.
    func isLeft(by content: Substring, indent: Int) -> Bool {
      quoted ? !content.hasPrefix(">") : !content.isEmpty && indent < column
    }

    func isClosed(by content: Substring, indent: Int) -> Bool {
      var rest = content
      if quoted { rest = rest.dropFirst().drop { $0 == " " } }
      let marks = rest.prefix { $0 == mark }.count
      return (quoted || indent - column < 4) && marks >= length && rest.dropFirst(marks).allSatisfy(\.isWhitespace)
    }
  }

  /// What ends a block of HTML, whose lines are not Markdown.
  private enum HTMLEnd {
    case blankLine
    case text(String)
  }

  /// The headings of the document outside code and HTML, and whether it ends inside a code block or a comment.
  private static func headings(in lines: [String]) -> (headings: [Heading], open: Bool) {
    var headings: [Heading] = []
    var fence: Fence?
    var html: HTMLEnd?
    var paragraph: Int?
    // In a list, a quote, or a table, whose lines no setext underline turns into a heading.
    var block = false
    var blank = false
    for (index, line) in lines.enumerated() {
      let indent = line.prefix { $0 == " " }.count
      let content = line.dropFirst(indent)
      if let open = fence {
        if !open.isLeft(by: content, indent: indent) {
          if open.isClosed(by: content, indent: indent) { fence = nil }
          continue
        }
        fence = nil
      }
      let empty = content.allSatisfy(\.isWhitespace)
      if let end = html {
        switch end {
        case .blankLine: if empty { html = nil }
        case .text(let text): if line.lowercased().contains(text) { html = nil }
        }
        continue
      }
      if empty {
        paragraph = nil
        blank = true
        continue
      }
      if block, blank, indent == 0, markerLength(content) == nil { block = false }
      blank = false
      if indent < 4, let level = level(of: String(content)) {
        headings.append(Heading(level: level, line: index))
        paragraph = nil
        block = false
        continue
      }
      if indent < 4 || block, let opened = openedFence(content, indent: indent, inBlock: block) {
        fence = opened
        paragraph = nil
        block = block || opened.quoted || opened.column > 0
        continue
      }
      if indent < 4, let start = paragraph, !block, content.first == "=" || content.first == "-",
        content.drop(while: { $0 == content.first }).allSatisfy(\.isWhitespace)
      {
        // A setext heading ends a section, though only an ATX heading line can name one.
        headings.append(Heading(level: content.first == "=" ? 1 : 2, line: start))
        paragraph = nil
        continue
      }
      if indent < 4, let end = openedHTML(content, inParagraph: paragraph != nil) {
        if case .text(let text) = end, content.dropFirst(2).lowercased().contains(text) {
          // The block ends on the line that opens it.
        } else {
          html = end
        }
        paragraph = nil
        continue
      }
      if indent < 4, isThematicBreak(content) {
        paragraph = nil
      } else if indent < 4, markerLength(content) != nil || content.first == "|" || isTableDelimiter(content) {
        block = true
        paragraph = nil
      } else if indent < 4, !block, paragraph == nil {
        paragraph = index
      }
    }
    var open = fence.map { !$0.quoted && $0.column == 0 } ?? false
    if case .text = html { open = true }
    return (headings, open)
  }

  /// The length of a list or quote marker, with the spaces after it, at the start of a line.
  private static func markerLength(_ content: Substring) -> Int? {
    let digits = content.prefix(while: \.isNumber).count
    var rest = content.dropFirst(digits)
    guard let mark = rest.first else { return nil }
    rest = rest.dropFirst()
    let spaces = rest.prefix { $0 == " " || $0 == "\t" }.count
    let marks =
      mark == ">" && digits == 0
      || (digits == 0 ? "-+*".contains(mark) : digits <= 9 && ".)".contains(mark)) && (spaces > 0 || rest.isEmpty)
    return marks ? digits + 1 + spaces : nil
  }

  /// The fence that a line opens, also after list and quote markers.
  private static func openedFence(_ content: Substring, indent: Int, inBlock: Bool) -> Fence? {
    var rest = content
    var column = indent
    var quoted = false
    var marked = false
    while let length = markerLength(rest) {
      quoted = quoted || rest.hasPrefix(">")
      marked = true
      column += length
      rest = rest.dropFirst(length)
    }
    guard let mark = rest.first, mark == "`" || mark == "~" else { return nil }
    let marks = rest.prefix { $0 == mark }.count
    // A line such as ```a``` is inline code, not a fence.
    guard marks >= 3, mark == "~" || !rest.dropFirst(marks).contains("`") else { return nil }
    return Fence(mark: mark, length: marks, column: marked || inBlock ? column : 0, quoted: quoted)
  }

  private static let blockTags: Set<String> = [
    "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col", "colgroup", "dd", "details",
    "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame", "frameset", "h1", "h2", "h3",
    "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link", "main", "menu", "menuitem", "nav", "noframes",
    "ol", "optgroup", "option", "p", "param", "search", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead",
    "title", "tr", "track", "ul",
  ]

  private static func openedHTML(_ content: Substring, inParagraph: Bool) -> HTMLEnd? {
    guard content.first == "<" else { return nil }
    if content.hasPrefix("<!--") { return .text("-->") }
    let closing = content.hasPrefix("</")
    let rest = content.dropFirst(closing ? 2 : 1)
    let name = rest.prefix { $0.isLetter || $0.isNumber || $0 == "-" }.lowercased()
    let next = rest.dropFirst(name.count).first
    guard rest.first?.isLetter == true, next == nil || next == " " || next == "\t" || next == ">" || next == "/" else { return nil }
    if !closing, ["pre", "script", "style", "textarea"].contains(name) { return .text("</\(name)>") }
    if blockTags.contains(name) { return .blankLine }
    // Any other tag starts a block only on a line of its own, outside a paragraph.
    let alone = content.reversed().drop(while: \.isWhitespace).first == ">" && content.filter { $0 == "<" }.count == 1
    return alone && !inParagraph ? .blankLine : nil
  }

  private static func isThematicBreak(_ content: Substring) -> Bool {
    let marks = content.filter { !$0.isWhitespace }
    guard let first = marks.first, "-*_".contains(first) else { return false }
    return marks.count >= 3 && marks.allSatisfy { $0 == first }
  }

  private static func isTableDelimiter(_ content: Substring) -> Bool {
    content.contains("|") && content.contains("-") && content.allSatisfy { "|-: \t".contains($0) }
  }

  private func locate(in source: Source) throws -> Located {
    let lines = source.text.components(separatedBy: "\n")
    let found = Self.headings(in: lines)
    // Where the section ends is then unknown.
    guard !found.open else { throw ReleaseError("The Markdown leaves a code block or a comment open.") }
    let headings = found.headings
    let matches = headings.indices.filter { lines[headings[$0].line] == heading }
    guard let match = matches.first else { throw ReleaseError("There is no \"\(heading)\" heading.") }
    guard matches.count == 1 else { throw ReleaseError("There is more than one \"\(heading)\" heading.") }
    let start = headings[match].line + 1
    let next = headings[(match + 1)...].firstIndex { $0.level <= level } ?? headings.endIndex
    let end = next < headings.endIndex ? headings[next].line : lines.count
    var before = lines[..<start].joined(separator: "\n")
    if start < lines.count { before += "\n" }
    var body = lines[start..<end].joined(separator: "\n")
    if end < lines.count, start < end { body += "\n" }
    return Located(
      before: before, body: body, after: lines[end...].joined(separator: "\n"), leading: Array(headings[...match]),
      // Counted from the end of the document, which an edit leaves alone.
      trailing: headings[next...].map { Heading(level: $0.level, line: lines.count - $0.line) })
  }

  /// The document with a new body, refused when the body would end the section early or swallow what follows it.
  private func rebuild(_ source: Source, _ section: Located, body: String) throws -> String {
    guard !body.utf8.elementsEqual(section.body.utf8) else { return source.join(source.text) }
    let found = Self.headings(in: body.components(separatedBy: "\n"))
    guard !found.headings.contains(where: { $0.level <= level }) else {
      throw ReleaseError("The new body of \"\(heading)\" has a heading that would end the section.")
    }
    guard !found.open else { throw ReleaseError("The new body of \"\(heading)\" leaves a code block or a comment open.") }
    var before = section.before
    // A heading on the last line has no line ending yet.
    if !body.isEmpty, !before.hasSuffix("\n") { before += "\n" }
    let result = before + body + section.after
    // The edit as a whole must not join lines into, or hide, a heading around the section.
    let lines = result.components(separatedBy: "\n")
    let after = Self.headings(in: lines)
    let trailing = after.headings.suffix(section.trailing.count).map { Heading(level: $0.level, line: lines.count - $0.line) }
    guard !after.open, after.headings.count >= section.leading.count + section.trailing.count,
      Array(after.headings.prefix(section.leading.count)) == section.leading, trailing == section.trailing,
      after.headings.dropFirst(section.leading.count).dropLast(section.trailing.count).allSatisfy({ $0.level > level })
    else { throw ReleaseError("The edit of \"\(heading)\" would change the headings around the section.") }
    return source.join(result)
  }

  private static func replacementNeedsText(_ search: String) throws {
    guard !search.isEmpty else { throw ReleaseError("The text to replace is empty.") }
  }

  private func editing(
    _ document: String, search: String, replacement: String, _ change: (String, String, String) -> String
  ) throws -> String {
    let source = try Source(document)
    let section = try locate(in: source)
    try Self.replacementNeedsText(search)
    return try rebuild(source, section, body: change(section.body, try Source.normalized(search), try Source.normalized(replacement)))
  }
}
