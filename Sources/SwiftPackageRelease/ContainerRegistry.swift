import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// The calls of the OCI distribution API that publishing an image needs, for one repository.
protocol ContainerRegistry: Sendable {
  /// Every tag of the repository, or none when the repository does not exist yet.
  func tags() throws -> [String]
  func hasBlob(_ digest: String) throws -> Bool
  func putBlob(_ blob: ContainerBlob) throws
  /// The digest of the manifest a tag or a digest names, or nil when there is none.
  func manifestDigest(_ reference: String) throws -> String?
  func putManifest(_ reference: String, _ manifest: ContainerBlob) throws
}

/// A username and a token. Printing or dumping it never shows them.
struct RegistryCredentials: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  let username: String
  let token: String

  var basic: String { "Basic \(Data("\(username):\(token)".utf8).base64EncodedString())" }
  var description: String { "RegistryCredentials(redacted)" }
  var debugDescription: String { description }
  var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The API over HTTPS. Credentials go only to the registry and to the HTTPS token service it names, redirects are not followed,
/// nothing is retried besides one repeat after logging in, and no error holds a URL or a secret.
final class RegistryClient: ContainerRegistry, @unchecked Sendable {
  private static let manifestTypes = [
    ContainerImage.manifestType, ContainerImage.indexType, "application/vnd.docker.distribution.manifest.v2+json",
    "application/vnd.docker.distribution.manifest.list.v2+json",
  ].joined(separator: ", ")
  private static let pageLimit = 100

  private let base: URL
  private let repository: String
  private let credentials: RegistryCredentials?
  private let allowsLoopbackHTTP: Bool
  private let lock = NSLock()
  private var authorization: String?

  /// `allowsLoopbackHTTP` is only for tests, with a server on 127.0.0.1.
  init(registry: String, repository: String, credentials: RegistryCredentials?, allowsLoopbackHTTP: Bool = false) throws {
    let scheme = allowsLoopbackHTTP && registry.hasPrefix("127.0.0.1:") ? "http" : "https"
    guard let base = URL(string: "\(scheme)://\(registry)"), base.host != nil else {
      throw ReleaseError("\(registry) is not a registry host.")
    }
    self.base = base
    self.repository = repository
    self.credentials = credentials
    self.allowsLoopbackHTTP = allowsLoopbackHTTP
  }

  func tags() throws -> [String] {
    struct Page: Decodable { let tags: [String]? }
    var url = try endpoint("tags/list?n=1000")
    var tags: [String] = []
    for _ in 0..<Self.pageLimit {
      let response = try request("GET", url)
      if response.status == 404, tags.isEmpty { return [] }
      guard response.status == 200 else { throw unexpected(response, "a tag listing") }
      guard let page = try? JSONDecoder().decode(Page.self, from: response.body) else {
        throw ReleaseError("The registry answered a tag listing with something other than tags.")
      }
      tags += page.tags ?? []
      guard let next = try Self.nextLink(response.headers["link"]) else { return tags }
      url = try sameOrigin(next, "a next page of tags")
    }
    throw ReleaseError("The registry lists more than \(Self.pageLimit) pages of tags.")
  }

  func hasBlob(_ digest: String) throws -> Bool {
    let response = try request("HEAD", try endpoint("blobs/\(digest)"))
    if response.status == 404 { return false }
    guard response.status == 200 else { throw unexpected(response, "a blob check") }
    return true
  }

  func putBlob(_ blob: ContainerBlob) throws {
    let started = try request("POST", try endpoint("blobs/uploads/"), body: Data())
    guard started.status == 202 else { throw unexpected(started, "the start of an upload") }
    guard let location = started.location else { throw ReleaseError("The registry started an upload without a location.") }
    var components = URLComponents(url: try sameOrigin(location, "an upload location"), resolvingAgainstBaseURL: true)
    let digest = "digest=\(blob.digest)"
    let query = components?.percentEncodedQuery
    components?.percentEncodedQuery = query.map { "\($0)&\(digest)" } ?? digest
    guard let url = components?.url else { throw ReleaseError("The registry gave an upload location that is not a URL.") }
    let uploaded = try request("PUT", url, headers: ["Content-Type": "application/octet-stream"], body: Data(blob.data))
    guard uploaded.status == 201 else { throw unexpected(uploaded, "an upload") }
    guard try hasBlob(blob.digest) else { throw ReleaseError("The registry does not hold \(blob.digest) after its upload.") }
  }

  func manifestDigest(_ reference: String) throws -> String? {
    let response = try request("HEAD", try endpoint("manifests/\(reference)"), headers: ["Accept": Self.manifestTypes])
    if response.status == 404 { return nil }
    guard response.status == 200 else { throw unexpected(response, "a manifest check") }
    guard let digest = response.headers["docker-content-digest"] else {
      throw ReleaseError("The registry answered a manifest check without a digest.")
    }
    return digest
  }

  func putManifest(_ reference: String, _ manifest: ContainerBlob) throws {
    let response = try request(
      "PUT", try endpoint("manifests/\(reference)"), headers: ["Content-Type": manifest.mediaType], body: manifest.data)
    guard response.status == 201 else { throw unexpected(response, "a manifest") }
    if let digest = response.headers["docker-content-digest"], digest != manifest.digest {
      throw ReleaseError("The registry stored a manifest under another digest than \(manifest.digest).")
    }
  }

  private func endpoint(_ path: String) throws -> URL {
    guard let url = URL(string: "\(base.absoluteString)/v2/\(repository)/\(path)") else {
      throw ReleaseError("Cannot build a registry URL for \(repository).")
    }
    return url
  }

  private func unexpected(_ response: HTTPResponse, _ what: String) -> ReleaseError {
    ReleaseError("The registry answered \(what) with HTTP \(response.status).")
  }

  /// Resolves a location or a link the registry sent, which must stay on the registry, since the next request carries the login.
  private func sameOrigin(_ text: String, _ what: String) throws -> URL {
    guard let url = URL(string: text, relativeTo: base)?.absoluteURL, GitHubFetcher.sameOrigin(base, url), url.user == nil,
      url.password == nil
    else { throw ReleaseError("The registry gave \(what) on another origin.") }
    return url
  }

  private func request(_ method: String, _ url: URL, headers: [String: String] = [:], body: Data? = nil) throws -> HTTPResponse {
    let response = try send(method, url, headers: headers, authorization: current(), body: body)
    guard response.status == 401 else { return response }
    guard let challenge = response.headers["www-authenticate"] else {
      throw ReleaseError("The registry answered with HTTP 401 and no way to log in.")
    }
    let authorization = try login(challenge)
    lock.lock()
    self.authorization = authorization
    lock.unlock()
    return try send(method, url, headers: headers, authorization: authorization, body: body)
  }

  private func current() -> String? {
    lock.lock()
    defer { lock.unlock() }
    return authorization
  }

  private func send(_ method: String, _ url: URL, headers: [String: String], authorization: String?, body: Data?) throws -> HTTPResponse {
    var headers = headers
    headers["User-Agent"] = "swift-package-release"
    if let authorization { headers["Authorization"] = authorization }
    return try URLSessionClient().send(method, url, headers: headers, body: body, limit: 16 << 20)
  }

  /// The `Authorization` header that answers a challenge.
  private func login(_ challenge: String) throws -> String {
    let scheme = challenge.prefix { $0 != " " }.lowercased()
    if scheme == "basic" {
      guard let credentials else { throw ReleaseError("The registry asks for a username and a token, and none are set.") }
      return credentials.basic
    }
    guard scheme == "bearer" else { throw ReleaseError("The registry asks for a login that is not Basic or Bearer.") }
    let parameters = Self.parameters(challenge)
    guard let realm = parameters["realm"], var components = URLComponents(string: realm), let host = components.host, !host.isEmpty,
      components.user == nil, components.password == nil,
      components.scheme?.lowercased() == "https"
        || (allowsLoopbackHTTP && components.scheme?.lowercased() == "http" && host == "127.0.0.1")
    else { throw ReleaseError("The registry names a token service that is not an HTTPS URL.") }
    var items = components.queryItems ?? []
    if let service = parameters["service"] { items.append(URLQueryItem(name: "service", value: service)) }
    items.append(URLQueryItem(name: "scope", value: "repository:\(repository):pull,push"))
    components.queryItems = items
    guard let url = components.url else { throw ReleaseError("The registry names a token service that is not an HTTPS URL.") }
    let response = try send("GET", url, headers: [:], authorization: credentials?.basic, body: nil)
    guard response.status == 200 else { throw ReleaseError("The registry token request failed with HTTP \(response.status).") }
    struct Token: Decodable {
      let token: String?
      let accessToken: String?

      enum CodingKeys: String, CodingKey {
        case token
        case accessToken = "access_token"
      }
    }
    guard let decoded = try? JSONDecoder().decode(Token.self, from: response.body), let token = decoded.token ?? decoded.accessToken
    else { throw ReleaseError("The registry token service answered without a token.") }
    return "Bearer \(token)"
  }

  /// The `key="value"` parameters of a challenge.
  static func parameters(_ challenge: String) -> [String: String] {
    var parameters: [String: String] = [:]
    var rest = challenge.drop { $0 != " " }
    while let equals = rest.firstIndex(of: "=") {
      let key = rest[..<equals].trimmingCharacters(in: CharacterSet(charactersIn: " ,")).lowercased()
      rest = rest[rest.index(after: equals)...]
      if rest.first == "\"" {
        rest = rest.dropFirst()
        guard let quote = rest.firstIndex(of: "\"") else { break }
        parameters[key] = String(rest[..<quote])
        rest = rest[rest.index(after: quote)...]
      } else {
        let value = rest.prefix { $0 != "," }
        parameters[key] = String(value)
        rest = rest.dropFirst(value.count)
      }
    }
    return parameters
  }

  /// The target of the `rel="next"` link of a `Link` header. A next page that cannot be read is an error, since a partial list of
  /// tags could move `latest` to an older version.
  static func nextLink(_ header: String?) throws -> String? {
    var rest = Substring(header ?? "")
    var parameters = ""
    while let start = rest.firstIndex(of: "<"), let end = rest[start...].firstIndex(of: ">") {
      let after = rest[rest.index(after: end)...]
      let own = after[..<(after.firstIndex(of: "<") ?? after.endIndex)].lowercased().filter { !$0.isWhitespace && $0 != "\"" }
      let relations = own.split(whereSeparator: { $0 == ";" || $0 == "," })
      if relations.contains("rel=next") { return String(rest[rest.index(after: start)..<end]) }
      parameters += rest[..<start] + own
      rest = after.drop { $0 != "<" }
    }
    parameters += rest
    guard !parameters.lowercased().contains("next") else {
      throw ReleaseError("The registry names a next page of tags that cannot be read.")
    }
    return nil
  }
}
