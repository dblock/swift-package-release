import Foundation
import Testing

@testable import SwiftPackageRelease

struct ContainerPublisherTests {
  private static let target = ContainerTarget(registry: "ghcr.io", repository: "me/tool", images: ["*.tar"])

  private func assets(_ archives: [String: Data]) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-publish-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for (name, data) in archives { try data.write(to: directory.appendingPathComponent(name)) }
    return directory
  }

  private func publisher(
    _ registry: FakeRegistry, targets: [ContainerTarget] = [ContainerPublisherTests.target], capture: Capture = Capture()
  ) -> ContainerPublisher {
    ContainerPublisher(targets: targets, runner: ProcessRunner(), registry: { _ in registry }, report: capture.reporter)
  }

  private func publish(_ version: String, _ registry: FakeRegistry, content: String = "hello") throws {
    let directory = try assets(["image.tar": ImageArchive.saved(content: content)])
    defer { try? FileManager.default.removeItem(at: directory) }
    try publisher(registry).publish(Version(version)!, directory: directory, assets: ["image.tar"])
  }

  @Test func publishesOneIndexForEveryPlatformAndOnlyOnce() throws {
    let registry = FakeRegistry()
    let directory = try assets(["amd.tar": ImageArchive.saved(), "arm.tar": ImageArchive.layout()])
    defer { try? FileManager.default.removeItem(at: directory) }
    let capture = Capture()
    let publisher = publisher(registry, capture: capture)
    try publisher.publish(Version("1.3.0")!, directory: directory, assets: ["amd.tar", "arm.tar", "notes.txt"])
    let digest = try #require(registry.digest("1.3.0"))
    #expect(registry.digest("1.3") == digest)
    #expect(registry.digest("latest") == digest)
    #expect(capture.text.contains("Published ghcr.io/me/tool as 1.3.0, 1.3, latest, \(digest)."))
    let writes = registry.writes
    // The index and the tags come after every blob and image manifest.
    #expect(writes.suffix(3) == ["manifest 1.3.0", "manifest 1.3", "manifest latest"])

    try publisher.publish(Version("1.3.0")!, directory: directory, assets: ["amd.tar", "arm.tar"])
    #expect(registry.writes == writes)
  }

  @Test func neverMovesATagToAnOlderVersion() throws {
    let registry = FakeRegistry()
    registry.seed("1.4.0")
    registry.seed("latest")
    try publish("1.3.1", registry)
    #expect(registry.digest("latest") == "sha256:other")
    #expect(registry.digest("1.3") == registry.digest("1.3.1"))

    registry.seed("1.2.5")
    registry.seed("1.2")
    try publish("1.2.4", registry)
    #expect(registry.digest("1.2") == "sha256:other")
    #expect(registry.digest("latest") == "sha256:other")
    #expect(registry.digest("1.2.4") != nil)
  }

  @Test func plansTheTagsAgainAfterTheUploads() throws {
    let registry = FakeRegistry()
    registry.onUpload = { $0.seed("2.0.0") }
    try publish("1.3.0", registry)
    #expect(registry.digest("latest") == nil)
    #expect(registry.digest("1.3") == registry.digest("1.3.0"))

    let raced = FakeRegistry()
    raced.onUpload = { $0.seed("1.3.0") }
    #expect(thrownError { try publish("1.3.0", raced) }?.message.contains("is never replaced") == true)
    #expect(raced.digest("1.3.0") == "sha256:other")
    #expect(raced.digest("latest") == nil)
  }

  @Test func neverReplacesAPublishedVersion() throws {
    let registry = FakeRegistry()
    try publish("1.3.0", registry)
    let writes = registry.writes
    let message = thrownError { try publish("1.3.0", registry, content: "changed") }?.message ?? ""
    #expect(message.contains("ghcr.io/me/tool:1.3.0 already holds"), "\(message)")
    #expect(registry.writes == writes)

    let directory = try assets(["image.tar": ImageArchive.saved(content: "changed")])
    defer { try? FileManager.default.removeItem(at: directory) }
    let publisher = publisher(registry)
    #expect(thrownError { try publisher.check(Version("1.3.0")!, directory: directory, assets: ["image.tar"]) } != nil)
    #expect(thrownError { try publisher.preview(Version("1.3.0")!) } != nil)
    try publisher.check(Version("1.4.0")!, directory: directory, assets: ["image.tar"])
    try publisher.preview(Version("1.4.0")!)
  }

  @Test func givesAPrereleaseNoImageAndReadsNoRegistry() throws {
    let registry = FakeRegistry()
    registry.failure = ReleaseError("Read the registry.")
    let directory = try assets(["image.tar": ImageArchive.saved()])
    defer { try? FileManager.default.removeItem(at: directory) }
    let version = Version("1.3.0-rc.1")!
    let publisher = publisher(registry)
    try publisher.preview(version)
    try publisher.check(version, directory: directory, assets: ["image.tar"])
    try publisher.publish(version, directory: directory, assets: ["image.tar"])
    #expect(registry.writes.isEmpty)
    #expect(
      thrownError { try publisher.check(version, directory: directory, assets: ["source.zip"]) }?.message
        == "The images pattern \"*.tar\" of ghcr.io/me/tool matches no asset.")
  }

  @Test func publishesToEveryRegistryItCanAndNamesTheRest() throws {
    let broken = FakeRegistry()
    broken.failure = ReleaseError("The registry is down.")
    let working = FakeRegistry()
    let directory = try assets(["image.tar": ImageArchive.saved()])
    defer { try? FileManager.default.removeItem(at: directory) }
    var other = Self.target
    other.registry = "registry.example.com"
    let publisher = ContainerPublisher(
      targets: [Self.target, other], runner: ProcessRunner(),
      registry: { $0.registry == "ghcr.io" ? broken : working }, report: { _ in })
    let message = thrownError { try publisher.publish(Version("1.3.0")!, directory: directory, assets: ["image.tar"]) }?.message
    #expect(
      message
        == "container publication failed for 1 of 2 registries; read each registry before retrying: ghcr.io/me/tool: The registry is down."
    )
    #expect(working.digest("latest") != nil)
  }

  /// Docker Hub and Quay let anyone read a public repository, so only the push would fail there. The host does not exist, so a
  /// request would give another error.
  @Test(arguments: [
    ([:], "SPR_USER and SPR_TOKEN"),
    (["SPR_USER": "me"], "SPR_TOKEN"),
    (["SPR_USER": "me", "SPR_TOKEN": ""], "SPR_TOKEN"),
    (["SPR_USER": "", "SPR_TOKEN": "secret"], "SPR_USER"),
  ])
  func refusesAReleaseWithoutTheLoginVariables(environment: [String: String], missing: String) throws {
    let directory = try assets(["image.tar": ImageArchive.saved()])
    defer { try? FileManager.default.removeItem(at: directory) }
    let target = ContainerTarget(
      registry: "registry.invalid", repository: "me/tool", images: ["*.tar"], auth: .variables, usernameVariable: "SPR_USER",
      tokenVariable: "SPR_TOKEN")
    let publisher = ContainerPublisher(targets: [target], environment: environment)
    let version = Version("1.3.0")!
    let expected = "Set \(missing) to log in to the registry of registry.invalid/me/tool."
    #expect(thrownError { try publisher.preview(version) }?.message == expected)
    #expect(thrownError { try publisher.check(version, directory: directory, assets: ["image.tar"]) }?.message == expected)
    let failure = thrownError { try publisher.publish(version, directory: directory, assets: ["image.tar"]) }?.message
    #expect(failure?.hasSuffix(expected) == true, "\(failure ?? "")")

    // A prerelease publishes no image, so it needs no login.
    let prerelease = Version("1.3.0-rc.1")!
    try publisher.preview(prerelease)
    try publisher.check(prerelease, directory: directory, assets: ["image.tar"])
    try publisher.publish(prerelease, directory: directory, assets: ["image.tar"])
  }

  @Test func readsCredentialsFromTheEnvironmentAndHidesThem() {
    let token = Self.target.credentials(["GH_TOKEN": "secret-token", "GITHUB_ACTOR": "me"])
    #expect(token?.basic == "Basic \(Data("me:secret-token".utf8).base64EncodedString())")
    #expect(!"\(token!) \(String(reflecting: token!))".contains("secret-token"))
    var dumped = ""
    dump(token, to: &dumped)
    #expect(!dumped.contains("secret-token"))
    #expect(Self.target.credentials([:]) == nil)
    var variables = Self.target
    variables.auth = .variables
    variables.usernameVariable = "U"
    variables.tokenVariable = "T"
    #expect(variables.credentials(["GH_TOKEN": "secret-token"]) == nil)
    #expect(variables.credentials(["U": "a", "T": "b"])?.basic == "Basic \(Data("a:b".utf8).base64EncodedString())")
  }
}
