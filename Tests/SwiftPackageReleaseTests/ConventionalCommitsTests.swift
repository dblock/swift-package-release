import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct ConventionalCommitsTests {
  private func commit(_ message: String, _ sha: String = String(repeating: "a", count: 40)) -> SemanticCommit {
    SemanticCommit(sha: sha, message: message)
  }

  private func sha(_ character: Character) -> String { String(repeating: character, count: 40) }

  @Test(arguments: [
    ("feat: add a thing", ReleaseType.minor),
    ("fix(parser): read tabs", .patch),
    ("perf: faster", .patch),
    ("feat!: change the format", .major),
    ("refactor(core)!: drop Swift 5", .major),
    ("docs: explain\n\nBREAKING CHANGE: the option is gone", .major),
    ("chore: tidy\n\nBREAKING-CHANGE: renamed", .major),
    ("Revert \"feat: x\"\n\nThis reverts commit abcdef1.", .patch),
  ])
  func classifies(_ message: String, _ expected: ReleaseType) throws {
    let parsed = try ConventionalCommits.parse([commit(message)])
    #expect(ConventionalCommits.releaseType(of: parsed) == expected)
  }

  @Test(arguments: [
    "docs: explain", "chore: tidy", "Update README", "feat:no space", "feat(): empty scope", "fe at: space", "feat: ", "feat(a(b)): nested",
    "BREAKING CHANGE: only in the header",
  ])
  func releasesNothingFor(_ message: String) throws {
    let parsed = try ConventionalCommits.parse([commit(message)])
    #expect(ConventionalCommits.releaseType(of: parsed) == nil)
  }

  @Test func takesTheLargestReleaseType() throws {
    let commits = [commit("fix: a", sha("1")), commit("feat: b", sha("2")), commit("docs: c", sha("3"))]
    let parsed = try ConventionalCommits.parse(commits)
    #expect(ConventionalCommits.releaseType(of: parsed) == .minor)
  }

  @Test func parsesTheHeader() {
    let parsed = ConventionalCommits.parse(commit("feat(api-v2)!: add a thing: with a colon"))
    #expect(parsed.type == "feat")
    #expect(parsed.scope == "api-v2")
    #expect(parsed.subject == "add a thing: with a colon")
    #expect(parsed.breaking)
    #expect(parsed.breakingNotes == ["add a thing: with a colon"])
  }

  @Test func readsMultilineBreakingFooters() {
    let message = """
      feat: new config

      Body text.

      BREAKING CHANGE: `name` is now `title`.
      Rename it in spr.json.
      Refs #12
      BREAKING-CHANGE: second
      Co-Authored-By: Someone <someone@example.com>
      """
    let parsed = ConventionalCommits.parse(commit(message))
    #expect(parsed.breakingNotes == ["`name` is now `title`.\nRename it in spr.json.", "second"])
  }

  @Test func readsCRLFMessages() {
    let parsed = ConventionalCommits.parse(commit("feat: a\r\n\r\nBREAKING CHANGE: one\r\ntwo\r\nThis reverts commit abcdef1.\r\n"))
    #expect(parsed.subject == "a")
    #expect(parsed.breakingNotes == ["one\ntwo\nThis reverts commit abcdef1."])
    #expect(parsed.reverts == "abcdef1")
  }

  @Test func cancelsARevertAndItsOriginal() throws {
    let commits = [
      commit("feat: a", sha("1")),
      commit("Revert \"feat: a\"\n\nThis reverts commit 1111111.", sha("2")),
      commit("docs: b", sha("3")),
    ]
    let parsed = try ConventionalCommits.parse(commits)
    #expect(parsed.map(\.sha) == [sha("3")])
    #expect(ConventionalCommits.releaseType(of: parsed) == nil)
  }

  @Test func restoresTheOriginalWhenARevertIsReverted() throws {
    let commits = [
      commit("feat: a", sha("1")),
      commit("Revert \"feat: a\"\n\nThis reverts commit \(sha("1")).", sha("2")),
      commit("Revert \"Revert feat: a\"\n\nThis reverts commit 2222222.", sha("3")),
    ]
    let parsed = try ConventionalCommits.parse(commits)
    #expect(parsed.map(\.sha) == [sha("1")])
    #expect(ConventionalCommits.releaseType(of: parsed) == .minor)
  }

  @Test func treatsARevertOfAnOlderCommitAsAPatch() throws {
    let parsed = try ConventionalCommits.parse([commit("Revert \"feat: old\"\n\nThis reverts commit 9999999.", sha("2"))])
    #expect(parsed.first?.reverts == "9999999")
    #expect(ConventionalCommits.releaseType(of: parsed) == .patch)
  }

  @Test func rejectsAnAmbiguousRevert() {
    let commits = [
      commit("feat: a", "1234567" + String(repeating: "a", count: 33)),
      commit("feat: b", "1234567" + String(repeating: "b", count: 33)),
      commit("Revert\n\nThis reverts commit 1234567.", sha("3")),
    ]
    #expect(throws: ReleaseError("Commit 3333333 reverts 1234567, which names more than one commit.")) {
      try ConventionalCommits.parse(commits)
    }
  }

  @Test func skipsEmptyMessages() throws {
    #expect(try ConventionalCommits.parse([commit("  \n")]).isEmpty)
  }

  @Test func groupsTheNotes() throws {
    let commits = [
      commit("feat(cli): add `--json`", sha("1")),
      commit("fix: handle *stars* and [links]", sha("2")),
      commit("perf: faster", sha("3")),
      commit("Update README", sha("4")),
      commit("feat!: drop <html>\n\nBREAKING CHANGE: Swift 6 only.\nUpgrade first.", sha("5")),
      commit("docs: explain", sha("6")),
    ]
    let parsed = try ConventionalCommits.parse(commits)
    let notes = ConventionalCommits.notes(for: parsed)
    #expect(
      notes == """
        ### Breaking Changes

        - Swift 6 only.
          Upgrade first.

        ### Features

        - **cli:** add \\`--json\\` (1111111)
        - drop \\<html\\> (5555555)

        ### Bug Fixes

        - handle \\*stars\\* and \\[links\\] (2222222)

        ### Performance Improvements

        - faster (3333333)

        ### Other Changes

        - Update README (4444444)
        - explain (6666666)
        """)
  }

  @Test func writesNoNotesForNoCommits() {
    #expect(ConventionalCommits.notes(for: []).isEmpty)
  }

  @Test func bumpsByTheReleaseType() {
    #expect(ReleaseType.major.bump == .major)
    #expect(ReleaseType.minor.bump == .minor)
    #expect(ReleaseType.patch.bump == .patch)
  }
}
