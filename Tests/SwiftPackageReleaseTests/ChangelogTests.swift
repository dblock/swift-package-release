import Testing

@testable import SwiftPackageRelease

@Suite struct ChangelogTests {
  static let versioned = """
    # Changelog

    ## 1.3.0 (Next)

    - Added a thing.
    - Your contribution here.

    ## 1.2.0 (2026/01/01)

    - Old thing.

    """

  static let plain = """
    # Changelog

    ## Next

    * Added a thing, with
      a second line.
    * Fixed another.
    * Your contribution here.

    ## 1.2.0 (2026/01/01)

    * Old thing.
    """

  @Test func readsAVersionedSection() throws {
    let section = try Changelog(Self.versioned).nextSection()
    #expect(section.style == .versioned)
    #expect(section.version == Version(major: 1, minor: 3, patch: 0))
    #expect(section.entries == ["- Added a thing."])
    #expect(section.placeholder == "- Your contribution here.")
  }

  @Test func readsAPlainSection() throws {
    let section = try Changelog(Self.plain).nextSection()
    #expect(section.style == .plain)
    #expect(section.version == nil)
    #expect(section.entries == ["* Added a thing, with", "  a second line.", "* Fixed another."])
    #expect(section.placeholder == "* Your contribution here.")
    #expect(Changelog.notes(for: section) == "* Added a thing, with\n  a second line.\n* Fixed another.")
  }

  @Test func readsASectionWithoutAPlaceholderOrEntries() throws {
    let section = try Changelog("# Changelog\n\n## Next\n\n## 1.0.0 (2026/01/01)\n\n- Old.\n").nextSection()
    #expect(section.entries.isEmpty)
    #expect(section.placeholder == nil)
  }

  @Test func readsASectionAtTheEndOfTheFile() throws {
    let section = try Changelog("# Changelog\n\n## Next\n\n- One.").nextSection()
    #expect(section.entries == ["- One."])
  }

  @Test(arguments: [
    "", "# Changelog\n", "# Changelog\n\n## 1.0.0 (2026/01/01)\n\n- Old.\n", "## Upcoming\n", "## Next release\n", "## 1.0 (Next)\n",
  ])
  func rejectsMissingSections(_ text: String) {
    #expect(throws: ReleaseError.self) { try Changelog(text).nextSection() }
  }

  @Test func releasesAVersionedSection() throws {
    let changelog = Changelog(Self.versioned)
    let section = try changelog.nextSection()
    let released = changelog.releasing(section, version: Version(major: 1, minor: 3, patch: 0), date: "2026/12/15")
    #expect(
      released.text == """
        # Changelog

        ## 1.3.0 (2026/12/15)

        - Added a thing.

        ## 1.2.0 (2026/01/01)

        - Old thing.

        """)
  }

  @Test func startsTheNextVersionedSection() throws {
    let changelog = Changelog(Self.versioned)
    let section = try changelog.nextSection()
    let version = Version(major: 1, minor: 3, patch: 0)
    let next = changelog.releasing(section, version: version, date: "2026/12/15").addingNextSection(
      like: section, version: version.bumped(.patch))
    #expect(
      next.text == """
        # Changelog

        ## 1.3.1 (Next)

        - Your contribution here.

        ## 1.3.0 (2026/12/15)

        - Added a thing.

        ## 1.2.0 (2026/01/01)

        - Old thing.

        """)
  }

  @Test func startsTheNextPlainSectionWithoutATrailingNewline() throws {
    let changelog = Changelog(Self.plain)
    let section = try changelog.nextSection()
    let version = Version(major: 1, minor: 3, patch: 0)
    let next = changelog.releasing(section, version: version, date: "2026/12/15").addingNextSection(
      like: section, version: version.bumped(.patch))
    #expect(
      next.text.hasPrefix(
        "# Changelog\n\n## Next\n\n* Your contribution here.\n\n## 1.3.0 (2026/12/15)\n\n* Added a thing, with\n  a second line.\n* Fixed another.\n\n## 1.2.0"
      ))
    #expect(!next.text.hasSuffix("\n"))
  }

  @Test func startsWithoutAPlaceholderWhenThereWasNone() throws {
    let changelog = Changelog("# Changelog\n\n## Next\n\n- One.\n")
    let section = try changelog.nextSection()
    let version = Version(major: 1, minor: 0, patch: 0)
    let next = changelog.releasing(section, version: version, date: "2026/12/15").addingNextSection(
      like: section, version: version.bumped(.patch))
    #expect(next.text == "# Changelog\n\n## Next\n\n## 1.0.0 (2026/12/15)\n\n- One.\n")
  }

  @Test func startsTheOnlySectionOfAChangelogWithNoReleases() throws {
    // Releasing renames the only section, so the next one is added after it.
    let changelog = Changelog("# Changelog\n\n## 0.1.0 (Next)\n\n- One.\n- Your contribution here.\n")
    let section = try changelog.nextSection()
    let version = Version(major: 0, minor: 1, patch: 0)
    let released = changelog.releasing(section, version: version, date: "2026/12/15")
    #expect(released.text == "# Changelog\n\n## 0.1.0 (2026/12/15)\n\n- One.\n")
    let next = released.addingNextSection(like: section, version: version.bumped(.patch))
    #expect(next.text == "# Changelog\n\n## 0.1.1 (Next)\n\n- Your contribution here.\n\n## 0.1.0 (2026/12/15)\n\n- One.\n")
  }

  @Test func addsASectionToAChangelogWithoutReleases() throws {
    let section = try Changelog("## Next\n\n- One.\n").nextSection()
    let next = Changelog("# Changelog\n").addingNextSection(like: section, version: Version(major: 1, minor: 0, patch: 0))
    #expect(next.text == "# Changelog\n\n## Next\n")
  }

  @Test func preservesWindowsLineEndings() throws {
    let text = "# Changelog\r\n\r\n## Next\r\n\r\n- One.\r\n- Your contribution here.\r\n\r\n## 1.0.0 (2026/01/01)\r\n\r\n- Old.\r\n"
    let changelog = Changelog(text)
    #expect(changelog.text == text)
    let section = try changelog.nextSection()
    #expect(section.entries == ["- One."])
    let released = changelog.releasing(section, version: Version(major: 1, minor: 1, patch: 0), date: "2026/12/15")
    #expect(released.text == "# Changelog\r\n\r\n## 1.1.0 (2026/12/15)\r\n\r\n- One.\r\n\r\n## 1.0.0 (2026/01/01)\r\n\r\n- Old.\r\n")
  }
}
