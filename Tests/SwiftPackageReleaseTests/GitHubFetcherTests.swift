import Foundation
import Testing

@testable import SwiftPackageRelease

/// Runs the fetcher against a loopback server that stands in for the GitHub API and signed storage.
@Suite struct GitHubFetcherTests {
  private func fetcher(_ server: TestServer, runID: String? = "7") -> GitHubFetcher {
    GitHubFetcher(api: server.url, repository: "o/r", runID: runID, token: { "secret" }, allowsLoopbackHTTP: true)
  }

  private static func artifact(_ id: Int, _ name: String, data: Data, run: Int = 7, expired: Bool = false, digest: Bool = true)
    -> [String: Any]
  {
    var artifact: [String: Any] = [
      "id": id, "name": name, "size_in_bytes": data.count, "expired": expired, "workflow_run": ["id": run],
    ]
    if digest { artifact["digest"] = "sha256:\(SHA256.hex(data))" }
    return artifact
  }

  /// A server with the artifacts of run 7, whose ZIP downloads redirect to `/storage/<id>`.
  private func artifactServer(_ artifacts: [[String: Any]], files: [Int: Data]) throws -> TestServer {
    let pages = stride(from: 0, through: artifacts.count, by: 100).map { start in
      TestServer.Response.json(["total_count": artifacts.count, "artifacts": Array(artifacts.dropFirst(start).prefix(100))])
    }
    return try TestServer { request in
      let path = request.path
      if path.hasPrefix("/repos/o/r/actions/runs/7/artifacts") {
        let page = Int(path.components(separatedBy: "page=").last ?? "1") ?? 1
        return pages[page - 1]
      }
      if path.hasPrefix("/repos/o/r/actions/artifacts/"), let id = Int(path.split(separator: "/")[5]) {
        // Another host, as signed storage is.
        return .redirect("http://localhost:\(request.headers["host"]?.split(separator: ":").last ?? "")/storage/\(id)?sig=abc")
      }
      if path.hasPrefix("/storage/"), let id = Int(path.dropFirst("/storage/".count).prefix { $0.isNumber }), let data = files[id] {
        return .bytes(data)
      }
      return TestServer.Response(status: 404)
    }
  }

  @Test func downloadsMatchingArtifactsOfThisRunWithoutSendingTheTokenToStorage() throws {
    let zip = ZipWriter.archive([.init(path: "tool", data: Data("t".utf8))])
    let server = try artifactServer(
      [Self.artifact(1, "binary-macos", data: zip), Self.artifact(2, "other", data: zip)], files: [1: zip])
    defer { server.stop() }
    let files = try fetcher(server).artifacts { $0.hasPrefix("binary-") }
    #expect(files == [FetchedFile(name: "binary-macos", data: zip)])
    let requests = server.requests
    #expect(
      requests.map(\.path) == [
        "/repos/o/r/actions/runs/7/artifacts?per_page=100&page=1", "/repos/o/r/actions/artifacts/1/zip", "/storage/1?sig=abc",
      ])
    #expect(requests[0].headers["authorization"] == "Bearer secret")
    #expect(requests[1].headers["authorization"] == "Bearer secret")
    #expect(requests[2].headers["authorization"] == nil)
  }

  @Test func readsEveryPage() throws {
    let zip = ZipWriter.archive([.init(path: "a", data: Data("a".utf8))])
    let artifacts = (1...101).map { Self.artifact($0, "a\($0)", data: zip) }
    let server = try artifactServer(artifacts, files: [101: zip])
    defer { server.stop() }
    #expect(try fetcher(server).artifacts { $0 == "a101" }.map(\.name) == ["a101"])
    #expect(server.requests.prefix(2).map(\.path).last == "/repos/o/r/actions/runs/7/artifacts?per_page=100&page=2")
  }

  @Test(arguments: [
    ("otherRun", "The artifact a is not from this run."),
    ("expired", "The artifact a has expired."),
    ("empty", "The artifact a is empty."),
    ("duplicate", "Two artifacts of this run are named a. Upload it with overwrite: true."),
    ("badDigest", "The artifact a does not have the SHA-256 GitHub reports."),
  ])
  func refusesArtifactsItCannotTrust(_ change: String, _ message: String) throws {
    let zip = ZipWriter.archive([.init(path: "a", data: Data("a".utf8))])
    var artifact = Self.artifact(1, "a", data: zip, run: change == "otherRun" ? 8 : 7, expired: change == "expired")
    if change == "empty" { artifact["size_in_bytes"] = 0 }
    if change == "badDigest" { artifact["digest"] = "sha256:\(String(repeating: "0", count: 64))" }
    let artifacts = change == "duplicate" ? [artifact, Self.artifact(2, "a", data: zip)] : [artifact]
    let server = try artifactServer(artifacts, files: [1: zip])
    defer { server.stop() }
    #expect(throws: ReleaseError(message)) { try fetcher(server).artifacts { $0 == "a" } }
  }

  @Test func acceptsAnArtifactWithoutADigest() throws {
    let zip = ZipWriter.archive([.init(path: "a", data: Data("a".utf8))])
    let server = try artifactServer([Self.artifact(1, "a", data: zip, digest: false)], files: [1: zip])
    defer { server.stop() }
    #expect(try fetcher(server).artifacts { _ in true }.count == 1)
  }

  @Test func needsARunForArtifacts() throws {
    let server = try TestServer { _ in TestServer.Response(status: 500) }
    defer { server.stop() }
    #expect(throws: ReleaseError("Artifact downloads need a GitHub Actions run, and GITHUB_RUN_ID is not set.")) {
      try fetcher(server, runID: nil).artifacts { _ in true }
    }
    #expect(server.requests.isEmpty)
  }

  // MARK: Releases

  private func releaseServer(draft: Bool = false, assets: [[String: Any]], files: [Int: Data]) throws -> TestServer {
    let release = TestServer.Response.json(["draft": draft, "assets": assets])
    return try TestServer { request in
      let path = request.path
      if path == "/repos/o/r/releases/tags/release%2F1.0" { return release }
      if path.hasPrefix("/repos/o/r/releases/assets/"), let id = Int(path.split(separator: "/").last ?? "") {
        guard request.headers["accept"] == "application/octet-stream" else { return .json(["id": id]) }
        return .redirect("http://localhost:\(request.headers["host"]?.split(separator: ":").last ?? "")/storage/\(id)")
      }
      if path.hasPrefix("/storage/"), let id = Int(path.dropFirst("/storage/".count)), let data = files[id] { return .bytes(data) }
      return TestServer.Response(status: 404)
    }
  }

  private static func asset(_ id: Int, _ name: String, _ data: Data, digest: Bool = true) -> [String: Any] {
    var asset: [String: Any] = ["id": id, "name": name, "size": data.count, "state": "uploaded"]
    if digest { asset["digest"] = "sha256:\(SHA256.hex(data))" }
    return asset
  }

  @Test func downloadsMatchingAssetsOfAReleaseByTag() throws {
    let a = Data("a".utf8)
    let server = try releaseServer(
      assets: [Self.asset(1, "x-1.0.zip", a), Self.asset(2, "y.zip", a, digest: false)], files: [1: a, 2: a])
    defer { server.stop() }
    #expect(try fetcher(server).releaseAssets(tag: "release/1.0") { $0.hasSuffix(".zip") }.map(\.name) == ["x-1.0.zip", "y.zip"])
    let requests = server.requests
    #expect(requests[0].path == "/repos/o/r/releases/tags/release%2F1.0")
    #expect(requests[1].headers["authorization"] == "Bearer secret")
    #expect(requests[2].path == "/storage/1")
    #expect(requests[2].headers["authorization"] == nil)
  }

  @Test func refusesADraft() throws {
    let server = try releaseServer(draft: true, assets: [], files: [:])
    defer { server.stop() }
    #expect(throws: ReleaseError("The release release/1.0 is a draft.")) {
      try fetcher(server).releaseAssets(tag: "release/1.0") { _ in true }
    }
  }

  @Test func reportsAMissingRelease() throws {
    let server = try releaseServer(assets: [], files: [:])
    defer { server.stop() }
    #expect(throws: ReleaseError("There is no published release with the tag v9.")) {
      try fetcher(server).releaseAssets(tag: "v9") { _ in true }
    }
  }

  @Test func checksTheSizeAndTheDigestOfAnAsset() throws {
    let a = Data("a".utf8)
    var wrongSize = Self.asset(1, "a", a)
    wrongSize["size"] = 2
    wrongSize["digest"] = nil
    var wrongDigest = Self.asset(2, "b", a)
    wrongDigest["digest"] = "sha256:\(String(repeating: "0", count: 64))"
    var notSHA = Self.asset(3, "c", a)
    notSHA["digest"] = "md5:x"
    var pending = Self.asset(4, "d", a)
    pending["state"] = "starter"
    let server = try releaseServer(assets: [wrongSize, wrongDigest, notSHA, pending], files: [1: a, 2: a, 3: a, 4: a])
    defer { server.stop() }
    let fetcher = fetcher(server)
    #expect(throws: ReleaseError("The asset a of the release release/1.0 does not have the size GitHub reports.")) {
      try fetcher.releaseAssets(tag: "release/1.0") { $0 == "a" }
    }
    #expect(throws: ReleaseError("The asset b of the release release/1.0 does not have the SHA-256 GitHub reports.")) {
      try fetcher.releaseAssets(tag: "release/1.0") { $0 == "b" }
    }
    #expect(throws: ReleaseError("The asset c of the release release/1.0 has a digest that is not SHA-256.")) {
      try fetcher.releaseAssets(tag: "release/1.0") { $0 == "c" }
    }
    #expect(throws: ReleaseError("The asset d of the release release/1.0 is not uploaded.")) {
      try fetcher.releaseAssets(tag: "release/1.0") { $0 == "d" }
    }
  }

  // MARK: URLs

  @Test func keepsTheTokenOnlyOnTheSameHost() throws {
    let server = try TestServer { request in
      request.path == "/moved" ? .redirect("/here") : request.path == "/here" ? .bytes(Data("x".utf8)) : TestServer.Response(status: 404)
    }
    defer { server.stop() }
    let release = TestServer.Response.json(["draft": false, "assets": [Self.asset(1, "a", Data("x".utf8))]])
    let api = try TestServer { request in
      if request.path == "/repos/o/r/releases/tags/v1" { return .redirect("/renamed") }
      if request.path == "/renamed" { return release }
      return .redirect("\(server.url.absoluteString)/moved")
    }
    defer { api.stop() }
    #expect(try fetcher(api).releaseAssets(tag: "v1") { _ in true }.map(\.data) == [Data("x".utf8)])
    #expect(api.requests.allSatisfy { $0.headers["authorization"] == "Bearer secret" })
    #expect(server.requests.map(\.path) == ["/moved", "/here"])
    #expect(server.requests.allSatisfy { $0.headers["authorization"] == nil })
    #expect(GitHubFetcher.sameOrigin(URL(string: "https://a.example.com/x")!, URL(string: "https://A.example.com/y")!))
    #expect(!GitHubFetcher.sameOrigin(URL(string: "https://a.example.com/x")!, URL(string: "https://a.example.com:8443/y")!))
    #expect(!GitHubFetcher.sameOrigin(URL(string: "https://a.example.com/x")!, URL(string: "http://a.example.com/y")!))
  }

  @Test func refusesARedirectWithCredentials() throws {
    let server = try TestServer { _ in .redirect("https://user:pass@example.com/file") }
    defer { server.stop() }
    #expect(throws: ReleaseError("Downloads only go to HTTPS URLs without credentials, and https://user:pass@example.com/file is not one."))
    {
      try fetcher(server).file(at: server.url.appendingPathComponent("file"))
    }
  }

  @Test func refusesATooLargeDownloadWithoutALength() throws {
    let server = try TestServer { _ in TestServer.Response(body: Data(count: 4096), withoutLength: true) }
    defer { server.stop() }
    #expect(throws: ReleaseError("The download from 127.0.0.1 is larger than 0 MiB.")) {
      try URLSessionClient().get(server.url, headers: [:], limit: 1024)
    }
  }

  @Test func downloadsAURLWithoutCredentials() throws {
    let server = try TestServer { request in
      request.path == "/file" ? .redirect("/moved") : request.path == "/moved" ? .bytes(Data("x".utf8)) : TestServer.Response(status: 404)
    }
    defer { server.stop() }
    #expect(try fetcher(server).file(at: server.url.appendingPathComponent("file")) == Data("x".utf8))
    #expect(server.requests.allSatisfy { $0.headers["authorization"] == nil })
    #expect(server.requests.map(\.path) == ["/file", "/moved"])
  }

  @Test func stopsAfterFiveRedirects() throws {
    let server = try TestServer { request in .redirect("/\((Int(request.path.dropFirst()) ?? 0) + 1)") }
    defer { server.stop() }
    #expect(throws: ReleaseError("\(server.url.absoluteString)/0 redirected more than 5 times.")) {
      try fetcher(server).file(at: server.url.appendingPathComponent("0"))
    }
    #expect(server.requests.count == 6)
  }

  @Test func refusesARedirectToPlainHTTP() throws {
    let server = try TestServer { _ in .redirect("http://example.com/file") }
    defer { server.stop() }
    #expect(throws: ReleaseError("Downloads only go to HTTPS URLs without credentials, and http://example.com/file is not one.")) {
      try fetcher(server).file(at: server.url.appendingPathComponent("file"))
    }
  }

  @Test func refusesPlainHTTPOutsideTests() throws {
    let fetcher = GitHubFetcher(api: URL(string: "https://api.github.com")!, repository: "o/r", runID: nil, token: { "t" })
    #expect(throws: ReleaseError("Downloads only go to HTTPS URLs without credentials, and http://127.0.0.1:1/x is not one.")) {
      try fetcher.file(at: URL(string: "http://127.0.0.1:1/x")!)
    }
  }

  @Test func reportsAnError() throws {
    let server = try TestServer { _ in TestServer.Response(status: 500) }
    defer { server.stop() }
    #expect(throws: ReleaseError("\(server.url.absoluteString)/file answered with HTTP 500.")) {
      try fetcher(server).file(at: URL(string: server.url.absoluteString + "/file?sig=s")!)
    }
  }

  @Test func refusesATooLargeDownload() throws {
    let server = try TestServer { _ in .bytes(Data(count: 2048)) }
    defer { server.stop() }
    #expect(throws: ReleaseError("The download from 127.0.0.1 is larger than 0 MiB.")) {
      try URLSessionClient().get(server.url, headers: [:], limit: 1024)
    }
  }

  @Test func reportsAServerThatIsNotThere() throws {
    // Nothing listens on port 1.
    let error = thrownError { _ = try URLSessionClient().get(URL(string: "http://127.0.0.1:1/")!, headers: [:], limit: 1024) }
    #expect(error?.message.hasPrefix("The request to 127.0.0.1 failed") == true)
  }

  // MARK: Tokens

  @Test func findsTheToken() throws {
    let runner = RoutedRunner { executable, _ in executable == "gh" ? RoutedRunner.ok("from-gh\n") : nil }
    let root = FileManager.default.temporaryDirectory
    let environments: [([String: String], String)] = [
      (["GH_TOKEN": "a", "GITHUB_TOKEN": "b"], "a"), (["GITHUB_TOKEN": "b"], "b"), ([:], "from-gh"),
    ]
    for (environment, expected) in environments {
      #expect(try GitHubFetcher(repository: "o/r", runner: runner, root: root, environment: environment).token() == expected)
    }
    #expect(runner.calls.map(\.arguments) == [["auth", "token"]])
    let fetcher = GitHubFetcher(
      repository: "o/r", runner: runner, root: root,
      environment: ["GITHUB_API_URL": "https://ghe.example.com/api/v3", "GITHUB_RUN_ID": "7"])
    #expect(fetcher.api.absoluteString == "https://ghe.example.com/api/v3")
    #expect(fetcher.runID == "7")
    #expect(GitHubFetcher(repository: "o/r", runner: runner, root: root, environment: ["GITHUB_RUN_ID": ""]).runID == nil)
    #expect(GitHubFetcher(repository: "o/r", runner: runner, root: root, environment: [:]).api.absoluteString == "https://api.github.com")
    let failing = RoutedRunner { executable, _ in executable == "gh" ? RoutedRunner.failure() : nil }
    #expect(throws: ReleaseError("Downloading from GitHub needs a token in GH_TOKEN or GITHUB_TOKEN, or gh signed in.")) {
      try GitHubFetcher(repository: "o/r", runner: failing, root: root, environment: ["GITHUB_RUN_ID": "7"]).artifacts { _ in true }
    }
  }
}
