import Foundation
import Testing

@testable import SwiftPackageRelease

struct ContainerRegistryTests {
  private static let credentials = RegistryCredentials(username: "me", token: "secret")

  private func client(_ server: TestServer, credentials: RegistryCredentials? = ContainerRegistryTests.credentials) throws
    -> RegistryClient
  {
    try RegistryClient(registry: "127.0.0.1:\(server.port)", repository: "me/tool", credentials: credentials, allowsLoopbackHTTP: true)
  }

  private func challenge(_ realm: String) -> TestServer.Response {
    TestServer.Response(status: 401, headers: ["WWW-Authenticate": "Bearer realm=\"\(realm)\",service=\"test\""])
  }

  /// A token server apart from the registry, and a registry that wants its tokens.
  @Test func sendsCredentialsToTheRealmAndOnlyTheTokenToTheRegistry() throws {
    let tokens = TokenCounter()
    let realm = try TestServer { _ in .json(["token": "token-\(tokens.next())"]) }
    defer { realm.stop() }
    let port = realm.port
    let server = try TestServer { request in
      // The first token has expired by the time of the second request.
      let valid = request.path.contains("n=2") ? "Bearer token-2" : "Bearer token-1"
      guard request.headers["authorization"] == valid else {
        return TestServer.Response(
          status: 401, headers: ["WWW-Authenticate": "Bearer realm=\"http://127.0.0.1:\(port)/token\",service=\"test\""])
      }
      if request.path.contains("n=2") { return .json(["tags": ["1.1.0"]]) }
      var response = TestServer.Response.json(["tags": ["1.0.0"]])
      response.headers["Link"] = "</v2/me/tool/tags/list?n=2>; rel=\"next\""
      return response
    }
    defer { server.stop() }
    #expect(try client(server).tags() == ["1.0.0", "1.1.0"])
    #expect(realm.requests.count == 2)
    #expect(realm.requests.allSatisfy { $0.headers["authorization"] == Self.credentials.basic })
    #expect(realm.requests[0].path.contains("scope=repository:me/tool:pull,push"))
    #expect(server.requests.allSatisfy { $0.headers["authorization"] != Self.credentials.basic })
  }

  @Test func answersABasicChallenge() throws {
    let server = try TestServer { request in
      request.headers["authorization"] == ContainerRegistryTests.credentials.basic
        ? .json(["tags": ["1.0.0"]]) : TestServer.Response(status: 401, headers: ["WWW-Authenticate": "Basic realm=\"test\""])
    }
    defer { server.stop() }
    #expect(try client(server).tags() == ["1.0.0"])
  }

  @Test func readsAMissingRepositoryAsNoTagsAndNothingElse() throws {
    for status in [404, 401, 403, 500] {
      let server = try TestServer { _ in TestServer.Response(status: status) }
      defer { server.stop() }
      if status == 404 {
        #expect(try client(server).tags().isEmpty)
      } else {
        let message = thrownError { _ = try client(server).tags() }?.message ?? ""
        #expect(!message.isEmpty && !message.contains("secret"), "\(message)")
      }
    }
  }

  @Test func uploadsToTheLocationWithItsQueryAndReadsItBack() throws {
    let blob = ContainerBlob(mediaType: "application/octet-stream", data: Data(repeating: 7, count: 3_000_000))
    let server = try TestServer { request in
      switch request.method {
      case "POST": TestServer.Response(status: 202, headers: ["Location": "/upload/1?state=abc%3D"])
      case "PUT": TestServer.Response(status: 201)
      default: TestServer.Response(status: 200, headers: ["Docker-Content-Digest": "sha256:abc"])
      }
    }
    defer { server.stop() }
    try client(server).putBlob(blob)
    let put = try #require(server.requests.first { $0.method == "PUT" })
    #expect(put.path == "/upload/1?state=abc%3D&digest=\(blob.digest)")
    #expect(put.body == blob.data)
    #expect(try client(server).manifestDigest("1.0.0") == "sha256:abc")
    let accept = server.requests.last?.headers["accept"] ?? ""
    #expect(accept.contains("oci.image.index") && accept.contains("docker.distribution.manifest.list"))
  }

  @Test func findsABlobThatIsLargerThanAnyResponse() throws {
    let server = try TestServer { _ in TestServer.Response(headers: ["Content-Length": "200000000"]) }
    defer { server.stop() }
    #expect(try client(server).hasBlob("sha256:abc"))
  }

  @Test func readsEveryNextPageOrFails() throws {
    #expect(try RegistryClient.nextLink(nil) == nil)
    #expect(try RegistryClient.nextLink("</a?last=1,2&n=1>; rel=\"next\"") == "/a?last=1,2&n=1")
    #expect(try RegistryClient.nextLink("</p>; rel=\"prev\", </n>; type=x; rel = \"next\"") == "/n")
    #expect(try RegistryClient.nextLink("</next>; rel=\"prev\"") == nil)
    #expect(thrownError { _ = try RegistryClient.nextLink("/a; rel=\"next\"") } != nil)
  }

  @Test func staysOnTheOriginOfTheRegistry() throws {
    let elsewhere = try TestServer { _ in .json(["tags": []]) }
    defer { elsewhere.stop() }
    let target = "\(elsewhere.url)/v2/me/tool/tags/list"
    let blob = ContainerBlob(mediaType: "application/octet-stream", data: Data("x".utf8))
    let server = try TestServer { request in
      if request.method == "POST" { return TestServer.Response(status: 202, headers: ["Location": target]) }
      if request.path.contains("manifests") { return .redirect(target) }
      return TestServer.Response(headers: ["Link": "<\(target)>; rel=\"next\""], body: Data(#"{"tags":[]}"#.utf8))
    }
    defer { server.stop() }
    let client = try client(server)
    #expect(thrownError { try client.putBlob(blob) } != nil)
    #expect(thrownError { _ = try client.tags() } != nil)
    #expect(thrownError { _ = try client.manifestDigest("1.0.0") } != nil)
    #expect(elsewhere.requests.isEmpty)
  }

  @Test func sendsNoCredentialsToARealmWithoutTLS() throws {
    let server = try TestServer { _ in
      TestServer.Response(status: 401, headers: ["WWW-Authenticate": "Bearer realm=\"http://registry.invalid/token\""])
    }
    defer { server.stop() }
    let message = thrownError { _ = try client(server).tags() }?.message ?? ""
    #expect(message.contains("HTTPS"), "\(message)")
    #expect(server.requests.count == 1)
  }
}

private final class TokenCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  func next() -> Int {
    lock.lock()
    defer { lock.unlock() }
    count += 1
    return count
  }
}
