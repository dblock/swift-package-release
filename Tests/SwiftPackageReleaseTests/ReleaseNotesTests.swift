import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct GitHubGeneratedNotesTests {
  static let body = """
    ## What's Changed
    * Added a thing by @dev in https://github.com/example/example/pull/2

    **Full Changelog**: https://github.com/example/example/compare/1.2.0...1.3.0
    """

  private let repository = PackageRepository(owner: "example", name: "example")

  private func generate(_ request: ReleaseNotesRequest, result: CommandResult) throws -> (String, RoutedRunner) {
    let runner = RoutedRunner { executable, _ in executable == "gh" ? result : nil }
    let notes = GitHubGeneratedNotes(runner: runner, root: FileManager.default.temporaryDirectory, repository: repository)
    return (try notes.notes(for: request), runner)
  }

  @Test func asksForTheNotesBetweenThePreviousTagAndTheSourceCommit() throws {
    let request = ReleaseNotesRequest(
      version: Version(major: 1, minor: 3, patch: 0), tag: "v1.3.0", commit: String(repeating: "b", count: 40), previousTag: "v1.2.0")
    let (notes, runner) = try generate(request, result: RoutedRunner.ok(Self.body))
    // The text is kept as GitHub wrote it, including the comparison link.
    #expect(notes == Self.body)
    #expect(
      runner.calls.map(\.arguments) == [
        [
          "api", "--method", "POST", "repos/example/example/releases/generate-notes", "-f", "tag_name=v1.3.0", "-f",
          "target_commitish=\(String(repeating: "b", count: 40))", "-f", "previous_tag_name=v1.2.0", "--jq", ".body",
        ]
      ])
  }

  @Test func letsGitHubChooseTheBaselineWithoutAPreviousTag() throws {
    let request = ReleaseNotesRequest(version: Version(major: 1, minor: 0, patch: 0), tag: "1.0.0", commit: "abc", previousTag: nil)
    let (_, runner) = try generate(request, result: RoutedRunner.ok(Self.body))
    #expect(runner.calls.count == 1)
    #expect(!runner.calls[0].arguments.contains { $0.hasPrefix("previous_tag_name=") })
    #expect(runner.calls[0].arguments.contains("tag_name=1.0.0"))
    #expect(runner.calls[0].arguments.contains("target_commitish=abc"))
  }

  @Test(arguments: [
    "",
    "\n\n",
    "**Full Changelog**: https://github.com/example/example/compare/1.2.0...1.3.0",
    "## What's Changed\n\n\n**Full Changelog**: https://github.com/example/example/commits/1.3.0",
    "<!-- Release notes generated using configuration in .github/release.yml at master -->\n\n**Full Changelog**: https://github.com/example/example/commits/1.3.0",
    "<!-- An unterminated comment\n* that hides everything",
  ])
  func rejectsNotesWithoutEntries(_ body: String) throws {
    let request = ReleaseNotesRequest(version: Version(major: 1, minor: 3, patch: 0), tag: "1.3.0", commit: "abc", previousTag: "1.2.0")
    let error = thrownError { _ = try generate(request, result: RoutedRunner.ok(body)) }
    #expect(
      error
        == ReleaseError("GitHub generated empty release notes for 1.3.0. Merge a pull request first, or give the notes in a changelog."))
  }

  @Test func keepsEntriesAroundAComment() throws {
    #expect(GitHubGeneratedNotes.hasEntries("<!-- generated -->\n* Fixed it by @dev"))
    #expect(GitHubGeneratedNotes.hasEntries("## New Contributors\n* @dev made their first contribution"))
  }

  @Test func reportsAFailedRequest() throws {
    let request = ReleaseNotesRequest(version: Version(major: 1, minor: 3, patch: 0), tag: "1.3.0", commit: "abc", previousTag: nil)
    let error = thrownError { _ = try generate(request, result: RoutedRunner.failure("HTTP 403: Resource not accessible by integration")) }
    #expect(error?.message.hasPrefix("GitHub could not generate the release notes. gh api --method POST") == true)
    #expect(error?.message.hasSuffix("HTTP 403: Resource not accessible by integration") == true)
  }
}
