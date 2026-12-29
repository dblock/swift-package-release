import Foundation
import Testing

@testable import SwiftPackageRelease

/// Answers `swift package generate-sbom` as Swift 6.4 does, and runs every other program. As with the real command, the released
/// package has the name of the directory and the commit as its version, and the time, the serial number, the reference of the tool, and
/// here the order too, are new each time.
final class FakeGenerator: CommandRunner, @unchecked Sendable {
  /// The answer to `--help`, and to the command itself.
  var help = CommandResult(status: 0, output: "", error: "")
  var result = CommandResult(status: 0, output: "", error: "")
  /// Changes the document before it is written.
  var edit: (inout [String: Any]) -> Void = { _ in }
  /// Writes other files instead of the document.
  var files: [String: String]?
  /// Runs in the checkout.
  var during: (URL) throws -> Void = { _ in }
  private(set) var calls: [[String]] = []

  func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
    guard executable == "swift" else { return try ProcessRunner().run(executable, arguments, in: directory) }
    calls.append(arguments)
    if arguments.last == "--help" { return help }
    let index = try #require(arguments.firstIndex(of: "--sbom-output-dir"))
    let output = URL(fileURLWithPath: arguments[index + 1])
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    try during(directory)
    if let files {
      for (name, text) in files { try text.write(to: output.appendingPathComponent(name), atomically: true, encoding: .utf8) }
      return result
    }
    var document = Self.document(package: directory.lastPathComponent.lowercased())
    edit(&document)
    try JSONSerialization.data(withJSONObject: document).write(to: output.appendingPathComponent("\(UUID().uuidString)-cyclonedx.json"))
    return result
  }

  static let commit = String(repeating: "c", count: 40)

  /// `lib` needs `deep` and the package needs `lib`. Only tests need `only-tests`, `tool` alone needs `local`, a directory, and
  /// nothing needs `unused`.
  static func document(package: String) -> [String: Any] {
    func component(_ reference: String, _ version: String, _ purl: String, scope: String = "required", url: String? = nil) -> [String: Any]
    {
      let entity = reference != package && reference.contains(":") ? "swift-product" : "swift-package"
      return [
        "properties": [["name": "swift-entity", "value": entity]],
        "bom-ref": reference, "name": String(reference.split(separator: ":").last ?? ""), "version": version, "purl": purl,
        "scope": scope, "type": "library", "externalReferences": [Any](),
        "pedigree": url.map { ["commits": [["uid": commit, "url": $0]]] } ?? [String: Any](),
      ]
    }
    let hosted = "https://github.com/example"
    var root = component(package, commit, "pkg:swift/\(package)@\(commit)", url: "https://user:secret@example.com/\(package).git")
    root["type"] = "application"
    var components = [root]
    for (product, scope) in [("Widget", "required"), ("tool", "required"), ("WidgetTests", "excluded")] {
      components.append(component("\(package):\(product)", commit, "pkg:swift/\(package):\(product)@\(commit)", scope: scope))
    }
    for (name, product) in [("lib", "Lib"), ("deep", "Deep"), ("only-tests", "OnlyTests"), ("unused", "Unused")] {
      let local = name == "deep"
      let url = local ? "/home/me/deep" : "\(hosted)/\(name)"
      for reference in [name, "\(name):\(product)"] {
        let purl = local ? "pkg:swift/\(reference)@1.0.0?path=/home/me/deep" : "pkg:swift/github.com/example/\(reference)@1.0.0"
        components.append(component(reference, "1.0.0", purl, url: url))
      }
    }
    for reference in ["local", "local:Local"] { components.append(component(reference, "unknown", "pkg:swift/\(reference)")) }
    let edges: [String: [String]] = [
      package: ["lib", "only-tests", "unused", "local", "\(package):Widget", "\(package):tool", "\(package):WidgetTests"],
      "\(package):Widget": ["lib:Lib"], "\(package):tool": ["\(package):Widget", "lib:Lib", "local:Local"],
      "\(package):WidgetTests": ["\(package):Widget", "lib:Lib", "only-tests:OnlyTests"], "lib": ["deep", "lib:Lib"],
      "lib:Lib": ["deep:Deep"], "deep": ["deep:Deep"], "only-tests": ["only-tests:OnlyTests"], "unused": ["unused:Unused"],
      "local": ["local:Local"],
    ]
    let tool: [String: Any] = [
      "bom-ref": "urn:uuid:\(UUID().uuidString)", "name": "swift-package-manager", "version": "6.4.4", "type": "application",
      "purl": "pkg:swift/github.com/swiftlang/swift-package-manager@6.4.4",
    ]
    return [
      "bomFormat": "CycloneDX", "specVersion": "1.7", "version": 1, "serialNumber": "urn:uuid:\(UUID().uuidString)",
      "metadata": [
        "component": root, "timestamp": ISO8601DateFormatter().string(from: Date()), "tools": ["components": [tool]],
      ] as [String: Any],
      "components": components.shuffled(),
      "dependencies": edges.shuffled().map { ["ref": $0.key, "dependsOn": $0.value.shuffled()] as [String: Any] },
    ]
  }
}

/// A generated document, as a reader sees it.
struct Document: Decodable {
  struct Component: Decodable {
    struct Pedigree: Decodable {
      struct Commit: Decodable {
        let uid: String
        let url: String?
      }
      let commits: [Commit]?
    }
    let reference: String
    let name: String
    let type: String
    let scope: String?
    let version: String?
    let description: String?
    let purl: String?
    let pedigree: Pedigree?

    enum CodingKeys: String, CodingKey {
      case reference = "bom-ref"
      case name, type, scope, version, description, purl, pedigree
    }
  }
  struct Metadata: Decodable {
    struct Tools: Decodable { let components: [Component] }
    let timestamp: String
    let component: Component
    let tools: Tools
  }
  struct Dependency: Decodable {
    let ref: String
    let dependsOn: [String]
  }
  let serialNumber: String
  let metadata: Metadata
  let components: [Component]
  let dependencies: [Dependency]

  init(_ data: Data) throws { self = try JSONDecoder().decode(Document.self, from: data) }

  var graph: [String: [String]] { Dictionary(uniqueKeysWithValues: dependencies.map { ($0.ref, $0.dependsOn) }) }
}

@Suite struct SBOMGeneratorTests {
  static let generated = #"{ "generate": "cyclonedx" }"#

  static func json(_ sbom: String = generated, assets: String = ".build/*.zip", extra: String = "") -> String {
    """
    { "sbom": \(sbom), "assets": ["\(assets)"], "artifact-check-command": ["true"],\(extra)
      "package-command": ["sh", "-c", "mkdir -p .build && echo zip > .build/a.zip"] }
    """
  }

  private func decode(_ json: String) throws -> Configuration {
    try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
  }

  private static func subject(
    name: String = "widget", version: String = "1.3.0", remote: String = "git@github.com:example/widget.git", date: Int = 1_780_000_000
  ) -> SBOMGenerator.Subject {
    SBOMGenerator.Subject(name: name, version: version, remoteURL: remote, date: date)
  }

  /// Generates in a directory with a name of its own, as each checkout can have.
  private func generate(
    _ generator: FakeGenerator = FakeGenerator(), subject: SBOMGenerator.Subject = subject(), images: [SBOMGenerator.Image] = []
  ) throws -> Data {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("spr-generate-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    return try SBOMGenerator(runner: generator, root: root).generate(subject, images: images)
  }

  // MARK: Configuration

  @Test func readsTheFormatOfAGeneratedSBOM() throws {
    #expect(try decode(Self.json()).sbom == .generate(.cyclonedx))
    #expect(try decode(Self.json()).sbom?.fileName == "sbom.cdx.json")
    #expect(try decode(Self.json("null")).sbom == nil)
    #expect(try decode(Self.json(#""generate""#)).sbom == .path("generate"))
  }

  @Test(arguments: [
    "{}", "true", "1", "[]", #"["cyclonedx"]"#, #"{ "generate": "spdx" }"#, #"{ "generate": "CycloneDX" }"#, #"{ "generate": true }"#,
    #"{ "generate": null }"#, #"{ "path": "a.json" }"#, #"{ "generate": "cyclonedx", "path": "a.json" }"#,
    #"{ "include": ["a.json"] }"#, #"{ "generate": "cyclonedx", "include": "a.json" }"#, #"{ "generate": "cyclonedx", "include": [1] }"#,
  ])
  func refusesAnotherValue(_ value: String) {
    #expect(
      thrownError { _ = try decode(Self.json(value)) }?.message
        == #"Invalid spr.json: sbom must be a path, such as .build/release.spdx.json, or { "generate": "cyclonedx" }, which can have "include": [".build/portal.cdx.json"]."#
    )
  }

  @Test func needsAssets() {
    #expect(
      thrownError { _ = try decode(#"{ "sbom": \#(Self.generated) }"#) }?.message == "Invalid spr.json: sbom needs assets.")
  }

  @Test func acceptsContainerImages() throws {
    let json = Self.json(
      extra:
        #" "destinations": ["github", "container"], "containers": [{ "registry": "ghcr.io", "repository": "a/b", "images": ["*.tar"] }],"#)
    #expect(try decode(json).sbom == .generate(.cyclonedx))
  }

  // MARK: Documents

  @Test func describesTheReleasedPackage() throws {
    let document = try Document(generate())
    let main = document.metadata.component
    #expect(main.name == "widget")
    #expect(main.version == "1.3.0")
    #expect(main.purl == "pkg:swift/github.com/example/widget@1.3.0")
    #expect(main.reference == main.purl)
    #expect(main.type == "application")
    #expect(document.metadata.timestamp == "2026-05-28T20:26:40Z")
    #expect(document.metadata.tools.components.map(\.reference) == ["pkg:swift/github.com/swiftlang/swift-package-manager@6.4.4"])
  }

  @Test func listsThePackagesThatAUserGets() throws {
    let document = try Document(generate())
    #expect(document.components.map(\.name) == ["deep", "lib", "local"])
    #expect(document.components.map(\.version) == ["1.0.0", "1.0.0", nil])
    #expect(document.components.map(\.purl) == ["pkg:swift/deep@1.0.0", "pkg:swift/github.com/example/lib@1.0.0", "pkg:swift/local"])
    let root = document.metadata.component.reference
    #expect(document.graph == [root: ["lib", "local"], "lib": ["deep"], "deep": [], "local": []])
  }

  @Test func namesNoPathOrCheckout() throws {
    let data = try generate()
    let text = String(decoding: data, as: UTF8.self)
    for part in ["/home", "path=", "secret", "spr-generate-test", "unknown", "only-tests", "unused"] {
      #expect(!text.contains(part), "\(part)")
    }
    let commits = try Document(data).components.map { $0.pedigree?.commits?.map { [$0.uid, $0.url ?? "none"] } }
    #expect(commits == [[[FakeGenerator.commit, "none"]], [[FakeGenerator.commit, "https://github.com/example/lib"]], nil])
  }

  /// The directories have different names, and the fake command gives another order, time, and serial number each time.
  @Test func givesTheSameBytesInAnotherDirectory() throws {
    let generator = FakeGenerator()
    let first = try generate(generator)
    #expect(try generate(generator) == first)
    #expect(try generate() == first)
    #expect(first.last == UInt8(ascii: "\n"))
  }

  @Test func changesTheSerialNumberWithTheContents() throws {
    let serials = try [Self.subject(), Self.subject(version: "1.3.1"), Self.subject(date: 1)].map {
      try Document(generate(subject: $0)).serialNumber
    }
    #expect(Set(serials).count == 3)
    for serial in serials {
      #expect(
        serial.range(of: "^urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-8[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", options: .regularExpression)
          != nil)
    }
  }

  @Test(arguments: [
    ("https://user:secret@GitLab.example.com:8443/group/sub/Widget.git", "pkg:swift/gitlab.example.com/group/sub/widget@1.3.0"),
    ("ssh://git@github.com/example/widget", "pkg:swift/github.com/example/widget@1.3.0"),
    ("git@github.com:example/widget.git", "pkg:swift/github.com/example/widget@1.3.0"),
    ("github.com:example/widget.git", "pkg:swift/github.com/example/widget@1.3.0"),
    ("/srv/git/widget.git", "pkg:swift/widget@1.3.0"), ("file:///srv/git/widget.git", "pkg:swift/widget@1.3.0"),
    ("../git/a:b/widget.git", "pkg:swift/widget@1.3.0"),
  ])
  func makesThePackageURLFromTheRemote(_ remote: String, _ expected: String) {
    #expect(SBOMGenerator.packageURL(Self.subject(remote: remote)) == expected)
  }

  @Test func encodesTheVersionInThePackageURL() {
    #expect(SBOMGenerator.packageURL(Self.subject(version: "1.3.0-rc.1+5")) == "pkg:swift/github.com/example/widget@1.3.0-rc.1%2B5")
  }

  @Test func generatesWithoutDependencies() throws {
    let generator = FakeGenerator()
    generator.edit = { document in
      let root = (document["metadata"] as? [String: Any]).flatMap { $0["component"] as? [String: Any] } ?? [:]
      document["components"] = [root]
      document["dependencies"] = [Any]()
    }
    let document = try Document(generate(generator))
    #expect(document.components.isEmpty)
    #expect(document.graph == [document.metadata.component.reference: []])
  }

  /// Gives the dependency `lib` another URL, in the package and in its product.
  private static func edit(url: String) -> (inout [String: Any]) -> Void {
    { document in
      document["components"] = (document["components"] as? [[String: Any]])?.map { component in
        guard let reference = component["bom-ref"] as? String, ["lib", "lib:Lib"].contains(reference) else { return component }
        let changes: [String: Any] = [
          "pedigree": ["commits": [["uid": FakeGenerator.commit, "url": url]]],
          "externalReferences": [["type": "vcs", "url": url]],
        ]
        return component.merging(changes) { $1 }
      }
    }
  }

  @Test(arguments: [
    ("https://user:token@example.com/org/Lib", "https://example.com/org/Lib"),
    ("https://token@example.com:8443/org/Lib.git", "https://example.com:8443/org/Lib.git"),
    ("HTTPS://user:to:k@token@example.com/org/Lib", "HTTPS://example.com/org/Lib"),
    ("ssh://git:token@example.com:22/org/Lib", "ssh://git@example.com:22/org/Lib"),
    ("git+ssh://git:t@token@example.com/org/Lib", "git+ssh://git@example.com/org/Lib"),
    ("ssh://git@example.com/org/Lib", "ssh://git@example.com/org/Lib"),
    ("git@example.com:org/Lib.git", "git@example.com:org/Lib.git"),
    ("https://example.com/org/Lib@2", "https://example.com/org/Lib@2"),
    ("ssh://git@example.com:22/org/Lib@2", "ssh://git@example.com:22/org/Lib@2"),
  ])
  func removesTheCredentialsOfADependency(_ url: String, _ expected: String) throws {
    let generator = FakeGenerator()
    generator.edit = Self.edit(url: url)
    let data = try generate(generator)
    let lib = try #require(Document(data).components.first { $0.name == "lib" })
    #expect(lib.pedigree?.commits?.map(\.url) == [expected])
    let text = String(decoding: data, as: UTF8.self)
    #expect(text.components(separatedBy: "\"\(expected)\"").count == 3)
    #expect(!text.contains("token"))
  }

  /// Swift names such a package `lib.git?key=token`.
  @Test(arguments: [
    ("https://user:token@example.com/org/Lib.git?key=token", "the dependency Lib.git"),
    ("https://user:token@example.com/org/Lib.git#token", "the dependency Lib.git"),
    ("https://example.com/org/Lib.git?key=a/token", "the dependency Lib.git"),
    ("https://example.com/org/Lib.git?key=a@b/token", "the dependency Lib.git"),
    ("https://user:to/ken@example.com/org/Lib.git", "the dependency lib"),
    ("https://user:to?ken@example.com/org/Lib.git", "the dependency lib"),
    ("https://user:to#ken@example.com/org/Lib.git", "the dependency lib"),
    ("ssh://git:to/ken@example.com/org/Lib.git", "the dependency lib"),
    ("git+ssh://git:to/ken@example.com/org/Lib.git", "the dependency lib"),
    ("https://user:12/34@example.com/org/Lib.git", "the dependency lib"),
    ("https://user:t@o/ken@example.com/org/Lib.git", "the dependency lib"), ("https://user:12?34@example.com/org/Lib.git", "a dependency"),
    ("https://user:t@o?ken@example.com/org/Lib.git", "a dependency"), ("https://user:to?ken@example.com/Lib.git?key=a/b", "a dependency"),
  ])
  func refusesADependencyWhoseURLCanHoldASecret(_ url: String, _ name: String) {
    let generator = FakeGenerator()
    generator.edit = Self.edit(url: url)
    #expect(
      thrownError { _ = try generate(generator) }?.message
        == "The URL of \(name) can hold a secret that would be published in the SBOM. Use a URL without a query or a fragment, and percent-encode the characters / ? # @ in a password and @ in a path."
    )
  }

  @Test func listsTheDependenciesOfADirectoryWithAColon() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-generate-test-\(UUID().uuidString)")
    let root = directory.appendingPathComponent("a:b")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(try SBOMGenerator(runner: FakeGenerator(), root: root).generate(Self.subject()) == generate())
  }

  /// Gives other names to references.
  private static func edit(names: [String: String]) -> (inout [String: Any]) -> Void {
    { document in
      func rename(_ value: Any) -> Any {
        switch value {
        case let text as String: return names[text] ?? text
        case let list as [Any]: return list.map(rename)
        case let object as [String: Any]: return object.mapValues(rename)
        default: return value
        }
      }
      document = document.mapValues(rename)
    }
  }

  @Test func listsADependencyWithAColonInItsName() throws {
    let generator = FakeGenerator()
    generator.edit = Self.edit(names: ["lib": "x:lib", "lib:Lib": "x:lib:Lib"])
    let document = try Document(generate(generator))
    let root = document.metadata.component.reference
    #expect(document.graph == [root: ["local", "x:lib"], "x:lib": ["deep"], "deep": [], "local": []])
    #expect(document.components.map(\.reference) == ["deep", "local", "x:lib"])
  }

  /// The product `x` is not the package of the product `x:Lib`.
  @Test func listsTheDependencyOfAProductWithAColonInItsName() throws {
    let generator = FakeGenerator()
    generator.edit = Self.edit(names: ["lib:Lib": "lib:x:Lib", "local:Local": "lib:x"])
    let document = try Document(generate(generator))
    #expect(document.graph == [document.metadata.component.reference: ["lib"], "lib": ["deep"], "deep": []])
    #expect(document.components.map(\.reference) == ["deep", "lib"])
  }

  @Test func refusesADependencyThatIsNotListed() {
    let generator = FakeGenerator()
    generator.edit = { document in
      document["components"] = (document["components"] as? [[String: Any]])?.filter { $0["bom-ref"] as? String != "deep" }
    }
    #expect(
      thrownError { _ = try generate(generator) }?.message
        == "swift package generate-sbom wrote an SBOM with a dependency on a package that it does not list.")
  }

  @Test func requiresThePackageWithoutProducts() throws {
    let generator = FakeGenerator()
    generator.edit = { document in
      var metadata = document["metadata"] as? [String: Any] ?? [:]
      metadata["component"] = (metadata["component"] as? [String: Any])?.merging(["scope": "excluded"]) { $1 }
      document["metadata"] = metadata
    }
    #expect(try Document(generate(generator)).metadata.component.scope == "required")
  }

  @Test func refusesDependenciesWithoutAProduct() {
    let generator = FakeGenerator()
    generator.edit = { document in
      document["dependencies"] = (document["dependencies"] as? [[String: Any]])?.map { edge in
        edge.merging(["dependsOn": (edge["dependsOn"] as? [String] ?? []).filter { !$0.contains(":Widget") && !$0.contains(":tool") }]) {
          $1
        }
      }
    }
    #expect(
      thrownError { _ = try generate(generator) }?.message
        == "swift package generate-sbom lists dependencies but no product of the package, so spr cannot tell which of them its users get.")
  }

  @Test func refusesADocumentItCannotRead() {
    let message = "swift package generate-sbom wrote an SBOM that spr cannot read."
    for text in ["", "[]", #"{ "bomFormat": "CycloneDX" }"#] {
      let generator = FakeGenerator()
      generator.files = ["a.json": text]
      #expect(thrownError { _ = try generate(generator) }?.message == message)
    }
    let generator = FakeGenerator()
    generator.files = [:]
    #expect(thrownError { _ = try generate(generator) }?.message == "swift package generate-sbom wrote 0 files instead of one SBOM.")
  }

  // MARK: Releasing

  private let date = "2026/12/15"

  private func repository(_ configuration: String = json()) throws -> TestRepository {
    try TestRepository(files: [".gitignore": ".build/\n", "Package.resolved": "{}\n"], configuration: configuration)
  }

  private func workflow(
    _ repository: TestRepository, _ generator: FakeGenerator = FakeGenerator(), host: FakeHost = FakeHost(), attester: Attester? = nil,
    capture: Capture = Capture()
  ) throws -> ReleaseWorkflow {
    ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: generator, host: host,
      attester: attester, report: capture.reporter)
  }

  @Test func attachesAndSignsTheGeneratedSBOM() throws {
    let repository = try repository()
    defer { repository.remove() }
    let time = try #require(TimeInterval(repository.gitWork("log", "-1", "--format=%ct")))
    let host = FakeHost()
    let attester = FakeAttester()
    attester.kinds = [.sbom]
    try workflow(repository, host: host, attester: attester).run(bump: nil, date: date, dryRun: false)
    #expect(host.uploads == ["a.zip", "sbom.cdx.json", "remote-1.3.0.assets.json"])
    let data = try #require(attester.sboms.compactMap { $0 }.first)
    #expect(host.assets["1.3.0"]?["sbom.cdx.json"] == SHA256.hex(data))
    let document = try Document(data)
    #expect(document.metadata.component.version == "1.3.0")
    #expect(document.metadata.component.purl == "pkg:swift/remote@1.3.0")
    #expect(document.metadata.timestamp == ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: time)))
    #expect(try repository.git.changes().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: repository.work.appendingPathComponent("sbom.cdx.json").path))
  }

  /// Nothing is written into the checkout, and the versions stay the ones of `Package.resolved`.
  @Test func runsTheCommandOutsideTheCheckout() throws {
    let repository = try repository()
    defer { repository.remove() }
    let generator = FakeGenerator()
    try workflow(repository, generator).run(bump: nil, date: date, dryRun: false)
    let help = try #require(generator.calls.first)
    #expect(Array(help.suffix(2)) == ["generate-sbom", "--help"])
    #expect(help.contains("--package-path"))
    let call = try #require(generator.calls.last)
    #expect(call.contains("--force-resolved-versions"))
    #expect(call.contains("cyclonedx"))
    for option in ["--scratch-path", "--sbom-output-dir"] {
      let path = try #require(call.firstIndex(of: option).map { call[$0 + 1] })
      #expect(path.hasPrefix("/"))
      #expect(!path.hasPrefix(repository.work.path))
      #expect(!FileManager.default.fileExists(atPath: path))
    }
  }

  @Test func generatesInADryRun() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    let capture = Capture()
    let head = try repository.git.head()
    try workflow(repository, host: host, capture: capture).run(bump: nil, date: date, dryRun: true)
    #expect(capture.text.contains("Generated sbom.cdx.json."))
    #expect(capture.text.contains("Dry run: nothing was changed."))
    #expect(try repository.git.head() == head)
    #expect(try repository.git.changes().isEmpty)
    #expect(host.releases.isEmpty)
  }

  /// A rerun builds the tagged commit again, so the attached SBOM has the same bytes.
  @Test func generatesTheSameSBOMInARerun() throws {
    let repository = try repository()
    defer { repository.remove() }
    let host = FakeHost()
    host.failToCreate = true
    let attester = FakeAttester()
    let workflow = try workflow(repository, host: host, attester: attester)
    #expect(thrownError { try workflow.run(bump: nil, date: date, dryRun: false) } != nil)
    host.failToCreate = false
    let version = try #require(Version("1.3.0"))
    try workflow.run(bump: .exact(version), date: date, dryRun: false)
    #expect(attester.sboms.count == 2)
    #expect(attester.sboms.first == attester.sboms.last)
  }

  @Test func generatesForAChannelBuild() throws {
    let repository = try repository(Self.json(extra: #" "channels": { "next": {} },"#))
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let attester = FakeAttester()
    attester.kinds = [.sbom]
    try workflow(repository, attester: attester).run(bump: nil, date: date, dryRun: false, channel: "next")
    let main = try Document(try #require(attester.sboms.compactMap { $0 }.first)).metadata.component
    #expect(main.purl == "pkg:swift/github.com/example/example@1.3.0-next.1")
  }

  /// A toolchain without the command stops the release before the package command, and before the attester starts.
  @Test(arguments: [true, false])
  func needsTheCommand(_ dryRun: Bool) throws {
    let repository = try repository(Self.json().replacingOccurrences(of: "mkdir -p .build", with: "touch ../packaged && mkdir -p .build"))
    defer { repository.remove() }
    let generator = FakeGenerator()
    generator.help = CommandResult(status: 64, output: "", error: "error: Unknown subcommand or plugin name ‘generate-sbom’\n")
    let attester = FakeAttester()
    attester.prepareFailure = "Too late."
    let expected =
      "Generating the SBOM needs the generate-sbom command of Swift 6.4 or later. Use a newer toolchain, or set sbom to the path of an SBOM that the project builds. swift package generate-sbom failed with status 64: error: Unknown subcommand or plugin name ‘generate-sbom’"
    let workflow = try workflow(repository, generator, attester: attester)
    #expect(thrownError { try workflow.run(bump: nil, date: date, dryRun: dryRun) }?.message == expected)
    #expect(try repository.read("CHANGELOG.md") == TestRepository.changelog)
    #expect(!FileManager.default.fileExists(atPath: repository.directory.appendingPathComponent("packaged").path))
    #expect(generator.calls.count == 1)
  }

  /// Checks that a release with the runner publishes nothing, and returns its message.
  private func failure(_ generator: FakeGenerator, in repository: TestRepository) throws -> String {
    let host = FakeHost()
    let head = try repository.git.head()
    let error = thrownError { try workflow(repository, generator, host: host).run(bump: nil, date: date, dryRun: false) }
    #expect(try repository.git.head() == head)
    #expect(try repository.git.remoteTag(remote: "origin", tag: "1.3.0") == nil)
    #expect(host.releases.isEmpty)
    let message = error?.message ?? "No error."
    let undone = " Undid the release commit, which was not pushed."
    #expect(message.hasSuffix(undone))
    return message.replacingOccurrences(of: undone, with: "")
  }

  /// The real command writes a document even when it fails without `Package.resolved`.
  @Test func needsTheResolvedVersions() throws {
    let repository = try TestRepository(files: [".gitignore": ".build/\n"], configuration: Self.json())
    defer { repository.remove() }
    let generator = FakeGenerator()
    generator.result = CommandResult(status: 1, output: "", error: "error: a resolved file is required\n")
    #expect(
      try failure(generator, in: repository)
        == "Generating the SBOM needs Package.resolved, which has the versions of the dependencies. Commit it. If Git ignores it, the package-command can run swift package resolve instead. swift package generate-sbom failed with status 1: error: a resolved file is required"
    )
  }

  @Test func reportsAnotherFailure() throws {
    let repository = try repository()
    defer { repository.remove() }
    let generator = FakeGenerator()
    generator.result = CommandResult(status: 1, output: "", error: "boom")
    #expect(try failure(generator, in: repository) == "swift package generate-sbom failed with status 1: boom")
  }

  /// Swift repeats the URLs and the names of the dependencies, with and without `Package.resolved`.
  @Test(arguments: [true, false])
  func removesCredentialsFromAFailure(_ resolved: Bool) throws {
    let files = [".gitignore": ".build/\n"].merging(resolved ? ["Package.resolved": "{}\n"] : [:]) { $1 }
    let repository = try TestRepository(files: files, configuration: Self.json())
    defer { repository.remove() }
    let generator = FakeGenerator()
    generator.result = CommandResult(
      status: 1, output: "",
      error:
        "error: added: 'lib' (https://user:token@example.com/org/Lib.git), 'c.git?key=token' (from 'https://token@example.com/C.git?key=token'), 'd' (ssh://git:token@example.com/D#token), 'e' (git@example.com:org/E.git)"
    )
    let message = try failure(generator, in: repository)
    #expect(
      message.hasSuffix(
        "swift package generate-sbom failed with status 1: error: added: 'lib' (https://example.com/org/Lib.git), 'c.git' (from 'https://example.com/C.git'), 'd' (ssh://git@example.com/D), 'e' (git@example.com:org/E.git)"
      ), "\(message)")
    #expect(message.hasPrefix("Generating the SBOM needs Package.resolved") == !resolved)
  }

  @Test(arguments: [
    ("https://user:SEC/RET@example.com/acme/alpha.git", "https://example.com/acme/alpha.git"),
    ("https://user:SEC?RET@example.com/acme/alpha.git", "https://example.com/acme/alpha.git"),
    ("https://user:SEC#RET@example.com/acme/alpha.git", "https://example.com/acme/alpha.git"),
    ("https://user:12/RET@example.com/acme/alpha.git", "https://example.com/acme/alpha.git"),
    ("https://user:S@EC/RET@example.com/acme/alpha.git", "https://example.com/acme/alpha.git"),
    ("ssh://git:SEC/RET@example.com/acme/alpha.git", "ssh://git@example.com/acme/alpha.git"),
    ("https://example.com/@scope", "https://example.com/@scope"), ("ssh://git@example.com:22/a@b", "ssh://git@example.com:22/a@b"),
    ("https://example.com:8443/a.git", "https://example.com:8443/a.git"),
  ])
  func removesAPasswordWithRawCharactersFromAFailure(_ url: String, _ expected: String) {
    let generator = FakeGenerator()
    for (start, end) in [("(", ")"), ("'", "'"), ("\"", "\""), ("", " by git@example.com")] {
      generator.result = CommandResult(status: 1, output: "", error: "error: from \(start)\(url)\(end)")
      let message = thrownError { _ = try generate(generator) }?.message ?? ""
      #expect(message.hasSuffix("error: from \(start)\(expected)\(end)"), "\(message)")
    }
  }

  @Test func refusesAChangedCheckout() throws {
    let repository = try repository()
    defer { repository.remove() }
    let generator = FakeGenerator()
    generator.during = { try "[]".write(to: $0.appendingPathComponent("Package.resolved"), atomically: true, encoding: .utf8) }
    let message = try failure(generator, in: repository)
    #expect(message.hasPrefix("Generating the SBOM changed the checkout (1 path):"), "\(message)")
  }

  @Test func refusesAnAssetWithTheSameName() throws {
    let repository = try repository(
      Self.json(assets: ".build/*").replacingOccurrences(of: "echo zip", with: "touch .build/sbom.cdx.json && echo zip"))
    defer { repository.remove() }
    #expect(
      try failure(FakeGenerator(), in: repository) == "Two assets are named sbom.cdx.json. Each attached file needs a distinct name.")
  }

  // MARK: Container Images

  private static func image(_ name: String, _ architecture: String, _ system: OperatingSystem?) throws -> SBOMGenerator.Image {
    let layer = ImageArchive.tar([("app", Data("\(architecture) \(system?.id ?? "")".utf8))])
    let config = ContainerBlob(mediaType: ContainerImage.configType, data: ImageArchive.config(architecture: architecture, layers: [layer]))
    let blob = ContainerBlob(mediaType: ContainerImage.layerType, data: Gzip.compress(layer))
    let image = ContainerImage(config: config, layers: [blob], os: "linux", architecture: architecture, variant: nil)
    return SBOMGenerator.Image(name: name, image: image, system: system)
  }

  @Test func describesImagesWithThePackagesOfTheirOperatingSystem() throws {
    func debian(_ architecture: String) -> OperatingSystem {
      func package(_ name: String, _ version: String, _ architecture: String, source: String?) -> OperatingSystem.Package {
        OperatingSystem.Package(kind: .deb, name: name, version: version, architecture: architecture, source: source, license: nil)
      }
      return OperatingSystem(
        id: "debian", version: "13",
        packages: [
          package("tzdata", "1:2026c-0+deb13u1", "all", source: nil),
          package("libc6", "2.41-12+b1", architecture, source: "glibc@2.41-12"),
        ])
    }
    let wolfi = OperatingSystem(
      id: "wolfi", version: nil,
      packages: [.init(kind: .apk, name: "PQC-musl", version: "1-r0", architecture: "x86_64", source: nil, license: "MIT")])
    let images = [
      try Self.image("ghcr.io/example/widget", "amd64", debian("amd64")),
      try Self.image("ghcr.io/example/widget", "arm64", debian("arm64")),
      try Self.image("docker.io/example/scratch", "amd64", nil), try Self.image("docker.io/example/wolfi", "amd64", wolfi),
    ]
    let data = try generate(images: images)
    #expect(try generate(images: images.reversed()) == data)
    let (document, plain) = (try Document(data), try Document(generate()))
    #expect(document.serialNumber != plain.serialNumber)

    let urls = zip(images, ["ghcr.io", "ghcr.io", "docker.io", "docker.io"]).map { image, registry in
      let name = image.name.split(separator: "/").last ?? ""
      return "pkg:oci/\(name)@\(image.digest)?arch=\(image.architecture)&repository_url=\(registry)%2Fexample%2F\(name)"
    }
    let zone = "pkg:deb/debian/tzdata@1:2026c-0%2Bdeb13u1?arch=all&distro=debian-13"
    func libc(_ architecture: String) -> String {
      "pkg:deb/debian/libc6@2.41-12%2Bb1?arch=\(architecture)&distro=debian-13&upstream=glibc%402.41-12"
    }
    let musl = "pkg:apk/wolfi/pqc-musl@1-r0?arch=x86_64&distro=wolfi"
    #expect(document.graph[urls[0]] == ["os/debian-13", libc("amd64"), zone])
    #expect(document.graph[urls[1]] == ["os/debian-13", libc("arm64"), zone])
    #expect(document.graph[urls[2]] == [])
    #expect(document.graph[urls[3]] == ["os/wolfi", musl])
    // The package keeps its own dependencies.
    let main = document.metadata.component.reference
    #expect(document.graph[main] == ((plain.graph[main] ?? []) + urls).sorted())

    // A package of two images is one component, and each reference has one.
    let references = document.components.map(\.reference)
    #expect(references == references.sorted())
    #expect(Set(references).count == references.count)
    #expect(Set(references).union([main]) == Set(document.graph.keys))
    #expect(references.count == plain.components.count + 4 + 2 + 4)
    let widget = try #require(document.components.first { $0.reference == urls[1] })
    #expect([widget.type, widget.name, widget.version, widget.purl] == ["container", "ghcr.io/example/widget", "1.3.0", urls[1]])
    #expect(widget.description == "Container image for linux/arm64")
    let system = try #require(document.components.first { $0.reference == "os/debian-13" })
    #expect([system.type, system.name, system.version, system.purl] == ["operating-system", "debian", "13", nil])
    let package = try #require(document.components.first { $0.reference == musl })
    #expect([package.type, package.name, package.version, package.purl] == ["library", "PQC-musl", "1-r0", musl])
    #expect(String(decoding: data, as: UTF8.self).contains(#""name" : "MIT""#))
  }

  /// A repository whose release has one image for two registries, one of them with a pattern that matches each file.
  private func imageRepository(_ layer: Data) throws -> TestRepository {
    let copy = "mkdir -p .build && cp $(git rev-parse --git-common-dir)/../../image.tar .build/image.tar"
    let repository = try TestRepository(
      files: [".gitignore": ".build/\n"],
      configuration: """
        { "sbom": \(Self.generated), "assets": [".build/*.tar"], "artifact-check-command": ["true"],
          "package-command": ["sh", "-c", "\(copy)"], "destinations": ["github", "container"],
          "channels": { "next": {} },
          "containers": [{ "registry": "ghcr.io", "repository": "me/tool", "images": ["*.tar"] },
                         { "registry": "ghcr.io", "repository": "me/other", "images": ["*"] }] }
        """)
    try ImageArchive.saved(layers: [layer]).write(to: repository.directory.appendingPathComponent("image.tar"))
    return repository
  }

  private static let alpineLayer = ImageArchive.tar([
    ("etc/os-release", Data("ID=alpine\nVERSION_ID=3.25.1\n".utf8)),
    ("lib/apk/db/installed", Data("P:musl\nV:1.2.6-r2\nA:x86_64\n\n".utf8)),
  ])

  private func workflow(
    _ repository: TestRepository, host: FakeHost, attester: FakeAttester?, registry: FakeRegistry, fetcher: Fetcher? = nil
  ) throws -> ReleaseWorkflow {
    let configuration = try Configuration.load(from: repository.work)
    let containers = ContainerPublisher(
      targets: configuration.containers, runner: ProcessRunner(), registry: { _ in registry }, report: { _ in })
    return ReleaseWorkflow(
      root: repository.work, configuration: configuration, runner: FakeGenerator(), host: host, fetcher: fetcher, attester: attester,
      containers: containers, report: { _ in })
  }

  @Test(arguments: [false, true])
  func listsTheImagesOfARelease(_ rerun: Bool) throws {
    let repository = try imageRepository(Self.alpineLayer)
    defer { repository.remove() }
    let (host, attester, registry) = (FakeHost(), FakeAttester(), FakeRegistry())
    attester.kinds = [.sbom]
    let version = try #require(Version("1.3.0"))
    let workflow = try workflow(repository, host: host, attester: attester, registry: registry)
    if rerun {
      host.failToCreate = true
      #expect(thrownError { try workflow.run(bump: nil, date: date, dryRun: false) } != nil)
      #expect(registry.writes.isEmpty)
      host.failToCreate = false
    }
    try workflow.run(bump: rerun ? .exact(version) : nil, date: date, dryRun: false)
    #expect(registry.digest("1.3.0") != nil)
    let document = try Document(#require(attester.sboms.compactMap { $0 }.first))
    let images = document.components.filter { $0.type == "container" }
    #expect(Set(images.map(\.name)) == ["ghcr.io/me/tool", "ghcr.io/me/other"])
    let musl = "pkg:apk/alpine/musl@1.2.6-r2?arch=x86_64&distro=alpine-3.25.1"
    for image in images { #expect(document.graph[image.reference] == ["os/alpine-3.25.1", musl]) }

    // The pattern that matches each file does not take the SBOM for an image in a later push either.
    let fetcher = FakeFetcher()
    let files = [
      ("image.tar", ImageArchive.saved(layers: [Self.alpineLayer])),
      ("sbom.cdx.json", try #require(attester.sboms.compactMap { $0 }.first)),
    ]
    let inventory = AssetInventory(
      name: "remote", version: "1.3.0", commit: try #require(try repository.git.remoteTag(remote: "origin", tag: "1.3.0")),
      assets: files.map { ReleaseAsset(name: $0.0, size: $0.1.count, sha256: SHA256.hex($0.1)) })
    fetcher.releaseFiles =
      files.map { FetchedFile(name: $0.0, data: $0.1) }
      + [FetchedFile(name: "remote-1.3.0.assets.json", data: try JSONEncoder().encode(inventory))]
    let later = FakeRegistry()
    try self.workflow(repository, host: host, attester: nil, registry: later, fetcher: fetcher)
      .publishContainers(version: version, dryRun: false)
    #expect(later.digest("1.3.0") == registry.digest("1.3.0"))
  }

  @Test(arguments: ["1.4.0-rc.1", nil])
  func listsNoImagesInAPrereleaseOrAChannelBuild(_ version: String?) throws {
    // An image that cannot be listed does not stop them, because it is not published.
    let repository = try imageRepository(ImageArchive.tar([("var/lib/rpm/rpmdb.sqlite", Data("rpm".utf8))]))
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let (attester, registry) = (FakeAttester(), FakeRegistry())
    attester.kinds = [.sbom]
    try workflow(repository, host: FakeHost(), attester: attester, registry: registry).run(
      bump: version.flatMap { Version($0) }.map { .exact($0) }, date: date, dryRun: false, channel: version == nil ? "next" : nil)
    let document = try Document(#require(attester.sboms.compactMap { $0 }.first))
    #expect(!document.components.contains { $0.type == "container" })
    #expect(registry.writes.isEmpty)
  }

  @Test(arguments: [true, false])
  func stopsAReleaseOfAnImageThatItCannotList(_ dryRun: Bool) throws {
    let repository = try imageRepository(ImageArchive.tar([("var/lib/rpm/rpmdb.sqlite", Data("rpm".utf8))]))
    defer { repository.remove() }
    let (host, registry) = (FakeHost(), FakeRegistry())
    let before = try repository.gitRemote("show-ref")
    let message =
      thrownError {
        try workflow(repository, host: host, attester: FakeAttester(), registry: registry).run(bump: nil, date: date, dryRun: dryRun)
      }?.message ?? ""
    #expect(
      message.hasPrefix(
        "Cannot read the image image.tar. Its operating system packages cannot be listed, because spr cannot read var/lib/rpm/rpmdb.sqlite. Set sbom to the path of an SBOM that the project builds."
      ), "\(message)")
    #expect(try repository.gitRemote("show-ref") == before)
    #expect(host.uploads.isEmpty)
    #expect(registry.writes.isEmpty)
  }

  // MARK: The Real Command

  /// Whether this toolchain has the command and can build a manifest in the directory for temporary files.
  static let hasCommand: Bool = {
    let runner = ProcessRunner()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("spr-probe-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    guard (try? RealPackage.write("Probe", in: root)) != nil else { return false }
    let options = ["package", "--scratch-path", root.appendingPathComponent("build").path]
    return ["describe", "generate-sbom"].allSatisfy { command in
      let arguments = options + [command] + (command == "describe" ? [] : ["--help"])
      return (try? runner.run("swift", arguments, in: root.appendingPathComponent("Probe")))?.status == 0
    }
  }()

  /// Keeps the packages of the test out of the cache of the user.
  private struct UncachedRunner: CommandRunner {
    func run(_ executable: String, _ arguments: [String], in directory: URL) throws -> CommandResult {
      let options = executable == "swift" ? ["package", "--disable-dependency-cache"] + arguments.dropFirst() : arguments
      return try ProcessRunner().run(executable, options, in: directory)
    }
  }

  /// Swift packages in directories, which are Git repositories with the version 1.0.0.
  private enum RealPackage {
    static func write(_ name: String, dependencies: [String] = [], tests: [String] = [], in root: URL) throws {
      func list(_ names: [String]) -> String { names.map { "\"\($0)\"" }.joined(separator: ", ") }
      let packages = (dependencies + tests).map { ".package(url: \"\(root.appendingPathComponent($0).absoluteString)\", from: \"1.0.0\")" }
      let files = [
        "Package.swift": """
        // swift-tools-version:6.0
        import PackageDescription
        let package = Package(
          name: "\(name)", products: [.library(name: "\(name)", targets: ["\(name)"])],
          dependencies: [\(packages.joined(separator: ", "))],
          targets: [
            .target(name: "\(name)", dependencies: [\(list(dependencies))]),
            .testTarget(name: "\(name)Tests", dependencies: [\(list(tests))]),
          ])
        """, "Sources/\(name)/a.swift": "public let value = 1\n", "Tests/\(name)Tests/a.swift": "let value = 1\n",
      ]
      for (path, text) in files {
        let file = root.appendingPathComponent(name).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
      }
    }

    static func create(_ name: String, dependencies: [String] = [], tests: [String] = [], in root: URL) throws {
      try write(name, dependencies: dependencies, tests: tests, in: root)
      let directory = root.appendingPathComponent(name)
      let identity = ["-c", "user.name=T", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false"]
      for arguments in [["init", "--quiet"], ["add", "--all"], ["commit", "--quiet", "--message", "A"], ["tag", "1.0.0"]] {
        try ProcessRunner().output("git", identity + arguments, in: directory)
      }
    }
  }

  /// The check fetches no dependency, also in a toolchain without the command, which looks for a plugin.
  @Test func checksWithoutChangingTheCheckout() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("spr-check-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try RealPackage.create("Deep", in: root)
    try RealPackage.create("Widget", dependencies: ["Deep"], in: root)
    let widget = root.appendingPathComponent("Widget")
    let error = thrownError { try SBOMGenerator(runner: UncachedRunner(), root: widget).check() }
    if let error {
      #expect(error.message.hasPrefix("Generating the SBOM needs the generate-sbom command of Swift 6.4 or later."))
      #expect(!error.message.contains("Fetching"))
    }
    #expect(try ProcessRunner().output("git", ["status", "--porcelain", "--ignored"], in: widget) == "")
  }

  /// The dependencies are Git repositories in directories, so the test needs no network.
  @Test(.enabled(if: hasCommand, "Needs swift package generate-sbom, from Swift 6.4."))
  func generatesWithTheRealCommand() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("spr-real-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try RealPackage.create("Deep", in: root)
    try RealPackage.create("Lib", dependencies: ["Deep"], in: root)
    try RealPackage.create("OnlyTests", in: root)
    try RealPackage.create("Widget", dependencies: ["Lib"], tests: ["OnlyTests"], in: root)
    let runner = UncachedRunner()
    let widget = root.appendingPathComponent("Widget")
    let generator = SBOMGenerator(runner: runner, root: widget)
    try generator.check()
    let missing = thrownError { _ = try generator.generate(Self.subject()) }?.message
    #expect(missing?.hasPrefix("Generating the SBOM needs Package.resolved,") == true, "\(missing ?? "No error.")")
    #expect(try runner.output("git", ["status", "--porcelain", "--ignored"], in: widget) == "")

    try runner.output("swift", ["package", "--scratch-path", root.appendingPathComponent("build").path, "resolve"], in: widget)
    let copy = root.appendingPathComponent("elsewhere/Copy")
    try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: widget, to: copy)
    let data = try generator.generate(Self.subject())
    #expect(try runner.output("git", ["status", "--porcelain", "--ignored"], in: widget) == "?? Package.resolved")
    #expect(try generator.generate(Self.subject()) == data)
    #expect(try SBOMGenerator(runner: runner, root: copy).generate(Self.subject()) == data)

    let document = try Document(data)
    let main = document.metadata.component
    #expect(
      [main.name, main.version, main.purl, main.type] == ["widget", "1.3.0", "pkg:swift/github.com/example/widget@1.3.0", "library"])
    #expect(document.components.map(\.purl) == ["pkg:swift/deep@1.0.0", "pkg:swift/lib@1.0.0"])
    #expect(document.graph == [main.reference: ["lib"], "lib": ["deep"], "deep": []])
    #expect(!String(decoding: data, as: UTF8.self).contains(root.lastPathComponent))
    let file = root.appendingPathComponent("sbom.cdx.json")
    try data.write(to: file)
    #expect(try SBOM(contentsOf: file).predicateType == "https://cyclonedx.org/bom")
  }
}
