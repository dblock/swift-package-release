import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct MarkdownSectionTests {
  static let document = """
    # Title

    Intro.

    ## Status

    Version 1.0.0 is current. Version 1.0.0.

    ### Details

    More.

    ## License

    MIT.

    """

  private func section(_ heading: String = "## Status") throws -> MarkdownSection {
    try MarkdownSection(heading)
  }

  @Test func readsTheBodyWithItsSubsections() throws {
    #expect(try section().body(in: Self.document) == "\nVersion 1.0.0 is current. Version 1.0.0.\n\n### Details\n\nMore.\n\n")
  }

  @Test func replacesTheBodyAndKeepsTheRest() throws {
    let changed = try section().replacingBody(in: Self.document, with: "\nNew.\n\n")
    #expect(changed == "# Title\n\nIntro.\n\n## Status\n\nNew.\n\n## License\n\nMIT.\n")
    #expect(try section().replacingBody(in: changed, with: "New.") == changed)
    #expect(try section().replacingBody(in: changed, with: "") == "# Title\n\nIntro.\n\n## Status\n\n## License\n\nMIT.\n")
  }

  @Test(arguments: [
    ("## License\n\nMIT.\n", "## License\n\nNew.\n"),
    ("## License\n\nMIT.", "## License\n\nNew."),
    ("## License", "## License\n\nNew."),
    ("## License\n", "## License\n\nNew.\n"),
  ])
  func keepsTheFinalNewlineOfTheDocument(_ document: String, _ expected: String) throws {
    #expect(try section("## License").replacingBody(in: document, with: "New.") == expected)
  }

  @Test func replacesTextOnlyInTheSection() throws {
    let document = "Version 1.0.0\n\n" + Self.document
    #expect(
      try section().replacingFirst("1.0.0", with: "1.1.0", in: document)
        == document.replacingOccurrences(of: "Version 1.0.0 is", with: "Version 1.1.0 is"))
    let all = try section().replacingAll("1.0.0", with: "1.1.0", in: document)
    #expect(all.hasPrefix("Version 1.0.0\n"))
    #expect(all.contains("Version 1.1.0 is current. Version 1.1.0."))
    #expect(try section().replacingMatches(of: #"Version (\d+)\.0\.0"#, with: "Version $1.1.0", in: document) == all)
    #expect(try section().replacingFirst("absent", with: "x", in: document) == document)
  }

  @Test func keepsCarriageReturnLineEndings() throws {
    let document = "## Status\r\n\r\nOld.\r\n\r\n## Next\r\n"
    #expect(try section().body(in: document) == "\r\nOld.\r\n\r\n")
    #expect(try section().replacingBody(in: document, with: "A.\nB.") == "## Status\r\n\r\nA.\r\nB.\r\n\r\n## Next\r\n")
    #expect(try section().replacingFirst("Old.\n", with: "New.\n", in: document) == "## Status\r\n\r\nNew.\r\n\r\n## Next\r\n")
  }

  @Test(arguments: [
    "```\n## Status\n```", "~~~~\n## Status\n~~~\n~~~~", "    ## Status", "> ## Status", "<!--\n## Status\n-->", "- item\n\n  ## Status",
  ])
  func ignoresHeadingsInCodeQuotesAndComments(_ example: String) throws {
    let document = "\(example)\n\n## Status\n\nOld.\n"
    #expect(try section().body(in: document) == "\nOld.\n")
  }

  @Test(arguments: ["## Next", "# Top", "Next\n----", "Top\n===", "Two\nlines\n---"])
  func endsAtAHeadingOfTheSameOrAHigherLevel(_ next: String) throws {
    #expect(try section().body(in: "## Status\n\nOld.\n\n\(next)\n") == "\nOld.\n\n")
  }

  @Test(arguments: ["---", "- item\n---", "| a |\n---", "```\ntext\n```\n---"])
  func doesNotTakeARuleForAHeading(_ rule: String) throws {
    #expect(try section().body(in: "## Status\n\n\(rule)\nOld.\n").hasSuffix("Old.\n"))
  }

  @Test(arguments: [
    ("No heading.", "There is no \"## Status\" heading."),
    ("## Status\n## Status\n", "There is more than one \"## Status\" heading."),
    ("## Status\r\nOld.\n", "The Markdown mixes line endings."),
    ("## Status\rOld.", "The Markdown has a bare carriage return."),
  ])
  func rejectsADocumentItCannotEdit(_ document: String, _ message: String) {
    #expect(throws: ReleaseError(message)) { try section().replacingBody(in: document, with: "New.") }
  }

  @Test(arguments: ["Status", "##Status", "####### Status", "## Status\n## Other"])
  func rejectsAHeadingThatIsNotOne(_ heading: String) {
    #expect(throws: ReleaseError.self) { try MarkdownSection(heading) }
  }

  @Test(arguments: [
    ("## Other", "The new body of \"## Status\" has a heading that would end the section."),
    ("```\ncode", "The new body of \"## Status\" leaves a code block or a comment open."),
    ("<!-- note", "The new body of \"## Status\" leaves a code block or a comment open."),
  ])
  func rejectsABodyThatWouldChangeTheSectionsAroundIt(_ body: String, _ message: String) {
    #expect(throws: ReleaseError(message)) { try section().replacingBody(in: Self.document, with: body) }
  }

  @Test func rejectsAnEmptySearchAndAnInvalidExpression() {
    #expect(throws: ReleaseError("The text to replace is empty.")) { try section().replacingAll("", with: "x", in: Self.document) }
    #expect(throws: ReleaseError("\"(\" is not a regular expression.")) {
      try section().replacingMatches(of: "(", with: "x", in: Self.document)
    }
  }

  @Test func editsAFileAndLeavesItAloneOnAFailure() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("spr-markdown-\(UUID().uuidString).md")
    defer { try? FileManager.default.removeItem(at: file) }
    try Self.document.write(to: file, atomically: true, encoding: .utf8)
    let section = try section()

    try section.edit(file) { try section.replacingBody(in: $0, with: "New.") }
    let changed = try String(contentsOf: file, encoding: .utf8)
    #expect(changed.contains("## Status\n\nNew.\n\n## License"))
    #expect(throws: ReleaseError.self) { try section.edit(file) { try section.replacingBody(in: $0, with: "# Top") } }
    #expect(try String(contentsOf: file, encoding: .utf8) == changed)
    #expect(throws: ReleaseError("Cannot read missing.md.")) {
      try section.edit(file.deletingLastPathComponent().appendingPathComponent("missing.md")) { $0 }
    }
  }

  @Test(arguments: [
    "## S\n- ```\n  x\n  ```\n", "## S\n> ```\n> x\n", "## S\nUse <!-- to start\n", "## S\n    <!--\n",
    "## S\n<details>\n```\n</details>\n",
    "## S\n- a\nlazy\n---\n", "## S\na | b\n--|--\n1 | 2\n---\n", "## S\n-\ta\n---\n", "## S\n<pre>\n## T\n</pre>\n",
    "## S\n1. one\n\n   ```\n   # x\n   ```\n",
  ])
  func replacesAllOfASectionAndNothingAfterIt(_ section: String) throws {
    let result = try MarkdownSection("## S").replacingBody(in: section + "\n## License\nMIT\n", with: "new")
    #expect(result == "## S\n\nnew\n\n## License\nMIT\n")
  }

  @Test(arguments: [" ## Next", "**Bold**\n---", "<https://x.example> title\n---"])
  func endsTheSectionAtOtherHeadings(_ next: String) throws {
    let result = try MarkdownSection("## S").replacingBody(in: "## S\nold\n\n\(next)\nkeep\n", with: "new")
    #expect(result == "## S\n\nnew\n\n\(next)\nkeep\n")
    #expect(throws: ReleaseError.self) {
      try MarkdownSection("## S").replacingBody(in: "## S\nold\n", with: next)
    }
  }

  @Test(arguments: [("old\n", "old", "## S\nold\n## T\n"), ("\n\n", "\n", "## S\nold\n\nNext\n----\n")])
  func refusesAnEditThatJoinsLinesIntoTheNextHeading(_ search: String, _ replacement: String, _ document: String) {
    #expect(throws: ReleaseError.self) {
      try MarkdownSection("## S").replacingAll(search, with: replacement, in: document)
    }
  }

  @Test func keepsAByteOrderMark() throws {
    let result = try MarkdownSection("## S").replacingAll("old", with: "new", in: "\u{FEFF}## S\nold\n")
    #expect(Array(result.utf8) == Array("\u{FEFF}## S\nnew\n".utf8))
  }

  @Test func editsTheTargetOfALinkAndRefusesOtherEncodings() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-markdown-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let target = directory.appendingPathComponent("target.md")
    let link = directory.appendingPathComponent("link.md")
    try Data("## S\nold\n".utf8).write(to: target)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let section = try MarkdownSection("## S")
    try section.edit(link) { try section.replacingAll("old", with: "new", in: $0) }
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path).hasSuffix("target.md"))
    #expect(try String(contentsOf: target, encoding: .utf8) == "## S\nnew\n")
    let latin = Data([0x23, 0x23, 0x20, 0x53, 0x0A, 0xE9])
    try latin.write(to: target)
    #expect(throws: ReleaseError.self) { try section.edit(target) { $0 + "more" } }
    #expect(try Data(contentsOf: target) == latin)
  }
}
