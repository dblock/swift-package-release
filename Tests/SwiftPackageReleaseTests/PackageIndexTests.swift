import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct PackageIndexTests {
  let repository = PackageRepository(owner: "example", name: "example")
  let root = FileManager.default.temporaryDirectory

  // MARK: Repositories

  @Test(arguments: [
    "https://github.com/example/example.git", "https://github.com/example/example", "http://github.com/example/example.git",
    "git@github.com:example/example.git", "git@github.com:example/example", "ssh://git@github.com/example/example.git",
    "git://github.com/example/example.git",
    "  https://github.com/example/example.git\n",
  ])
  func readsGitHubURLs(_ url: String) {
    #expect(PackageRepository(remoteURL: url) == repository)
  }

  @Test(arguments: [
    "", "/tmp/remote.git", "https://gitlab.com/example/example.git", "https://github.com/example",
    "https://github.com/example/example/extra",
    "https://github.com//example.git", "https://github.com/example/.git", "git@github.com:example",
  ])
  func rejectsOtherURLs(_ url: String) {
    #expect(PackageRepository(remoteURL: url) == nil)
  }

  @Test func buildsTheURLsTheIndexUses() {
    #expect(repository.cloneURL == "https://github.com/example/example.git")
    #expect(repository.pageURL == "https://swiftpackageindex.com/example/example")
  }

  @Test func buildsAPrefilledFormLink() {
    #expect(
      repository.submissionURL
        == "https://github.com/SwiftPackageIndex/PackageList/issues/new?template=add_package.yml&title=Add%20example&list=https://github.com/example/example.git"
    )
  }

  @Test func comparesEquivalentSpellings() {
    let spellings = [
      "https://github.com/Example/Example.git", "http://github.com/example/example", "https://github.com/example/example/",
      "git://github.com/example/example.git",
    ]
    for spelling in spellings {
      #expect(SwiftPackageIndexClient.normalized(spelling) == "github.com/example/example")
    }
  }

  // MARK: Status

  private func client(_ runner: RoutedRunner) -> SwiftPackageIndexClient {
    SwiftPackageIndexClient(runner: runner, root: root, attempts: 2, interval: 0)
  }

  private func statusRunner(page: String = "404", list: String = "[]", existing: String = "") -> RoutedRunner {
    RoutedRunner { executable, arguments in
      if executable == "curl", arguments.contains("--write-out") { return RoutedRunner.ok(page) }
      if executable == "curl" { return RoutedRunner.ok(list) }
      if executable == "gh", arguments.first == "issue" { return RoutedRunner.ok(existing) }
      return nil
    }
  }

  @Test func recognizesAnIndexedPackage() throws {
    let runner = statusRunner(page: "200")
    #expect(try client(runner).status(of: repository) == .indexed)
    #expect(runner.calls.count == 1)
    #expect(runner.calls[0].arguments.last == "https://swiftpackageindex.com/example/example")
  }

  @Test func recognizesAListedPackage() throws {
    let runner = statusRunner(list: #"["https://github.com/other/other.git", "https://github.com/Example/Example"]"#)
    #expect(try client(runner).status(of: repository) == .listed)
  }

  @Test func recognizesAnOpenRequest() throws {
    let runner = statusRunner(existing: "https://github.com/SwiftPackageIndex/PackageList/issues/7")
    #expect(try client(runner).status(of: repository) == .submitted("https://github.com/SwiftPackageIndex/PackageList/issues/7"))
    let search = try #require(runner.calls.last)
    #expect(search.arguments.contains("SwiftPackageIndex/PackageList"))
    #expect(search.arguments.contains("\"https://github.com/example/example.git\" in:body"))
  }

  @Test func recognizesAnUnknownPackage() throws {
    #expect(try client(statusRunner()).status(of: repository) == .unknown)
  }

  @Test func rejectsAnInvalidPackageList() {
    #expect(throws: ReleaseError("The Swift Package Index package list is not valid JSON.")) {
      try client(statusRunner(list: "<html>")).status(of: repository)
    }
  }

  @Test func reportsAFailedLookup() {
    let runner = RoutedRunner { _, _ in RoutedRunner.failure("offline") }
    #expect(throws: ReleaseError.self) { try client(runner).status(of: repository) }
  }

  @Test(arguments: [("1.3.0", true), ("1.3", false), ("1.4.0", false)])
  func findsTheReleaseOnThePackagePage(_ tag: String, _ shown: Bool) throws {
    let page = #"<a href="https://github.com/Example/Example/releases/tag/1.3.0"><span>1.3.0</span></a>"#
    let client = client(RoutedRunner { executable, _ in executable == "curl" ? RoutedRunner.ok(page) : nil })
    #expect(try client.shows(tag: tag, of: repository) == shown)
  }

  @Test func reportsAPackagePageThatCannotBeRead() {
    let runner = RoutedRunner { _, _ in RoutedRunner.failure("offline") }
    #expect(throws: ReleaseError.self) { try client(runner).shows(tag: "1.3.0", of: repository) }
  }

  // MARK: Submission

  private func submitRunner(
    label: Bool = true, create: Bool = true, reply: Bool = true, url: String = "https://github.com/SwiftPackageIndex/PackageList/issues/9\n"
  ) -> RoutedRunner {
    RoutedRunner { executable, arguments in
      guard executable == "gh" else { return nil }
      if arguments.starts(with: ["issue", "create"]) {
        if arguments.contains("--label") && !label { return RoutedRunner.failure("could not add label") }
        return create ? RoutedRunner.ok(url) : RoutedRunner.failure("no access")
      }
      if arguments.starts(with: ["issue", "view"]) {
        return RoutedRunner.ok(reply ? "Thank you for your submission. An automated check is validating it." : "")
      }
      return nil
    }
  }

  @Test func submitsWithTheFormBodyAndLabel() throws {
    let runner = submitRunner()
    let submission = try client(runner).submit(repository)
    #expect(submission == PackageSubmission(url: "https://github.com/SwiftPackageIndex/PackageList/issues/9", acknowledged: true))
    let create = try #require(runner.calls.first)
    #expect(create.arguments.starts(with: ["issue", "create", "--repo", "SwiftPackageIndex/PackageList", "--title", "Add example"]))
    #expect(create.arguments.suffix(2) == ["--label", "Add Package"])
    #expect(create.body == "### New Packages\n\nhttps://github.com/example/example.git")
    let path = try #require(create.arguments[create.arguments.firstIndex(of: "--body-file")! + 1] as String?)
    #expect(!FileManager.default.fileExists(atPath: path))
    #expect(runner.calls.count == 2)
  }

  @Test func submitsWithoutTheLabelWhenItIsRefused() throws {
    let runner = submitRunner(label: false)
    _ = try client(runner).submit(repository)
    let creates = runner.calls.filter { $0.arguments.starts(with: ["issue", "create"]) }
    #expect(creates.count == 2)
    #expect(creates[0].arguments.contains("--label"))
    #expect(!creates[1].arguments.contains("--label"))
  }

  @Test func reportsAnUnacknowledgedSubmission() throws {
    let runner = submitRunner(reply: false)
    let submission = try client(runner).submit(repository)
    #expect(!submission.acknowledged)
    #expect(runner.calls.filter { $0.arguments.starts(with: ["issue", "view"]) }.count == 2)
  }

  @Test func reportsAFailedSubmission() {
    #expect(throws: ReleaseError("Could not open the request to list https://github.com/example/example.git: no access")) {
      try client(submitRunner(create: false)).submit(repository)
    }
  }

  @Test func rejectsAnIssueWithoutAURL() {
    #expect(throws: ReleaseError.self) { try client(submitRunner(url: "created")).submit(repository) }
  }
}
