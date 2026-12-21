import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Fetches downloads from GitHub's API and from HTTPS URLs. The token goes only to the API, never to the signed storage locations it
/// redirects to, and never to a `url` download.
public struct GitHubFetcher: Fetcher {
  /// The API, `GITHUB_API_URL` in Actions, which is `https://api.github.com` on github.com.
  public let api: URL
  /// The repository as `owner/name`.
  public let repository: String
  /// The current GitHub Actions run, `GITHUB_RUN_ID`, which artifact downloads need.
  public let runID: String?
  let token: @Sendable () throws -> String
  private let client: HTTPClient
  private let allowsLoopbackHTTP: Bool

  /// A fetcher for the repository, with the API and the run from the environment of a GitHub Actions job. The token is `GH_TOKEN`,
  /// then `GITHUB_TOKEN`, then `gh auth token`, and is looked up only when a download needs it.
  public init(repository: String, runner: CommandRunner, root: URL, environment: [String: String] = ProcessInfo.processInfo.environment) {
    self.init(
      api: environment["GITHUB_API_URL"].flatMap { $0.isEmpty ? nil : URL(string: $0) } ?? URL(string: "https://api.github.com")!,
      repository: repository,
      runID: environment["GITHUB_RUN_ID"].flatMap { $0.isEmpty ? nil : $0 },
      token: {
        for name in ["GH_TOKEN", "GITHUB_TOKEN"] {
          if let token = environment[name], !token.isEmpty { return token }
        }
        do {
          return try runner.output("gh", ["auth", "token"], in: root)
        } catch {
          throw ReleaseError("Downloading from GitHub needs a token in GH_TOKEN or GITHUB_TOKEN, or gh signed in.")
        }
      })
  }

  init(
    api: URL, repository: String, runID: String?, token: @escaping @Sendable () throws -> String, client: HTTPClient = URLSessionClient(),
    allowsLoopbackHTTP: Bool = false
  ) {
    self.api = api
    self.repository = repository
    self.runID = runID
    self.token = token
    self.client = client
    self.allowsLoopbackHTTP = allowsLoopbackHTTP
  }

  private struct Artifact: Decodable {
    struct Run: Decodable { let id: Int }
    let id: Int
    let name: String
    let sizeInBytes: Int
    let expired: Bool
    let digest: String?
    let workflowRun: Run?

    enum CodingKeys: String, CodingKey {
      case id, name, expired, digest
      case sizeInBytes = "size_in_bytes"
      case workflowRun = "workflow_run"
    }
  }

  private struct ArtifactPage: Decodable {
    let totalCount: Int
    let artifacts: [Artifact]

    enum CodingKeys: String, CodingKey {
      case artifacts
      case totalCount = "total_count"
    }
  }

  private struct Release: Decodable {
    struct Asset: Decodable {
      let id: Int
      let name: String
      let size: Int
      let state: String?
      let digest: String?
    }
    let draft: Bool
    let assets: [Asset]
  }

  public func artifacts(matching: (String) -> Bool, each: (FetchedFile) throws -> Void) throws {
    guard let runID else { throw ReleaseError("Artifact downloads need a GitHub Actions run, and GITHUB_RUN_ID is not set.") }
    let token = try token()
    var all: [Artifact] = []
    var page = 1
    while true {
      let data = try get("repos/\(repository)/actions/runs/\(runID)/artifacts?per_page=100&page=\(page)", token: token)
      let list: ArtifactPage = try decode(data, "the artifacts of run \(runID)")
      all += list.artifacts
      if list.artifacts.count < 100 || all.count >= list.totalCount { break }
      page += 1
    }
    let matches = all.filter { matching($0.name) }
    var names = Set<String>()
    for artifact in matches {
      guard names.insert(artifact.name).inserted else {
        throw ReleaseError("Two artifacts of this run are named \(artifact.name). Upload it with overwrite: true.")
      }
      guard !artifact.expired else { throw ReleaseError("The artifact \(artifact.name) has expired.") }
      guard artifact.workflowRun?.id.description == runID else {
        throw ReleaseError("The artifact \(artifact.name) is not from this run.")
      }
      guard artifact.sizeInBytes > 0 else { throw ReleaseError("The artifact \(artifact.name) is empty.") }
      guard artifact.sizeInBytes <= Downloads.limit else {
        throw ReleaseError("The artifact \(artifact.name) is larger than \(Downloads.limit >> 20) MiB.")
      }
    }
    for artifact in matches {
      let data = try get("repos/\(repository)/actions/artifacts/\(artifact.id)/zip", token: token, limit: Downloads.limit)
      try check(data, size: nil, digest: artifact.digest, what: "The artifact \(artifact.name)")
      try each(FetchedFile(name: artifact.name, data: data))
    }
  }

  public func releaseAssets(tag: String, matching: (String) -> Bool, each: (FetchedFile) throws -> Void) throws {
    let token = try token()
    let path = "repos/\(repository)/releases/tags/\(GitHubCLIHost.pathSegment(tag))"
    let data = try get(path, token: token, notFound: "There is no published release with the tag \(tag).")
    let release: Release = try decode(data, "the release \(tag)")
    guard !release.draft else { throw ReleaseError("The release \(tag) is a draft.") }
    let matches = release.assets.filter { matching($0.name) }
    for asset in matches where asset.state ?? "uploaded" != "uploaded" {
      throw ReleaseError("The asset \(asset.name) of the release \(tag) is not uploaded.")
    }
    for asset in matches {
      let data = try get(
        "repos/\(repository)/releases/assets/\(asset.id)", token: token, accept: "application/octet-stream", limit: Downloads.limit)
      try check(data, size: asset.size, digest: asset.digest, what: "The asset \(asset.name) of the release \(tag)")
      try each(FetchedFile(name: asset.name, data: data))
    }
  }

  public func file(at url: URL) throws -> Data {
    try follow(url, token: nil, accept: nil, limit: Downloads.limit)
  }

  private func check(_ data: Data, size: Int?, digest: String?, what: String) throws {
    if let size, data.count != size { throw ReleaseError("\(what) does not have the size GitHub reports.") }
    if let digest {
      guard digest.hasPrefix("sha256:") else { throw ReleaseError("\(what) has a digest that is not SHA-256.") }
      guard digest.dropFirst(7).lowercased() == SHA256.hex(data) else {
        throw ReleaseError("\(what) does not have the SHA-256 GitHub reports.")
      }
    }
  }

  private func decode<T: Decodable>(_ data: Data, _ what: String) throws -> T {
    do {
      return try JSONDecoder().decode(T.self, from: data)
    } catch {
      throw ReleaseError("Cannot read \(what) from GitHub: \(error.localizedDescription)")
    }
  }

  private func get(
    _ path: String, token: String, accept: String = "application/vnd.github+json", limit: Int = 16 << 20, notFound: String? = nil
  ) throws -> Data {
    guard let url = URL(string: path, relativeTo: api.appendingPathComponent("/"))?.absoluteURL else {
      throw ReleaseError("Cannot build a GitHub API URL for \(path).")
    }
    return try follow(url, token: token, accept: accept, limit: limit, notFound: notFound)
  }

  /// Gets a URL, following up to five redirects by hand. The token goes only to the first URL, and every URL must be HTTPS.
  private func follow(_ start: URL, token: String?, accept: String?, limit: Int, notFound: String? = nil) throws -> Data {
    var url = start
    var token = token
    for _ in 0...5 {
      guard allowed(url) else {
        throw ReleaseError("Downloads only go to HTTPS URLs without credentials, and \(describe(url)) is not one.")
      }
      var headers = ["User-Agent": "swift-package-release"]
      if let accept { headers["Accept"] = accept }
      if let token {
        headers["Authorization"] = "Bearer \(token)"
        headers["X-GitHub-Api-Version"] = "2022-11-28"
      }
      let response = try client.get(url, headers: headers, limit: limit)
      if (300..<400).contains(response.status) {
        guard let location = response.location, let next = URL(string: location, relativeTo: url)?.absoluteURL else {
          throw ReleaseError("\(describe(url)) redirected without a location.")
        }
        // Signed storage locations are on other hosts and carry their own credentials, so the token stays with the API.
        if !Self.sameOrigin(url, next) { token = nil }
        url = next
        continue
      }
      if response.status == 404, let notFound { throw ReleaseError(notFound) }
      guard response.status == 200 else { throw ReleaseError("\(describe(url)) answered with HTTP \(response.status).") }
      return response.body
    }
    throw ReleaseError("\(describe(start)) redirected more than 5 times.")
  }

  /// Whether two URLs have the same scheme, host, and port.
  static func sameOrigin(_ first: URL, _ second: URL) -> Bool {
    first.scheme?.lowercased() == second.scheme?.lowercased() && first.host?.lowercased() == second.host?.lowercased()
      && (first.port ?? defaultPort(first)) == (second.port ?? defaultPort(second))
  }

  private static func defaultPort(_ url: URL) -> Int? {
    switch url.scheme?.lowercased() {
    case "https": 443
    case "http": 80
    default: nil
    }
  }

  private func allowed(_ url: URL) -> Bool {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true), components.user == nil, components.password == nil,
      let host = components.host, !host.isEmpty
    else { return false }
    if components.scheme?.lowercased() == "https" { return true }
    return allowsLoopbackHTTP && components.scheme?.lowercased() == "http" && ["127.0.0.1", "::1", "localhost"].contains(host)
  }

  /// The URL without its query, which can hold a signature.
  private func describe(_ url: URL) -> String {
    var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
    components?.query = nil
    return components?.string ?? "the server"
  }
}

/// A response to one GET.
struct HTTPResponse: Sendable {
  let status: Int
  let location: String?
  let body: Data
  /// The headers, with lowercase names.
  var headers: [String: String] = [:]
}

/// Sends one GET without following redirects.
protocol HTTPClient: Sendable {
  /// Fails when the body is longer than the limit.
  func get(_ url: URL, headers: [String: String], limit: Int) throws -> HTTPResponse
}

/// One GET with `URLSession`, which stops at a redirect and at the size limit.
struct URLSessionClient: HTTPClient {
  func get(_ url: URL, headers: [String: String], limit: Int) throws -> HTTPResponse {
    try send("GET", url, headers: headers, body: nil, limit: limit)
  }

  /// One request with any method, which also stops at a redirect and at the size limit.
  func send(_ method: String, _ url: URL, headers: [String: String], body: Data?, limit: Int) throws -> HTTPResponse {
    let transfer = Transfer(limit: limit)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 60
    configuration.timeoutIntervalForResource = 1800
    configuration.httpShouldSetCookies = false
    configuration.urlCache = nil
    configuration.urlCredentialStorage = nil
    let session = URLSession(configuration: configuration, delegate: transfer, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    var request = URLRequest(url: url)
    request.httpMethod = method
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    if let body {
      session.uploadTask(with: request, from: body).resume()
    } else {
      session.dataTask(with: request).resume()
    }
    return try transfer.wait(url: url)
  }

  private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    private let done = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var response: HTTPURLResponse?
    private var body = Data()
    private var failure: Error?
    private var tooLarge = false
    private var challenged = false

    init(limit: Int) { self.limit = limit }

    func wait(url: URL) throws -> HTTPResponse {
      done.wait()
      lock.lock()
      defer { lock.unlock() }
      let host = url.host ?? "the server"
      if tooLarge { throw ReleaseError("The download from \(host) is larger than \(limit >> 20) MiB.") }
      if let failure, !challenged { throw ReleaseError("The request to \(host) failed: \(failure.localizedDescription)") }
      guard let response else { throw ReleaseError("The request to \(host) got no response.") }
      var headers: [String: String] = [:]
      for (name, value) in response.allHeaderFields { headers["\(name)".lowercased()] = "\(value)" }
      return HTTPResponse(
        status: response.statusCode, location: response.value(forHTTPHeaderField: "Location"), body: body, headers: headers)
    }

    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      // The caller follows redirects itself, so that it decides where the token goes.
      completionHandler(nil)
    }

    func urlSession(
      _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
      completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
      lock.lock()
      self.response = response as? HTTPURLResponse
      // A response to HEAD has the length of what it describes, and no body.
      let large = dataTask.originalRequest?.httpMethod != "HEAD" && response.expectedContentLength > Int64(limit)
      if large { tooLarge = true }
      lock.unlock()
      completionHandler(large ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
      lock.lock()
      body.append(data)
      let large = body.count > limit
      if large {
        tooLarge = true
        body = Data()
      }
      lock.unlock()
      if large { dataTask.cancel() }
    }

    #if canImport(FoundationNetworking)
      // On Linux with Swift 6.0, a 401 that asks for Basic authentication never completes when Foundation handles the challenge.
      // Cancel it and keep the response, which the caller answers itself.
      func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
      ) {
        if let failed = challenge.failureResponse as? HTTPURLResponse {
          lock.lock()
          response = failed
          challenged = true
          lock.unlock()
          completionHandler(.cancelAuthenticationChallenge, nil)
        } else {
          completionHandler(.performDefaultHandling, nil)
        }
      }
    #endif

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      lock.lock()
      if response == nil { response = task.response as? HTTPURLResponse }
      failure = error
      lock.unlock()
      done.signal()
    }
  }
}
