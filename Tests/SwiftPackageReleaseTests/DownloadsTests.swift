import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct DownloadsTests {
  static let sha256 = String(repeating: "a", count: 64)

  private func decode(_ json: String) throws -> [any Download] {
    try JSONDecoder().decode([AnyDownload].self, from: Data(json.utf8)).map(\.download)
  }

  // MARK: Entries

  @Test func readsEachKindOfEntry() throws {
    let downloads = try decode(
      """
      [
        { "artifact": "binary-*", "into": ".build/artifacts" },
        { "release": "v1.2.0", "asset": "x-*.zip", "into": ".build/previous" },
        { "url": "https://example.com/tools/signer-2.1.tar.gz?x=1", "sha256": "\(String(repeating: "A", count: 64))", "into": ".build/tools" },
        { "url": "https://example.com/download", "sha256": "\(Self.sha256)", "name": "tool.zip", "into": ".build/tools" }
      ]
      """)
    #expect(downloads[0] as? ArtifactDownload == ArtifactDownload(name: "binary-*", into: ".build/artifacts"))
    #expect(downloads[1] as? ReleaseAssetDownload == ReleaseAssetDownload(tag: "v1.2.0", name: "x-*.zip", into: ".build/previous"))
    #expect(
      downloads[2] as? URLDownload
        == URLDownload(
          url: URL(string: "https://example.com/tools/signer-2.1.tar.gz?x=1")!, sha256: Self.sha256, name: "signer-2.1.tar.gz",
          into: ".build/tools"))
    #expect(
      downloads[3] as? URLDownload
        == URLDownload(url: URL(string: "https://example.com/download")!, sha256: Self.sha256, name: "tool.zip", into: ".build/tools"))
  }

  @Test func comparesDownloadsOfEachKind() {
    let artifact = ArtifactDownload(name: "a", into: ".build/a")
    #expect(artifact.isEqual(to: ArtifactDownload(name: "a", into: ".build/a")))
    #expect(!artifact.isEqual(to: ArtifactDownload(name: "a", into: ".build/b")))
    #expect(!artifact.isEqual(to: ReleaseAssetDownload(tag: "v1", name: "a", into: ".build/a")))
    var configuration = Configuration()
    configuration.download = [artifact]
    var other = configuration
    #expect(configuration == other)
    other.download = [ReleaseAssetDownload(tag: "v1", name: "a", into: ".build/a")]
    #expect(configuration != other)
    other.download = [artifact, artifact]
    #expect(configuration != other)
    other.download = [artifact]
    other.assets = ["x"]
    #expect(configuration != other)
  }

  @Test func decodesOneKindOnlyFromItsOwnKeys() {
    let json = Data(#"{ "url": "https://example.com/a", "into": "x" }"#.utf8)
    #expect(throws: ReleaseError("Invalid spr.json: an artifact download takes only \"artifact\" and \"into\".")) {
      try JSONDecoder().decode(ArtifactDownload.self, from: json)
    }
  }

  @Test(arguments: [
    (#"{ "artifact": "a" }"#, "each download needs \"into\"."),
    (#"{ "artifact": "a", "into": "" }"#, "each download needs \"into\"."),
    (#"{ "artifact": "a", "into": "/abs" }"#, "the download directory \"/abs\" must be relative"),
    (#"{ "artifact": "a", "into": "x/../y" }"#, "the download directory \"x/../y\" must be relative"),
    (#"{ "artifact": "a", "into": ".git/x" }"#, "the download directory \".git/x\" must be relative"),
    (#"{ "artifact": "a", "into": "x//y" }"#, "the download directory \"x//y\" must be relative"),
    (#"{}"#, "each download needs \"into\"."),
    (#"{ "artifact": "a", "url": "https://example.com/a", "into": "/abs" }"#, "the download directory \"/abs\" must be relative"),
    (#"{ "into": "x" }"#, "each download takes exactly one of"),
    (#"{ "artifact": "a", "url": "https://example.com/a", "into": "x" }"#, "each download takes exactly one of"),
    (#"{ "artifact": "a", "asset": "b", "into": "x" }"#, "an artifact download takes only"),
    (#"{ "artifact": "", "into": "x" }"#, "a download's \"artifact\" is empty."),
    (#"{ "artifact": "a[", "into": "x" }"#, "The glob \"a[\" has a [ without a closing ]."),
    (#"{ "artifact": "a", "into": "x", "bogus": 1 }"#, "a download has an unknown key \"bogus\"."),
    (#"{ "release": "v1", "into": "x" }"#, "a release download needs \"asset\"."),
    (#"{ "release": "", "asset": "a", "into": "x" }"#, "a download's \"release\" must be a tag."),
    (#"{ "release": "v1", "asset": "a", "sha256": "x", "into": "x" }"#, "a release download takes only"),
    (#"{ "url": "http://example.com/a", "sha256": "SHA", "into": "x" }"#, "a download's \"url\" must be an HTTPS URL"),
    (#"{ "url": "https://user:pass@example.com/a", "sha256": "SHA", "into": "x" }"#, "a download's \"url\" must be an HTTPS URL"),
    (#"{ "url": "https://example.com/a#x", "sha256": "SHA", "into": "x" }"#, "a download's \"url\" must be an HTTPS URL"),
    (#"{ "url": "not a url", "sha256": "SHA", "into": "x" }"#, "a download's \"url\" must be an HTTPS URL"),
    (#"{ "url": "https://example.com/a", "into": "x" }"#, "a URL download needs \"sha256\""),
    (#"{ "url": "https://example.com/a", "sha256": "abc", "into": "x" }"#, "a URL download needs \"sha256\""),
    (#"{ "url": "https://example.com/", "sha256": "SHA", "into": "x" }"#, "a URL download needs a file name."),
    (#"{ "url": "https://example.com/a", "sha256": "SHA", "name": "a/b", "into": "x" }"#, "a URL download needs a file name."),
    (#"{ "url": "https://example.com/a", "sha256": "SHA", "asset": "a", "into": "x" }"#, "a URL download takes only"),
  ])
  func rejectsMisuse(_ json: String, _ message: String) {
    let json = json.replacingOccurrences(of: "SHA", with: Self.sha256)
    let error = thrownError { _ = try decode("[\(json)]") }
    #expect(error?.message.hasPrefix("Invalid spr.json: \(message)") == true, "\(String(describing: error))")
  }

  @Test(arguments: [
    (#"{ "download": [{ "artifact": "a", "into": ".build/a" }] }"#, "Invalid spr.json: download needs assets."),
    (
      #"{ "assets": ["a"], "artifact-check-command": ["true"], "download": [] }"#,
      "Invalid spr.json: assets need a package-command or a download."
    ),
  ])
  func needsAssets(_ json: String, _ message: String) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-config-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try json.write(to: directory.appendingPathComponent(Configuration.fileName), atomically: true, encoding: .utf8)
    #expect(throws: ReleaseError(message)) { try Configuration.load(from: directory) }
  }

  @Test func makesThePackageCommandOptional() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-config-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try #"{ "assets": ["a"], "artifact-check-command": ["true"], "download": [{ "artifact": "a", "into": ".build/a" }] }"#.write(
      to: directory.appendingPathComponent(Configuration.fileName), atomically: true, encoding: .utf8)
    let configuration = try Configuration.load(from: directory)
    #expect(configuration.packageCommand == nil)
    #expect(configuration.download.map { $0 as? ArtifactDownload } == [ArtifactDownload(name: "a", into: ".build/a")])
  }

  // MARK: Directories

  private func repository(ignore: String = ".build/\n") throws -> TestRepository {
    try TestRepository(files: [".gitignore": ignore])
  }

  private func run(_ downloads: [any Download], in repository: TestRepository, fetcher: FakeFetcher = FakeFetcher()) throws {
    try Downloads.run(downloads, root: repository.work, fetcher: fetcher, runner: ProcessRunner())
  }

  @Test func checksEveryDirectoryBeforeFetchingAnything() throws {
    let repository = try repository()
    defer { repository.remove() }
    try repository.write("tracked/file", "x")
    let fetcher = FakeFetcher()
    let downloads: [any Download] = [
      URLDownload(url: URL(string: "https://example.com/a")!, sha256: Self.sha256, name: "a", into: ".build/a"),
      ArtifactDownload(name: "x", into: "tracked"),
    ]
    #expect(throws: ReleaseError("The download directory tracked must be ignored by Git, such as one under .build.")) {
      try run(downloads, in: repository, fetcher: fetcher)
    }
    #expect(fetcher.calls.isEmpty)
  }

  @Test func refusesADirectoryThatIsNotEmpty() throws {
    let repository = try repository()
    defer { repository.remove() }
    try repository.write(".build/a/old", "x")
    #expect(throws: ReleaseError("The download directory .build/a must be empty or absent. Remove it to retry a failed download.")) {
      try run([ArtifactDownload(name: "x", into: ".build/a")], in: repository)
    }
  }

  @Test func refusesAPathThroughAFileOrALink() throws {
    let repository = try repository()
    defer { repository.remove() }
    try repository.write(".build/file", "x")
    #expect(throws: ReleaseError("The download directory .build/file/a must not pass through a file or a symbolic link.")) {
      try run([ArtifactDownload(name: "x", into: ".build/file/a")], in: repository)
    }
    try FileManager.default.createSymbolicLink(
      atPath: repository.work.appendingPathComponent(".build/link").path, withDestinationPath: repository.directory.path)
    #expect(throws: ReleaseError("The download directory .build/link must not pass through a file or a symbolic link.")) {
      try run([ArtifactDownload(name: "x", into: ".build/link")], in: repository)
    }
  }

  @Test func acceptsADirectoryOnlyPatternBeforeTheDirectoryExists() throws {
    let repository = try repository(ignore: "/dist/\n")
    defer { repository.remove() }
    let fetcher = FakeFetcher()
    fetcher.urlData = Data("x".utf8)
    try run(
      [URLDownload(url: URL(string: "https://example.com/a")!, sha256: SHA256.hex(Data("x".utf8)), name: "a", into: "dist/tools")],
      in: repository, fetcher: fetcher)
    #expect(try repository.read("dist/tools/a") == "x")
    #expect(try repository.git.isClean())
  }

  // MARK: Downloading

  @Test func extractsArtifactsAndWritesFiles() throws {
    let repository = try repository()
    defer { repository.remove() }
    let fetcher = FakeFetcher()
    fetcher.artifactFiles = [
      FetchedFile(
        name: "binary-macos",
        data: ZipWriter.archive([.init(path: "macos/", mode: 0o040755), .init(path: "macos/tool", data: Data("mac".utf8))])),
      FetchedFile(name: "binary-linux", data: ZipWriter.archive([.init(path: "linux/tool", data: Data("linux".utf8))])),
      FetchedFile(name: "other", data: Data()),
    ]
    fetcher.releaseFiles = [FetchedFile(name: "x-1.0.zip", data: Data("old".utf8)), FetchedFile(name: "y.zip", data: Data())]
    let capture = Capture()
    try Downloads.run(
      [
        ArtifactDownload(name: "binary-*", into: ".build/bin"),
        ReleaseAssetDownload(tag: "v1.0", name: "x-1.0.zip", into: ".build/previous"),
      ], root: repository.work, fetcher: fetcher, runner: ProcessRunner(), report: capture.reporter)
    #expect(try repository.read(".build/bin/macos/tool") == "mac")
    #expect(try repository.read(".build/bin/linux/tool") == "linux")
    #expect(try repository.read(".build/previous/x-1.0.zip") == "old")
    #expect(!FileManager.default.fileExists(atPath: repository.work.appendingPathComponent(".build/previous/y.zip").path))
    #expect(fetcher.calls == ["artifacts", "release v1.0"])
    #expect(
      capture.lines == [
        "Downloaded the artifact binary-macos into .build/bin.", "Downloaded the artifact binary-linux into .build/bin.",
        "Downloaded x-1.0.zip of the release v1.0 into .build/previous.",
      ])
  }

  @Test func matchesAnExactNameLiterally() throws {
    let repository = try repository()
    defer { repository.remove() }
    let fetcher = FakeFetcher()
    fetcher.releaseFiles = [FetchedFile(name: "a.zip", data: Data("a".utf8))]
    #expect(throws: ReleaseError("No asset of the release v1 matches a.zi.")) {
      try run([ReleaseAssetDownload(tag: "v1", name: "a.zi", into: ".build/a")], in: repository, fetcher: fetcher)
    }
  }

  @Test func needsAMatch() throws {
    let repository = try repository()
    defer { repository.remove() }
    #expect(throws: ReleaseError("No artifact of this run matches binary-*.")) {
      try run([ArtifactDownload(name: "binary-*", into: ".build/a")], in: repository)
    }
  }

  @Test func refusesTwoDownloadsOfTheSamePath() throws {
    let repository = try repository()
    defer { repository.remove() }
    let fetcher = FakeFetcher()
    fetcher.artifactFiles = [
      FetchedFile(name: "a", data: ZipWriter.archive([.init(path: "tool", data: Data("a".utf8))])),
      FetchedFile(name: "b", data: ZipWriter.archive([.init(path: "tool", data: Data("b".utf8))])),
    ]
    #expect(throws: ReleaseError("Two downloads write .build/bin/tool.")) {
      try run([ArtifactDownload(name: "*", into: ".build/bin")], in: repository, fetcher: fetcher)
    }

    let other = try self.repository()
    defer { other.remove() }
    fetcher.urlData = Data("x".utf8)
    fetcher.releaseFiles = [FetchedFile(name: "x", data: Data("y".utf8))]
    #expect(throws: ReleaseError("Two downloads write .build/a/x.")) {
      try run(
        [
          URLDownload(url: URL(string: "https://example.com/x")!, sha256: SHA256.hex(Data("x".utf8)), name: "x", into: ".build/a"),
          ReleaseAssetDownload(tag: "v1", name: "x", into: ".build/a"),
        ], in: other, fetcher: fetcher)
    }
  }

  @Test func refusesUnsafeArtifactEntries() throws {
    let repository = try repository()
    defer { repository.remove() }
    let fetcher = FakeFetcher()
    fetcher.artifactFiles = [FetchedFile(name: "a", data: ZipWriter.archive([.init(path: "../escape", data: Data("a".utf8))]))]
    #expect(throws: ReleaseError("The artifact a has an unsafe path, ../escape.")) {
      try run([ArtifactDownload(name: "a", into: ".build/a")], in: repository, fetcher: fetcher)
    }
    let other = try self.repository()
    defer { other.remove() }
    fetcher.artifactFiles = [
      FetchedFile(name: "a", data: ZipWriter.archive([.init(path: "link", data: Data("/etc".utf8), mode: 0o120777)]))
    ]
    #expect(throws: ReleaseError("The artifact a has an entry that is not a regular file, link.")) {
      try run([ArtifactDownload(name: "a", into: ".build/a")], in: other, fetcher: fetcher)
    }
    #expect(!FileManager.default.fileExists(atPath: other.work.appendingPathComponent(".build/a/link").path))
  }

  @Test func refusesAnArtifactThatExpandsTooMuch() throws {
    let repository = try repository()
    defer { repository.remove() }
    var data = ZipWriter.archive([.init(path: "big", data: Data("a".utf8))])
    // The uncompressed size in the central directory, after the local header, the name, and the file.
    let central = 30 + 3 + 1
    for index in 24..<28 { data[central + index] = 0x7F }
    let fetcher = FakeFetcher()
    fetcher.artifactFiles = [FetchedFile(name: "a", data: data)]
    #expect(throws: ReleaseError("The artifact a expands to more than 1024 MiB.")) {
      try run([ArtifactDownload(name: "a", into: ".build/a")], in: repository, fetcher: fetcher)
    }
  }

  @Test func refusesAFileWithAnotherSHA256() throws {
    let repository = try repository()
    defer { repository.remove() }
    let fetcher = FakeFetcher()
    fetcher.urlData = Data("tampered".utf8)
    #expect(throws: ReleaseError("The download tool does not have the SHA-256 in spr.json.")) {
      try run(
        [URLDownload(url: URL(string: "https://example.com/tool")!, sha256: Self.sha256, name: "tool", into: ".build/a")],
        in: repository, fetcher: fetcher)
    }
    #expect(!FileManager.default.fileExists(atPath: repository.work.appendingPathComponent(".build/a/tool").path))
  }

  @Test func refusesAnAssetWithAnUnsafeName() throws {
    let repository = try repository()
    defer { repository.remove() }
    let fetcher = FakeFetcher()
    fetcher.releaseFiles = [FetchedFile(name: "..", data: Data())]
    #expect(throws: ReleaseError("The release v1 has an asset with an unsafe name.")) {
      try run([ReleaseAssetDownload(tag: "v1", name: "*", into: ".build/a")], in: repository, fetcher: fetcher)
    }
  }

  @Test func reportsAnArchiveUnzipCannotRead() throws {
    let repository = try repository()
    defer { repository.remove() }
    var data = ZipWriter.archive([.init(path: "a", data: Data("a".utf8))])
    // Break the local header's signature, which the listing does not read.
    data[0] = 0
    let fetcher = FakeFetcher()
    fetcher.artifactFiles = [FetchedFile(name: "a", data: data)]
    let error = thrownError { try run([ArtifactDownload(name: "a", into: ".build/a")], in: repository, fetcher: fetcher) }
    #expect(error?.message.hasPrefix("Cannot extract the artifact a.") == true, "\(String(describing: error))")
  }

  // MARK: Releasing

  static let configuration = """
    {
      "artifact-check-command": ["test", "-f", "{artifact-directory}/tool"],
      "assets": [".build/downloads/**"],
      "download": [{ "artifact": "binary-*", "into": ".build/downloads" }]
    }
    """

  @Test func attachesDownloadedFilesWithoutAPackageCommand() throws {
    let repository = try TestRepository(files: [".gitignore": ".build/\n"], configuration: Self.configuration)
    defer { repository.remove() }
    let fetcher = FakeFetcher()
    fetcher.artifactFiles = [FetchedFile(name: "binary-linux", data: ZipWriter.archive([.init(path: "bin/tool", data: Data("t".utf8))]))]
    let host = FakeHost()
    let capture = Capture()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: host,
      fetcher: fetcher, report: capture.reporter)
    try workflow.run(bump: nil, date: "2026/12/15", dryRun: false)
    #expect(host.uploads == ["tool", "remote-1.3.0.assets.json"])
    #expect(capture.text.contains("Downloaded the artifact binary-linux into .build/downloads."))
    #expect(try repository.git.isClean())
  }

  @Test func checksTheDirectoriesBeforeChangingAnything() throws {
    let repository = try TestRepository(files: [".gitignore": ".build/\n"], configuration: Self.configuration)
    defer { repository.remove() }
    try repository.write(".build/downloads/old", "x")
    let fetcher = FakeFetcher()
    let workflow = ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: ProcessRunner(), host: FakeHost(),
      fetcher: fetcher)
    #expect(
      throws: ReleaseError("The download directory .build/downloads must be empty or absent. Remove it to retry a failed download.")
    ) { try workflow.run(bump: nil, date: "2026/12/15", dryRun: true) }
    #expect(fetcher.calls.isEmpty)
  }

  @Test func needsAFetcher() throws {
    let repository = try TestRepository(files: [".gitignore": ".build/\n"], configuration: Self.configuration)
    defer { repository.remove() }
    #expect(throws: ReleaseError("spr.json has downloads but there is nothing to fetch them.")) {
      try repository.workflow().run(bump: nil, date: "2026/12/15", dryRun: true)
    }
  }

  /// Releases through the command line entry point, with every kind of download served by a loopback stand-in for GitHub and the web,
  /// and `gh` answered by a stand-in that keeps the attached assets.
  @Test func releasesWithDownloadsThroughTheCommandLine() throws {
    let zip = ZipWriter.archive([.init(path: "macos/tool", data: Data("mac".utf8))])
    let previous = Data("previous".utf8)
    let signer = Data("signer".utf8)
    let listing = TestServer.Response.json([
      "total_count": 1,
      "artifacts": [
        [
          "id": 1, "name": "binary-macos", "size_in_bytes": zip.count, "expired": false, "workflow_run": ["id": 7],
          "digest": "sha256:\(SHA256.hex(zip))",
        ]
      ],
    ])
    let release = TestServer.Response.json([
      "draft": false, "assets": [["id": 2, "name": "widget-1.2.0.zip", "size": previous.count, "state": "uploaded"]],
    ])
    let server = try TestServer { request in
      switch request.path {
      case "/repos/example/example/actions/runs/7/artifacts?per_page=100&page=1": return listing
      case "/repos/example/example/actions/artifacts/1/zip":
        return .redirect("http://localhost:\(request.headers["host"]?.split(separator: ":").last ?? "")/storage/zip")
      case "/storage/zip": return .bytes(zip)
      case "/repos/example/example/releases/tags/1.2.0": return release
      case "/repos/example/example/releases/assets/2": return .bytes(previous)
      case "/tools/signer": return .bytes(signer)
      default: return TestServer.Response(status: 404)
      }
    }
    defer { server.stop() }
    let repository = try TestRepository(
      files: [".gitignore": ".build/\n"],
      configuration: """
        {
          "package-command": ["sh", "-c", "cd .build/in && tar -cf ../tool-{release-version}.tar macos"],
          "artifact-check-command": ["test", "-f", "{artifact-directory}/widget-1.2.0.zip"],
          "assets": [".build/*.tar", ".build/previous/*", ".build/tools/signer"],
          "download": [
            { "artifact": "binary-*", "into": ".build/in" },
            { "release": "1.2.0", "asset": "widget-*.zip", "into": ".build/previous" },
            { "url": "https://example.com/tools/signer", "sha256": "\(SHA256.hex(signer))", "into": ".build/tools" }
          ]
        }
        """)
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let hosted = ReleaseHostTests.Hosted()
    let runner = RoutedRunner { executable, arguments in
      guard executable == "gh" else { return nil }
      if arguments.first == "api" { return RoutedRunner.ok(hosted.json()) }
      if arguments.starts(with: ["release", "upload"]) {
        let url = URL(fileURLWithPath: arguments[3])
        hosted.add(url.lastPathComponent, try! Data(contentsOf: url))
      }
      return RoutedRunner.ok()
    }
    // The configured URL is HTTPS, and the stand-in serves its path over loopback HTTP.
    let base = server.url
    let web = GitHubFetcher(
      api: base, repository: "example/example", runID: "7", token: { "secret" }, client: RewritingClient(base: base),
      allowsLoopbackHTTP: true)
    let output = Capture()
    let errors = Capture()
    let status = CLI.run(
      arguments: ["release"], directory: repository.work, runner: runner, environment: [:], fetcher: web, output: output.reporter,
      errorOutput: errors.reporter)
    #expect(status == 0, "\(errors.text)")
    #expect(hosted.assets.map { $0["name"] as? String } == ["widget-1.2.0.zip", "tool-1.3.0.tar", "signer", "example-1.3.0.assets.json"])
    #expect(output.text.contains("Downloaded signer into .build/tools."))
    #expect(server.requests.first { $0.path == "/storage/zip" }?.headers["authorization"] == nil)
    #expect(server.requests.first { $0.path == "/tools/signer" }?.headers["authorization"] == nil)
  }
}

/// Sends requests for `https://example.com` to a loopback server instead, so a configured HTTPS URL can be served in a test.
struct RewritingClient: HTTPClient {
  let base: URL

  func get(_ url: URL, headers: [String: String], limit: Int) throws -> HTTPResponse {
    var target = url
    if url.host == "example.com", var components = URLComponents(url: base, resolvingAgainstBaseURL: false) {
      components.path = url.path
      target = components.url!
    }
    return try URLSessionClient().get(target, headers: headers, limit: limit)
  }
}
