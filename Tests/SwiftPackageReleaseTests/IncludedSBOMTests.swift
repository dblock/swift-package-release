import Foundation
import Testing

@testable import SwiftPackageRelease

/// The files of the project that a generated SBOM includes.
@Suite struct IncludedSBOMTests {
  typealias JSON = [String: Any]

  /// What `npm sbom` writes, with a private registry, and with fields that not every tool writes.
  private static func portal(_ edit: (inout JSON) -> Void = { _ in }) -> JSON {
    var document: JSON = [
      "$schema": "http://cyclonedx.org/schema/bom-1.5.schema.json", "bomFormat": "CycloneDX", "specVersion": "1.5",
      "serialNumber": "urn:uuid:487cd0ca-8122-459b-839d-e78c136eefe7", "version": 1,
      "metadata": [
        "timestamp": "2026-12-25T10:54:32.004Z", "tools": [["vendor": "npm", "name": "cli", "version": "11.0.0"]],
        "component": ["bom-ref": "portal@1.0.0", "type": "library", "name": "portal", "version": "1.0.0"],
      ] as JSON,
      "components": [ms()],
      "dependencies": [
        ["ref": "portal@1.0.0", "dependsOn": ["ms@2.1.3"]] as JSON, ["ref": "ms@2.1.3", "dependsOn": ["inner"]] as JSON,
      ],
    ]
    edit(&document)
    return document
  }

  private static func ms(_ changes: JSON = [:]) -> JSON {
    let component: JSON = [
      "bom-ref": "ms@2.1.3", "type": "library", "name": "ms", "version": "2.1.3", "purl": "pkg:npm/ms@2.1.3",
      "externalReferences": [["type": "distribution", "url": "https://user:secret@npm.example/ms-2.1.3.tgz"]],
      "evidence": ["occurrences": [["location": "/home/builder/ms"]]], "signature": ["algorithm": "ES256", "value": "c2lnbmVk"],
      "components": [["bom-ref": "inner", "type": "file", "name": "index.js"]],
    ]
    return component.merging(changes) { $1 }
  }

  private static func linked() -> JSON {
    [
      "bomFormat": "CycloneDX", "specVersion": "1.6",
      "components": [
        ["type": "library", "name": "musl", "version": "1.2.5"],
        ["type": "library", "name": "zlib", "version": "1.3.1", "bom-ref": "ms@2.1.3"],
      ],
    ]
  }

  private static func text(_ value: Any) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
  }

  private static func inDirectory<Result>(_ files: [String: Data], _ body: (URL) throws -> Result) throws -> Result {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("spr-include-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for (path, data) in files {
      let file = root.appendingPathComponent(path)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: file)
    }
    return try body(root)
  }

  private static func read(_ data: Data) throws -> IncludedSBOM {
    try inDirectory(["portal.cdx.json": data]) { try IncludedSBOM("portal.cdx.json", in: $0) }
  }

  private static func read(_ document: JSON) throws -> IncludedSBOM { try read(JSONSerialization.data(withJSONObject: document)) }

  /// A generated SBOM with the two files, in the order given.
  private static func generate(_ portal: JSON, reversed: Bool = false) throws -> Data {
    let files = try ["linked.cdx.json": linked(), "portal.cdx.json": portal].mapValues { try JSONSerialization.data(withJSONObject: $0) }
    return try inDirectory(files) { root in
      let names = files.keys.sorted()
      return try generate(try (reversed ? names.reversed() : names).map { try IncludedSBOM($0, in: root) })
    }
  }

  private static func generate(_ included: [IncludedSBOM]) throws -> Data {
    let subject = SBOMGenerator.Subject(name: "widget", version: "1.3.0", remoteURL: "git@github.com:example/widget.git", date: 1)
    let document = try JSONSerialization.data(withJSONObject: FakeGenerator.document(package: "widget"))
    return try SBOMGenerator.normalize(document, subject, included: included)
  }

  // MARK: Configuration

  private func decode(_ include: String) throws -> Configuration {
    let sbom = #"{ "generate": "cyclonedx", "include": \#(include) }"#
    return try JSONDecoder().decode(Configuration.self, from: Data(SBOMGeneratorTests.json(sbom).utf8))
  }

  @Test func readsTheEntries() throws {
    let configuration = try decode(#"[".build/portal.cdx.json", "./linked.cdx.json", "sboms/**/*.json", "linked.cdx.json"]"#)
    #expect(
      configuration.sbom
        == .generate(
          .cyclonedx, include: [".build/portal.cdx.json", "linked.cdx.json", "sboms/**/*.json", "linked.cdx.json"]))
    #expect(configuration.sbom?.fileName == "sbom.cdx.json")
    #expect(try decode("[]").sbom == .generate(.cyclonedx))
    #expect(try decode("null").sbom == .generate(.cyclonedx))
  }

  @Test(arguments: [
    ("/etc/a.json", #"sbom includes "/etc/a.json", which must be a path or a glob inside the package, such as .build/portal.cdx.json."#),
    ("../a.json", #"sbom includes "../a.json", which must be a path or a glob inside the package, such as .build/portal.cdx.json."#),
    ("a/{b,../c}", #"sbom includes "a/{b,../c}", which must be a path or a glob inside the package, such as .build/portal.cdx.json."#),
    ("", #"sbom includes "", which must be a path or a glob inside the package, such as .build/portal.cdx.json."#),
    ("https://user:secret@host/[", "sbom includes a URL with a password, and it must be a path or a glob inside the package."),
    ("https:/.//user:secret@host/a.json", "sbom includes a URL with a password, and it must be a path or a glob inside the package."),
    ("a/**.json", #"sbom includes "a/**.json", where ** must stand alone between slashes."#),
    ("a[.json", #"sbom includes "a[.json", which is not a glob. The glob "a[.json" has a [ without a closing ]."#),
    ("a#b.json", "sbom includes the file a#b.json, whose name cannot have a #. Rename it."),
  ])
  func refusesAnEntry(_ entry: String, _ expected: String) {
    #expect(thrownError { _ = try decode(#"["\#(entry)"]"#) }?.message == "Invalid spr.json: \(expected)")
  }

  @Test func refusesTwoFilesWithTheSameName() throws {
    #expect(
      thrownError { _ = try decode(#"["a/x.json", "b/x.json"]"#) }?.message
        == "Invalid spr.json: sbom includes two files with the name x.json. Rename one.")
    try Self.inDirectory(["a/x.json": Data(), "b/x.json": Data()]) { root in
      #expect(
        thrownError { _ = try IncludedSBOM.select(["*/x.json"], in: root) }?.message
          == "sbom includes two files with the name x.json. Rename one.")
    }
  }

  // MARK: Files

  @Test(arguments: [
    ("https%3A%2F%2Fuser%3Asecret%40host.cdx.json", "*.cdx.json"), ("https%3A%2F%2Fuser%3Asecret%40host/a.json", "*/a.json"),
    ("https%3A%2F%2Fuser%3Ase/cret%40host/a.json", "**/a.json"),
  ])
  func refusesAPathWithAPassword(_ path: String, _ pattern: String) throws {
    let expected = "sbom includes a file whose path has a URL with a password. Rename it."
    try Self.inDirectory([path: Data()]) { root in
      #expect(thrownError { _ = try IncludedSBOM.select([pattern], in: root) }?.message == expected)
      // A symbolic link is an error of its own, which shows the path.
      let file = root.appendingPathComponent(path)
      try FileManager.default.removeItem(at: file)
      try FileManager.default.createSymbolicLink(atPath: file.path, withDestinationPath: "other")
      #expect(thrownError { _ = try IncludedSBOM.select([pattern], in: root) }?.message == expected)
    }
  }

  @Test func ignoresAPasswordInAPathThatItDoesNotInclude() throws {
    try Self.inDirectory(["https%3A%2F%2Fuser%3Asecret%40host/b.json": Data(), "a/a.json": Data()]) { root in
      let paths = try IncludedSBOM.select(["*/a.json"], in: root)
      #expect(paths == ["a/a.json"])
    }
  }

  /// The root user can read every file.
  @Test(.enabled(if: getuid() != 0)) func saysThatAFileCannotBeRead() throws {
    try Self.inDirectory(["a.json": Data("{}".utf8), "https%3A%2F%2Fuser%3Asecret%40host/a.json": Data()]) { root in
      let manager = FileManager.default
      try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: root.appendingPathComponent("a.json").path)
      #expect(
        thrownError { _ = try IncludedSBOM("a.json", in: root) }?.message
          == "Cannot include a.json in the generated SBOM: it cannot be read. Check its permissions.")
      let directory = root.appendingPathComponent("https%3A%2F%2Fuser%3Asecret%40host").path
      defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory) }
      // Without the second permission, the directory can be listed, but its files cannot be read.
      for permissions in [0, 0o444] {
        try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: directory)
        #expect(
          thrownError { _ = try IncludedSBOM.select(["*/a.json"], in: root) }?.message
            == "sbom includes a file whose path has a URL with a password. Rename it.")
      }
    }
  }

  @Test func findsTheFiles() throws {
    let files = ["b.json", "a.json", ".build/.hidden.json", ".build/deep/c.json", "[id].json", "i.json", "[d]/e.json"]
    try Self.inDirectory(Dictionary(uniqueKeysWithValues: files.map { ($0, Data()) })) { root in
      #expect(try IncludedSBOM.select(["b.json", "a.json", "[ab].json"], in: root) == ["a.json", "b.json"])
      #expect(try IncludedSBOM.select([".build/**/*.json"], in: root) == [".build/.hidden.json", ".build/deep/c.json"])
      // An existing name with the characters of a glob is that name too.
      #expect(try IncludedSBOM.select(["[id].json"], in: root) == ["[id].json", "i.json"])
      #expect(try IncludedSBOM.select(["[d]/e.json"], in: root) == ["[d]/e.json"])
      #expect(
        thrownError { _ = try IncludedSBOM.select(["*.xml"], in: root) }?.message
          == #"sbom includes "*.xml", which matches no file. Build it in the package-command, or download it."#)
      #expect(
        thrownError { _ = try IncludedSBOM.select([".build/deep"], in: root) }?.message
          == #"sbom includes ".build/deep", which matches only directories."#)
      try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link.json").path, withDestinationPath: "a.json")
      #expect(
        thrownError { _ = try IncludedSBOM.select(["*.json"], in: root) }?.message
          == "The file link.json that sbom includes is a symbolic link. It must be a regular file.")
      try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("linked").path, withDestinationPath: ".build/deep")
      #expect(
        thrownError { _ = try IncludedSBOM.select(["linked/c.json"], in: root) }?.message
          == #"sbom includes "linked/c.json", but linked is a symbolic link, which spr does not follow. Name the real directory."#)
    }
  }

  // MARK: Documents

  @Test func addsTheComponentsAndDependencies() throws {
    let data = try Self.generate(Self.portal())
    let (document, plain) = (try Document(data), try Document(Self.generate([])))
    let added = document.components.map(\.reference).filter { !plain.components.map(\.reference).contains($0) }
    // The same reference in two files names two components.
    let names = [
      "linked.cdx.json#/components/0", "linked.cdx.json#ms@2.1.3", "portal.cdx.json#ms@2.1.3", "portal.cdx.json#portal@1.0.0",
    ]
    #expect(added == names)
    #expect(document.components.count == plain.components.count + 4)
    let raw = try #require(try JSONSerialization.jsonObject(with: data) as? JSON)
    let ms = try #require((raw["components"] as? [JSON])?.first { $0["bom-ref"] as? String == names[2] })
    let expected: JSON = [
      "bom-ref": "portal.cdx.json#ms@2.1.3", "type": "library", "name": "ms", "version": "2.1.3", "purl": "pkg:npm/ms@2.1.3",
      "externalReferences": [["type": "distribution", "url": "https://npm.example/ms-2.1.3.tgz"]],
      "components": [["bom-ref": "portal.cdx.json#inner", "type": "file", "name": "index.js"]],
    ]
    #expect(try Self.text(ms) == Self.text(expected))
    // The package depends on the main component of a file, or on each component of a file without one.
    let root = document.metadata.component.reference
    let packages = try #require(plain.graph[root])
    #expect(document.graph[root] == (packages + [names[0], names[1], names[3]]).sorted())
    #expect(document.graph[names[3]] == [names[2]])
    #expect(document.graph[names[2]] == ["portal.cdx.json#inner"])
    #expect(document.metadata.timestamp == plain.metadata.timestamp)
    #expect(document.metadata.tools.components.count == plain.metadata.tools.components.count)
  }

  @Test func givesTheSameBytesAfterAnotherRunOfTheTool() throws {
    let data = try Self.generate(Self.portal())
    let again = Self.portal { document in
      document["serialNumber"] = "urn:uuid:00000000-0000-4000-8000-000000000000"
      var metadata = document["metadata"] as? JSON
      metadata?["timestamp"] = "2027-01-01T00:00:00.000Z"
      document["metadata"] = metadata
      document["annotations"] = [["subjects": ["portal@1.0.0"], "text": "This file was written on Friday."] as JSON]
    }
    #expect(try Self.generate(again) == data)
    #expect(try Self.generate(Self.portal(), reversed: true) == data)
  }

  @Test func leavesOutThePackageURLOfAPrivatePackage() throws {
    func component(_ name: String, _ url: String, _ isPrivate: Bool) -> JSON {
      [
        "bom-ref": "\(name)@1.0.0", "type": "library", "name": name, "version": "1.0.0", "purl": url,
        "properties": [["name": "cdx:npm:package:private", "value": "\(isPrivate)"]],
      ]
    }
    // The package URL of a Git dependency has the repository.
    let git = "pkg:npm/tool@1.0.0?vcs_url=git%2Bssh%3A%2F%2Fgit%40github.com%2Fexample%2Ftool.git%23abc"
    let components = [
      component("workspace", "pkg:npm/workspace@1.0.0", true), component("public", "pkg:npm/public@1.0.0", false),
      component("tool", git, true),
    ]
    let file = try Self.read(
      Self.portal {
        $0["metadata"] = ["component": component("portal", "pkg:npm/portal@1.0.0", true)]
        $0["components"] = components
        $0["dependencies"] = nil
      })
    #expect(file.roots == ["portal.cdx.json#portal@1.0.0"])
    #expect(file.components.map { $0["version"] as? String } == ["1.0.0", "1.0.0", "1.0.0", "1.0.0"])
    #expect(
      file.components.map { $0["purl"] as? String } == [
        nil, nil, "pkg:npm/public@1.0.0", git.replacingOccurrences(of: "git%40", with: ""),
      ])
    // npm before 11.1 lists a private package beside the one of the registry with the same name and version.
    let error = thrownError {
      _ = try Self.read(Self.portal { $0["components"] = components + [component("workspace", "pkg:npm/workspace@1.0.0", false)] })
    }
    #expect(
      error?.message
        == #"Cannot include portal.cdx.json in the generated SBOM: it lists "workspace@1.0.0" both as a private package and as a public one; rename the private package."#
    )
  }

  @Test func mergesCopiesOfAPackage() throws {
    func copy(_ directory: String, _ changes: JSON) -> JSON {
      let component: JSON = [
        "bom-ref": "ms@2.0.0", "type": "library", "name": "ms", "version": "2.0.0", "purl": "pkg:npm/ms@2.0.0",
        "properties": [["name": "cdx:npm:package:path", "value": directory]],
      ]
      return component.merging(changes) { $1 }
    }
    func document(_ second: JSON) -> JSON {
      [
        "bomFormat": "CycloneDX", "specVersion": "1.5",
        "components": [
          copy("a/ms", ["scope": "optional"]), second, ["bom-ref": "a", "type": "library", "name": "a"],
          ["bom-ref": "b", "type": "library", "name": "b"],
        ],
        "dependencies": [["ref": "ms@2.0.0", "dependsOn": ["a"]] as JSON, ["ref": "ms@2.0.0", "dependsOn": ["b"]] as JSON],
      ]
    }
    // A component without a scope is required.
    for scope in [["scope": "required"], [:]] {
      let file = try Self.read(document(copy("b/ms", scope.merging(["copyright": "Someone"]) { $1 })))
      #expect(file.components.count == 3)
      let merged = copy(
        "",
        [
          "bom-ref": "portal.cdx.json#ms@2.0.0", "scope": "required", "copyright": "Someone",
          "properties": ["a/ms", "b/ms"].map { ["name": "cdx:npm:package:path", "value": $0] },
        ])
      #expect(try Self.text(file.components[0]) == Self.text(merged))
      #expect(file.dependencies == ["portal.cdx.json#ms@2.0.0": ["portal.cdx.json#a", "portal.cdx.json#b"]])
    }
    // Another package cannot have the same reference.
    #expect(
      thrownError { _ = try Self.read(document(copy("b/ms", ["version": "2.1.3"]))) }?.message
        == #"Cannot include portal.cdx.json in the generated SBOM: two of its components have the bom-ref "ms@2.0.0"."#)
  }

  @Test func mergesManyCopiesOfAPackage() throws {
    let count = 1_000
    let copies = (0..<count).map { Self.ms(["properties": [["name": "path", "value": "\($0)"]]]) }
    let file = try Self.read(Self.portal { $0["components"] = copies })
    #expect((file.components.last?["properties"] as? [Any])?.count == count)
  }

  @Test func removesCredentialsEverywhere() throws {
    let url =
      "pkg:generic/a@1?download_url=https://host/a&vcs_url=git%2Bhttps%3A%2F%2Fuser%3Asecret%40host%2Fb&repository_url=https://user:secret@host"
    let clean = "pkg:generic/a@1?download_url=https://host/a&vcs_url=git%2Bhttps%3A%2F%2Fhost%2Fb&repository_url=https://host"
    func component(_ reference: String, _ url: String, _ user: String, _ password: String) -> JSON {
      [
        "bom-ref": reference, "type": "library", "name": "a", "purl": url,
        "description": "From https://\(user)host/a and https://other/@scope/b, by me@example.com",
        "supplier": ["url": ["https://\(user)host/"]],
        "properties": [["name": "resolved", "value": "https://\(password)host/a.tgz"]],
      ]
    }
    let file = try Self.read([
      "bomFormat": "CycloneDX", "specVersion": "1.6", "components": [component(url, url, "user:se&cret@", "user:p%40secret@")],
      "dependencies": [["ref": url]],
    ])
    #expect(try Self.text(file.components) == Self.text([component("portal.cdx.json#\(clean)", clean, "", "")]))
    #expect(file.dependencies == ["portal.cdx.json#\(clean)": []])
    // The document keeps them as they are.
    let document = try Document(Self.generate([file]))
    #expect(document.components.contains { $0.purl == clean })
  }

  private static let digest = String(repeating: "0a", count: 32)

  @Test(arguments: [
    ("https://user:pa%2Fss@host/a.tgz", "https://host/a.tgz"),
    ("https://user:pa%23ss@host/a.tgz", "https://host/a.tgz"),
    ("https://user:p%40a%2Fb@host/x", "https://host/x"),
    (#"https://user:pa"ss@host/x"#, "https://host/x"),
    ("https://token@host/x", "https://host/x"),
    ("https://host:8080/@scope/a", "https://host:8080/@scope/a"),
    ("https://user:pw@host:8080/@scope/a", "https://host:8080/@scope/a"),
    ("http://[::1]:80/@scope/a", "http://[::1]:80/@scope/a"),
    ("https://host:8080/a/@scope%2Fb/-/b-1.tgz", "https://host:8080/a/@scope%2Fb/-/b-1.tgz"),
    ("https://host:4873/ms@2.1.3", "https://host:4873/ms@2.1.3"),
    ("http://[::1]/ms@latest", "http://[::1]/ms@latest"),
    ("https://host/ms@latest", "https://host/ms@latest"),
    ("registry+https://host:8443/index#wasi@0.11.0+wasi-preview1", "registry+https://host:8443/index#wasi@0.11.0+wasi-preview1"),
    ("https://host:8443/react@18.2.0-rc.1/index.js", "https://host:8443/react@18.2.0-rc.1/index.js"),
    ("path+file:///src/a@b#0.1.0", "path+file:///src/a@b#0.1.0"),
    ("https://host:8443/a/b@v1.2.3-0.20200101000000-abcdefabcdef", "https://host:8443/a/b@v1.2.3-0.20200101000000-abcdefabcdef"),
    ("https://host:8443/a@v1.2.4-rc.1.0.20200101000000-abcdefabcdef", "https://host:8443/a@v1.2.4-rc.1.0.20200101000000-abcdefabcdef"),
    ("https:///user:secret@host/x", "https:///host/x"),
    ("https://%2Fsecret@host/a", "https://host/a"),
    ("https://%2F:secret@host/a", "https://host/a"),
    ("https:///%2F%2Fuser:secret%40host/a", "https:///host/a"),
    ("https%3A%2F%2F%2Fuser%3Asecret%40host/a", "https%3A%2F%2F%2Fhost/a"),
    ("https://%2F/to%2Fken@host/a", "https://host/a"),
    ("https://%2F/user:se%2Fcret@1.2.3/a", "https://1.2.3/a"),
    ("https://%2Fhost/a", "https://%2Fhost/a"),
    ("https%3A%2F%2Fto\"ken%40host", "https%3A%2F%2Fhost"),
    ("docker://host:5000/a@sha256:\(digest)", "docker://host:5000/a@sha256:\(digest)"),
    ("git+https://user:pw@host:8443/a.git@\(digest)#egg=a", "git+https://host:8443/a.git@\(digest)#egg=a"),
    ("http://localhost:PORT/ by me@example.com", "http://localhost:PORT/ by me@example.com"),
    ("git+ssh://git@github.com/a/b.git@main", "git+ssh://github.com/a/b.git@main"),
    ("git+ssh://git@github.com/a/b.git#1", "git+ssh://github.com/a/b.git#1"),
    ("pkg:npm/a@1?download_url=https://user:se&cret@host/a", "pkg:npm/a@1?download_url=https://host/a"),
    ("pkg:npm/a@1?download_url=https://user:secret%40host/a", "pkg:npm/a@1?download_url=https://host/a"),
    ("pkg:npm/a@1?download_url=https://host&by=me@host", "pkg:npm/a@1?download_url=https://host&by=me@host"),
    (
      "pkg:npm/a@1?repository_url=https://host:8080&vcs_url=git%2Bssh%3A%2F%2Fgit%40host%2Fa",
      "pkg:npm/a@1?repository_url=https://host:8080&vcs_url=git%2Bssh%3A%2F%2Fhost%2Fa"
    ),
    (
      "pkg:npm/a@1?download_url=https%3A%2F%2Fcdn.example%3Fpkg%3Dleft%40pad.example",
      "pkg:npm/a@1?download_url=https%3A%2F%2Fcdn.example%3Fpkg%3Dleft%40pad.example"
    ),
    ("pkg:npm/a@1?download_url=https%3A%2F%2Fu%3Ap%252Fw%40host%2Fa", "pkg:npm/a@1?download_url=https%3A%2F%2Fhost%2Fa"),
  ])
  func removesOnlyCredentials(_ url: String, _ clean: String) throws {
    let file = try Self.read(Self.portal { $0["components"] = [Self.ms(["description": url])] })
    #expect(file.components.last?["description"] as? String == clean)
  }

  @Test(arguments: [
    "https://user:pa/ss@host/x", "https://user:pa#ss@host/x", "https://user:1a?ss@host/x",
    "pkg:npm/a@1?download_url=https%3A%2F%2Fuser%3Apa%2Fss%40host%2Fx",
    // The start of the password looks like a port.
    "https://user:12/ss@host/x", "https://user:/ss@host/x", "https://user:12?ss@host/x", "https://user:12/@ss@host/x",
    "https://user:12/ss%40host/x", "https://user:123456/@host/x", "pkg:npm/a@1?download_url=https%3A%2F%2Fuser%3A12%2Fss%40host%2Fx",
    "https://%2Fuser:12/ss@host/x", "https://%2Fuser:pa/ss@host/x", "https://user:12/ss@1.2.3-0.20200101000000-abcdefabcdef.host/x",
    // It looks like the next qualifier.
    "pkg:npm/a@1?vcs_url=git+https://user:pa&a=ss@host/x", "pkg:npm/a@1?vcs_url=git+https://user:p/a&a=ss@host/x",
    // It has an @ or another URL too.
    "https://user:pa@s/s@host/x", "https://user:pa://ss@host/x",
    "https://user:pa@s/s@1.host/x", "https://user:12/ss@10.0.0.1/x", "https://user:12/ss@1.0.0-a.host/x",
    // A character joins with the one before it.
    "https://user:12/ss@\u{301}host/x", "https://\u{301}user:pa/ss@host/x",
  ])
  func refusesAPasswordThatCannotBeFound(_ url: String) {
    let read = { (fields: JSON) in thrownError { _ = try Self.read(Self.portal { $0["components"] = [Self.ms(fields)] }) }?.message }
    let end = "can have a password that would be published. Percent-encode the characters / ? # @ in the password, or remove the URL."
    #expect(read(["description": url]) == "Cannot include portal.cdx.json in the generated SBOM: a URL of the component \"ms\" \(end)")
    #expect(read(["name": url]) == "Cannot include portal.cdx.json in the generated SBOM: a URL of a component \(end)")
  }

  /// Regular expressions find nothing in such a text.
  @Test func removesCredentialsFromALongText() throws {
    let long = "a://" + String(repeating: "a", count: 600_000)
    let file = try Self.read(Self.portal { $0["components"] = [Self.ms(["description": "\(long) https://user:secret@host/x"])] })
    #expect(file.components.last?["description"] as? String == "\(long) https://host/x")
    let error = thrownError {
      _ = try Self.read(Self.portal { $0["components"] = [Self.ms(["description": "https://user:12/secret@host/\(long)"])] })
    }
    #expect(error?.message.contains("can have a password") == true)
    let many = String(repeating: "https://h:1/", count: 5_000)
    #expect(URLCredentials(many).clean == many)
  }

  /// A field that is only a URL has no spaces, but a description can have an address after a URL.
  @Test(arguments: ["purl", "bom-ref"])
  func readsAFieldThatIsOnlyAURLToItsEnd(_ field: String) throws {
    let read = { (url: String) in
      try Self.read(
        Self.portal {
          $0["components"] = [Self.ms([field: url])]
          $0["dependencies"] = nil
        })
    }
    #expect(thrownError { _ = try read("https://user:se cret@host/x@1") }?.message.contains("can have a password") == true)
    #expect((try read("https://to ken@host/x").components.last?[field] as? String)?.hasSuffix("https://host/x") == true)
  }

  @Test func acceptsWhatItLeavesOut() throws {
    let url = "https://host:8443/a.git@main"
    let changes: JSON = [
      "evidence": ["occurrences": [["location": url]]], "signature": ["value": url], "purl": url,
      "properties": [["name": "cdx:npm:package:private", "value": "true"]],
    ]
    let file = try Self.read(Self.portal { $0["components"] = [Self.ms(changes)] })
    #expect(try !Self.text(file.components).contains("host"))
  }

  @Test(arguments: ["https://user:secret@host/x", "https://user:12/secret@host/x"])
  func refusesAFieldNameWithAPassword(_ url: String) {
    let error = thrownError {
      _ = try Self.read(Self.portal { $0["components"] = [Self.ms(["properties": [["name": "a", url: "b"]]])] })
    }
    #expect(
      error?.message
        == "Cannot include portal.cdx.json in the generated SBOM: a URL of the component \"ms\" can have a password that would be published. Percent-encode the characters / ? # @ in the password, or remove the URL."
    )
  }

  /// Every place whose value an error shows.
  @Test(arguments: [
    "https://user:secret@host/x", "https://user:12/secret@host/x", "https://user:pa/secret@host/x", "https://user:pa secret@host/x",
  ])
  func showsNoPasswordInAnError(_ url: String) throws {
    var documents = [
      Self.portal { $0["specVersion"] = url }, Self.portal { $0["specVersion"] = [url: url] }, Self.portal { $0[url] = ["a"] },
      Self.portal { $0["dependencies"] = [["ref": url]] },
      Self.portal { $0["dependencies"] = [["ref": "ms@2.1.3", "dependsOn": [url]] as JSON] },
      Self.portal { $0["dependencies"] = [["ref": [url: url]]] },
    ]
    let fields: [JSON] = [
      ["type": url], ["name": url, "type": "lib"], ["version": [url]], ["purl": [url: url]], ["bom-ref": [url]],
      ["components": [["type": url, "name": url]]], ["modelCard": ["ref": url]],
    ]
    documents += fields.map { fields in Self.portal { $0["components"] = [Self.ms(fields)] } }
    documents.append(Self.portal { $0["components"] = [Self.ms(["bom-ref": url]), Self.ms(["bom-ref": url, "name": "a"])] })
    for document in documents {
      let message = try #require(thrownError { _ = try Self.read(document) }?.message)
      #expect(!message.contains("secret"), "\(message)")
    }
  }

  // MARK: Errors

  @Test(arguments: [
    ("portal", "it is not JSON."),
    ("", "it is not JSON."),
    ("[]", "it must be CycloneDX JSON of a version from 1.4 to 1.6, and its specVersion is missing."),
    (#"{ "spdxVersion": "SPDX-2.3" }"#, "it must be CycloneDX JSON of a version from 1.4 to 1.6, and its specVersion is missing."),
    (#"{ "bomFormat": "CycloneDX", "specVersion": "1.6" }"#, "it lists no components."),
  ])
  func refusesAFile(_ text: String, _ reason: String) {
    #expect(
      thrownError { _ = try Self.read(Data(text.utf8)) }?.message == "Cannot include portal.cdx.json in the generated SBOM: \(reason)")
  }

  @Test func refusesAFileThatIsTooLarge() {
    #expect(
      thrownError { _ = try Self.read(Data(count: SBOM.limit + 1)) }?.message
        == "Cannot include portal.cdx.json in the generated SBOM: it is larger than 16 MiB.")
  }

  /// A value for a field of the document, or of its first component after a slash, as JSON.
  @Test(arguments: [
    ("specVersion", #""1.7""#, #"it must be CycloneDX JSON of a version from 1.4 to 1.6, and its specVersion is "1.7""#),
    ("specVersion", #""1.3""#, #"it must be CycloneDX JSON of a version from 1.4 to 1.6, and its specVersion is "1.3""#),
    ("components", "{}", "its components are not a list"),
    ("components", #"["ms"]"#, "it has a component without a type or name"),
    ("/name", #""""#, "it has a component without a type or name"),
    ("/type", "null", "it has a component without a type or name"),
    ("/type", #""lib""#, #"the component "ms" has the type "lib", which CycloneDX does not have"#),
    ("/version", "1.2", #"the component "ms" has the version 1.2, which must be text"#),
    (
      "/components", #"[{ "type": "library", "name": "inner", "purl": [] }]"#,
      #"the component "inner" has the purl [], which must be text"#
    ),
    ("/bom-ref", #""portal@1.0.0""#, #"two of its components have the bom-ref "portal@1.0.0""#),
    ("/bom-ref", "5", "it has the bom-ref 5, which must be text"),
    ("/bom-ref", #""""#, #"it has the bom-ref "", which must be text"#),
    ("/cryptoProperties", #"{ "assetType": "algorithm" }"#, "it lists cryptographic assets, which spr does not include"),
    (
      "/licenses", #"[{ "license": { "id": "MIT" } }, { "expression": "Apache-2.0" }]"#,
      "it has a component with a license expression and other licenses; join them in one expression"
    ),
    (
      "/modelCard", #"{ "modelParameters": { "datasets": [{ "ref": "data" }] } }"#,
      #"it has a component that refers to "data", and spr includes only references in dependencies"#
    ),
    ("dependencies", #"{ "ref": "ms@2.1.3" }"#, "its dependencies are not a list"),
    ("dependencies", #"[{ "ref": "other" }]"#, #"its dependencies name "other", which is none of its components"#),
    ("dependencies", "[{}]", "its dependencies name nothing, which is none of its components"),
    (
      "dependencies", #"[{ "ref": "ms@2.1.3", "dependsOn": ["other"] }]"#,
      #"its dependencies name "other", which is none of its components"#
    ),
    ("dependencies", #"[{ "ref": "ms@2.1.3", "dependsOn": "inner" }]"#, "its dependsOn are not a list"),
    (
      "dependencies", #"[{ "ref": "ms@2.1.3", "provides": ["inner"] }]"#,
      "it lists cryptographic assets, which spr does not include"
    ),
    ("services", #"[{ "name": "api" }]"#, "it has services, and spr includes only components and their dependencies"),
    ("vulnerabilities", #"[{ "id": "CVE-1" }]"#, "it has vulnerabilities, and spr includes only components and their dependencies"),
    (
      "compositions", #"[{ "aggregate": "incomplete" }]"#,
      "it has compositions, and spr includes only components and their dependencies"
    ),
  ])
  func refusesADocument(_ field: String, _ json: String, _ reason: String) throws {
    let value = try JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
    let document = Self.portal {
      if field.hasPrefix("/") { $0["components"] = [Self.ms([String(field.dropFirst()): value])] } else { $0[field] = value }
    }
    #expect(thrownError { _ = try Self.read(document) }?.message == "Cannot include portal.cdx.json in the generated SBOM: \(reason).")
  }

  @Test func acceptsEmptyFields() throws {
    let file = try Self.read(
      Self.portal {
        $0["services"] = [Any]()
        $0["compositions"] = NSNull()
        $0["definitions"] = JSON()
      })
    #expect(file.components.count == 2)
  }

  // MARK: Releases

  private func repository(_ include: String, extra: String = "", script: String) throws -> TestRepository {
    let json = SBOMGeneratorTests.json(#"{ "generate": "cyclonedx", "include": \#(include) }"#, extra: extra)
      .replacingOccurrences(of: "echo zip > .build/a.zip", with: "echo zip > .build/a.zip && \(script)")
    let linked = try Self.text(Self.linked())
    return try TestRepository(
      files: [".gitignore": ".build/\n", "Package.resolved": "{}\n", "linked.cdx.json": linked], configuration: json)
  }

  private func workflow(_ repository: TestRepository, host: FakeHost, attester: FakeAttester? = nil) throws -> ReleaseWorkflow {
    ReleaseWorkflow(
      root: repository.work, configuration: try Configuration.load(from: repository.work), runner: FakeGenerator(), host: host,
      attester: attester, report: Capture().reporter)
  }

  /// The package command writes one of the files, and Git has the other.
  @Test(arguments: [nil, "next"])
  func includesTheFilesOfARelease(_ channel: String?) throws {
    let repository = try repository(
      #"[".build/*.cdx.json", "linked.cdx.json"]"#, extra: #" "channels": { "next": {} },"#,
      script: "sed s/1.2.5/1.2.4/ linked.cdx.json > .build/portal.cdx.json")
    defer { repository.remove() }
    try repository.pretendToBeOnGitHub()
    let host = FakeHost()
    let attester = FakeAttester()
    attester.kinds = [.sbom]
    try workflow(repository, host: host, attester: attester).run(bump: nil, date: "2026/12/15", dryRun: false, channel: channel)
    let document = try Document(try #require(attester.sboms.compactMap { $0 }.first))
    #expect(document.components.filter { $0.name == "musl" }.map(\.version) == ["1.2.5", "1.2.4"])
    if channel == nil { #expect(host.uploads == ["a.zip", "sbom.cdx.json", "example-1.3.0.assets.json"]) }
  }

  @Test(arguments: [false, true])
  func stopsAReleaseWithAFileThatItCannotInclude(_ dryRun: Bool) throws {
    let cases = [
      ("true", #"sbom includes ".build/portal.cdx.json", which matches no file. Build it in the package-command, or download it."#),
      ("echo {} > .build/portal.cdx.json", "Cannot include .build/portal.cdx.json in the generated SBOM: "),
    ]
    for (script, expected) in cases {
      let repository = try repository(#"[".build/portal.cdx.json"]"#, script: script)
      defer { repository.remove() }
      let host = FakeHost()
      let attester = FakeAttester()
      let workflow = try workflow(repository, host: host, attester: attester)
      let error = thrownError { try workflow.run(bump: nil, date: "2026/12/15", dryRun: dryRun) }
      #expect(error?.message.hasPrefix(expected) == true, "\(error?.message ?? "none")")
      #expect(try repository.gitRemote("tag").contains("1.3.0") == false)
      #expect(attester.sboms.isEmpty)
      #expect(host.releases.isEmpty)
    }
  }
}
