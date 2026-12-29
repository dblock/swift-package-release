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

  static let keep = """
    # Changelog

    ## [Unreleased]

    ### Added

    - Added a thing.

    ### Fixed

    - Your contribution here.

    ## [1.2.0] - 2026-01-01

    - Old thing.

    [Unreleased]: https://github.com/o/r/compare/v1.2.0...main
    [1.2.0]: https://github.com/o/r/releases/tag/v1.2.0

    """

  @Test func readsAnUnreleasedSection() throws {
    let section = try Changelog(Self.keep).nextSection()
    #expect(section.style == .unreleased)
    #expect(section.version == nil)
    #expect(section.entries == ["### Added", "", "- Added a thing.", "", "### Fixed"])
  }

  @Test func releasesAndRestartsAKeepAChangelog() throws {
    let changelog = Changelog(Self.keep)
    let section = try changelog.nextSection()
    let version = Version(major: 1, minor: 3, patch: 0)
    let released = changelog.releasing(section, version: version, date: "2026/12/15", tagPrefix: "v")
    let next = released.addingNextSection(like: section, version: version.bumped(.patch))
    #expect(
      next.text == """
        # Changelog

        ## [Unreleased]

        - Your contribution here.

        ## [1.3.0] - 2026-12-15

        ### Added

        - Added a thing.

        ## [1.2.0] - 2026-01-01

        - Old thing.

        [Unreleased]: https://github.com/o/r/compare/v1.3.0...main
        [1.3.0]: https://github.com/o/r/compare/v1.2.0...v1.3.0
        [1.2.0]: https://github.com/o/r/releases/tag/v1.2.0

        """)
    #expect(released.hasRelease(of: version))
    #expect(try next.nextSection().entries.isEmpty)
  }

  @Test func releasesTheFirstKeepAChangelogSection() throws {
    let changelog = Changelog("## [Unreleased]\n\n- One.\n\n[unreleased]: https://github.com/o/r/commits/main\n")
    let section = try changelog.nextSection()
    #expect(section.entries == ["- One."])
    let released = changelog.releasing(section, version: Version(major: 1, minor: 0, patch: 0), date: "2026/12/15")
    #expect(
      released.text == """
        ## [1.0.0] - 2026-12-15

        - One.

        [Unreleased]: https://github.com/o/r/compare/1.0.0...main
        [1.0.0]: https://github.com/o/r/releases/tag/1.0.0

        """)
  }

  @Test(arguments: ["## [Unreleased]\n", "## [Unreleased]\n\n### Added\n\n## [1.0.0] - 2026-01-01\n\n- Old.\n"])
  func readsNoEntriesFromHeadingsAlone(_ text: String) throws {
    #expect(try Changelog(text).nextSection().entries.isEmpty)
  }

  @Test(arguments: [
    "## [1.0.0] - 2026-01-01\n",
    "## [Unreleased]\n\n## [Unreleased]\n",
    "## [Unreleased]\n\n[Unreleased]: https://github.com/o/r\n",
    "## [Unreleased]\n\n[Unreleased]: https://github.com/o/r/compare/v1\n",
    "## [Unreleased]\n\n[Unreleased]: https://x/compare/a...b\n[Unreleased]: https://x/compare/a...b\n",
    "## [Unreleased]\n\n## 1.0.0 (2026/01/01)\n",
    "```\n## [Unreleased]\n```\n",
  ])
  func rejectsUnusableKeepAChangelogs(_ text: String) {
    #expect(throws: ReleaseError.self) { try Changelog(text).nextSection() }
  }

  @Test func usesTheConfiguredFormatForAMixedChangelog() throws {
    let text = "## Next\n\n- One.\n\n## [1.0.0] - 2026-01-01\n\n- Old.\n"
    #expect(throws: ReleaseError.self) { try Changelog(text).nextSection() }
    #expect(try Changelog(text, format: .intridea).nextSection().entries == ["- One."])
    #expect(throws: ReleaseError.self) { try Changelog(text, format: .keepAChangelog).nextSection() }
  }

  @Test func ignoresHeadingsInFencedCode() throws {
    let section = try Changelog("## Next\n\n- One:\n\n```\n## [Unreleased]\n```\n").nextSection()
    #expect(section.entries.count == 5)
  }

  @Test(arguments: [
    "```spm``` is supported.",
    "- ```swift\n  let a = 1\n  ```",
    "- ```swift\n  let a = 1",
    "```\n```swift\n```",
    "    ```\n    code\n    ```",
  ])
  func endsTheSectionAtTheNextReleaseAfterCode(_ entry: String) throws {
    let changelog = Changelog("## 2.0.0 (Next)\n\n\(entry)\n\n## 1.0.0 (2026/01/01)\n\n- Old.\n")

    #expect(try changelog.nextSection().entries == entry.components(separatedBy: "\n"))
  }

  @Test func keepsFencedCodeWhenRemovingEmptyCategories() throws {
    let code = "```sh\n### one\n### two\nls\n\n\nls\n```"
    let changelog = Changelog("## [Unreleased]\n\n### Added\n\n\(code)\n\n### Fixed\n\n- Your contribution here.\n")

    let released = changelog.releasing(try changelog.nextSection(), version: Version("1.0.0")!, date: "2026/12/15")

    #expect(released.text == "## [1.0.0] - 2026-12-15\n\n### Added\n\n\(code)\n")
  }

  @Test(arguments: ["[#1]: https://github.com/o/r/pull/1", "[v1.0.0]: https://github.com/o/r/releases/tag/v1.0.0"])
  func doesNotCountLinksAsEntries(_ link: String) throws {
    let changelog = Changelog("## [Unreleased]\n\n[Unreleased]: https://github.com/o/r/commits/main\n\(link)\n")

    #expect(try changelog.nextSection().entries.isEmpty)
  }

  @Test func detectsIntrideaBesideLinkedHeadings() throws {
    let changelog = Changelog("## Next\n\n- One.\n\n## [1.0.0](https://github.com/o/r/compare/a...b) (2020-01-01)\n\n- Old.\n")

    #expect(try changelog.nextSection().entries == ["- One."])
  }

  @Test func findsAReleasedSectionByItsVersion() throws {
    let intridea = Changelog(
      "# Changelog\n\n## 1.3.0 (Next)\n\n- New.\n\n## 1.2.10 (2026/02/01)\n\n- Ten.\n\n## 1.2.1 (2026/01/01)\n\n- One.\n")
    #expect(try intridea.releasedSection(of: Version(major: 1, minor: 2, patch: 1))?.entries == ["- One."])
    #expect(try intridea.releasedSection(of: Version(major: 1, minor: 2, patch: 10))?.entries == ["- Ten."])
    #expect(try intridea.releasedSection(of: Version(major: 1, minor: 3, patch: 0)) == nil)
    #expect(try intridea.releasedSection(of: Version(major: 1, minor: 2, patch: 0)) == nil)
    let keep = Changelog(
      "# Changelog\n\n## [Unreleased]\n\n## [1.2.0] - 2026-01-01\n\n### Added\n\n- One.\n\n[1.2.0]: https://example.com/1.2.0\n")
    let section = try #require(try keep.releasedSection(of: Version(major: 1, minor: 2, patch: 0)))
    #expect(Changelog.notes(for: section) == "### Added\n\n- One.")
    #expect(try keep.releasedSection(of: Version(major: 1, minor: 3, patch: 0)) == nil)
  }
}
