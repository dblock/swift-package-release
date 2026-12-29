import Foundation

/// Lists the packages that a release depends on as CycloneDX JSON, with the `generate-sbom` command of Swift Package Manager, and the
/// container images of the release with the packages of their operating systems.
struct SBOMGenerator {
  let runner: CommandRunner
  let root: URL

  /// The released package, which the document describes.
  struct Subject {
    let name: String
    let version: String
    /// The URL of the remote, which gives the package URL its host and owner.
    let remoteURL: String
    /// `SOURCE_DATE_EPOCH` of the release.
    let date: Int
  }

  /// A container image of the release, for one platform.
  struct Image {
    /// The registry and the repository that get the image.
    var name: String
    let platform: String
    let architecture: String
    /// The digest of its manifest.
    let digest: String
    /// Nil for an image without one, such as `FROM scratch`.
    let system: OperatingSystem?

    init(name: String, image: ContainerImage, system: OperatingSystem?) {
      self.name = name
      platform = image.platform
      architecture = image.architecture
      digest = image.manifest.digest
      self.system = system
    }
  }

  /// Checks that the toolchain has the command, before anything changes.
  func check() throws {
    try inTemporaryDirectory { directory in
      // Without the command, Swift looks for a plugin with its name, which would fetch the dependencies of the project and write
      // Package.resolved. An empty package has none.
      let package = directory.appendingPathComponent("empty")
      try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
      try Data("// swift-tools-version:6.0\nimport PackageDescription\nlet package = Package(name: \"empty\")\n".utf8)
        .write(to: package.appendingPathComponent("Package.swift"))
      let result = try run(["--package-path", package.path], ["--help"], in: directory)
      guard result.status == 0 else {
        throw ReleaseError(
          "\(Self.failure) needs the generate-sbom command of Swift 6.4 or later. Use a newer toolchain, or set sbom to the path of an SBOM that the project builds. \(result.failure(of: Self.command).message)"
        )
      }
    }
  }

  /// Generates the document from the versions in `Package.resolved`. The same commit and versions give the same bytes, also in
  /// another directory.
  func generate(_ subject: Subject, images: [Image] = [], included: [IncludedSBOM] = []) throws -> Data {
    try inTemporaryDirectory { directory in
      let output = directory.appendingPathComponent("sbom")
      // Without new resolved versions, and with the build in another directory, nothing is written into the checkout.
      let result = try run(
        ["--force-resolved-versions"], ["--sbom-spec", "cyclonedx", "--sbom-output-dir", output.path], in: directory)
      guard result.status == 0 else {
        let failure = result.failure(of: Self.command).message
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.resolved").path) else {
          throw ReleaseError(
            "\(Self.failure) needs Package.resolved, which has the versions of the dependencies. Commit it. If Git ignores it, the package-command can run swift package resolve instead. \(failure)"
          )
        }
        throw ReleaseError(failure)
      }
      // The name of the file has the commit and the time.
      let files = (try? FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)) ?? []
      guard files.count == 1, let file = files.first else {
        throw ReleaseError("\(Self.command.joined(separator: " ")) wrote \(files.count) files instead of one SBOM.")
      }
      return try Self.normalize(try Data(contentsOf: file), subject, images: images, included: included)
    }
  }

  private static let command = ["swift", "package", "generate-sbom"]
  private static let failure = "Generating the SBOM"

  /// Swift repeats the URLs and the names of dependencies in its errors, so what can be a secret there is removed.
  private func run(_ options: [String], _ arguments: [String], in directory: URL) throws -> CommandResult {
    let scratch = directory.appendingPathComponent("build").path
    let result = try runner.run("swift", ["package", "--scratch-path", scratch] + options + ["generate-sbom"] + arguments, in: root)
    func clean(_ text: String) -> String {
      // A password can have a raw slash, question mark or number sign, so this goes on to the last @ of the word.
      Self.withoutCredentials(
        text
          .replacingOccurrences(of: #"(?i)(ssh://[^\s/?#:@'"()]*):[^\s'"()]*@"#, with: "$1@", options: .regularExpression)
          .replacingOccurrences(
            of: #"(?i)([a-z][a-z0-9+.-]*://)(?<!ssh://)[^\s/?#:@'"()]*[:@][^\s'"()]*@"#, with: "$1", options: .regularExpression)
      )
      .replacingOccurrences(of: #"(://[^\s?#'"()]*)#[^\s'"()]*"#, with: "$1", options: .regularExpression)
      .replacingOccurrences(of: #"\?[^\s'"()]+"#, with: "", options: .regularExpression)
    }
    return CommandResult(status: result.status, output: clean(result.output), error: clean(result.error))
  }

  private func inTemporaryDirectory<Result>(_ body: (URL) throws -> Result) throws -> Result {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-sbom-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    return try body(directory)
  }

  // MARK: The Document

  /// Names the released package instead of the checkout, keeps only the packages that its users get, and replaces what comes from
  /// the clock, chance, or the machine.
  static func normalize(_ data: Data, _ subject: Subject, images: [Image] = [], included: [IncludedSBOM] = []) throws -> Data {
    guard var document = try? JSONSerialization.jsonObject(with: data) as? [String: Any], document["bomFormat"] as? String == "CycloneDX",
      var metadata = document["metadata"] as? [String: Any], var main = metadata["component"] as? [String: Any],
      let root = main["bom-ref"] as? String, let components = document["components"] as? [[String: Any]],
      let dependencies = document["dependencies"] as? [[String: Any]]
    else { throw ReleaseError("\(command.joined(separator: " ")) wrote an SBOM that spr cannot read.") }

    let url = packageURL(subject)
    main["name"] = subject.name
    main["version"] = subject.version
    main["purl"] = url
    main["bom-ref"] = url
    // Without products, Swift marks the package as one that only tests use.
    main["scope"] = "required"
    // The commit is there only when a branch is checked out, with the URL of the remote as Git has it.
    main["pedigree"] = nil
    metadata["component"] = main
    metadata["timestamp"] = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(subject.date)))
    metadata["tools"] = nameTools(metadata["tools"])
    document["metadata"] = metadata

    let graph = try packages(root: root, components: components, dependencies: dependencies)
    func reference(_ identity: String) -> String { identity == root ? url : identity }
    var listed =
      try components
      .filter { ($0["bom-ref"] as? String).map { $0 != root && graph[$0] != nil } == true }
      .map(withoutLocalPaths)
    var edges = Dictionary(uniqueKeysWithValues: graph.map { (reference($0.key), Set($0.value.map(reference))) })
    add(images, of: subject, to: &listed, &edges)
    document = document.mapValues(withoutCredentials)
    listed = listed.map { $0.mapValues(withoutCredentials) }
    edges = Dictionary(edges.map { (withoutCredentials($0.key), Set($0.value.map(withoutCredentials))) }) { $0.union($1) }
    // The files of the project come without credentials.
    for file in included {
      listed += file.components
      edges[url, default: []].formUnion(file.roots)
      edges.merge(file.dependencies) { $0.union($1) }
    }
    document["components"] = listed.sorted { ($0["bom-ref"] as? String ?? "") < ($1["bom-ref"] as? String ?? "") }
    document["dependencies"] = edges.sorted { $0.key < $1.key }
      .map { ["ref": $0.key, "dependsOn": $0.value.sorted()] as [String: Any] }

    document["serialNumber"] = nil
    let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
    document["serialNumber"] = serialNumber(try JSONSerialization.data(withJSONObject: document, options: options))
    return try JSONSerialization.data(withJSONObject: document, options: options.union(.prettyPrinted)) + Data("\n".utf8)
  }

  /// The packages that the products of the root package reach, each with the packages it depends on. The generator lists packages
  /// that only tests use as required, so only the products tell them apart. A product is named `package:product`, and both
  /// names can have a colon.
  private static func packages(root: String, components: [[String: Any]], dependencies: [[String: Any]]) throws -> [String: Set<String>] {
    let names = Set(components.filter(isPackage).compactMap { $0["bom-ref"] as? String }).union([root])
    func package(_ reference: String) throws -> String {
      if names.contains(reference) { return reference }
      guard let name = names.filter({ reference.hasPrefix($0 + ":") }).max(by: { $0.count < $1.count }) else {
        // The reference can have a secret, so the message does not repeat it.
        throw ReleaseError("\(command.joined(separator: " ")) wrote an SBOM with a dependency on a package that it does not list.")
      }
      return name
    }
    let tests = Set(components.filter { $0["scope"] as? String == "excluded" }.compactMap { $0["bom-ref"] as? String })
    var edges: [String: [String]] = [:]
    for dependency in dependencies {
      if let reference = dependency["ref"] as? String { edges[reference] = dependency["dependsOn"] as? [String] }
    }
    var graph: [String: Set<String>] = [root: []]
    let products = try (edges[root] ?? []).filter { try $0 != root && package($0) == root }
    guard !products.isEmpty || (edges[root] ?? []).isEmpty else {
      throw ReleaseError(
        "\(command.joined(separator: " ")) lists dependencies but no product of the package, so spr cannot tell which of them its users get."
      )
    }
    var pending = products.filter { !tests.contains($0) }
    var seen = Set(pending)
    while let product = pending.popLast() {
      for dependency in edges[product] ?? [] {
        let (user, used) = (try package(product), try package(dependency))
        graph[used, default: []].formUnion([])
        if used != user { graph[user, default: []].insert(used) }
        if seen.insert(dependency).inserted { pending.append(dependency) }
      }
    }
    return graph
  }

  /// Adds the images, which the released package depends on, and what they contain. Images with the same package share its component.
  private static func add(
    _ images: [Image], of subject: Subject, to components: inout [[String: Any]], _ edges: inout [String: Set<String>]
  ) {
    var added: [String: [String: Any]] = [:]
    func add(_ component: [String: Any], _ reference: String) -> String {
      added[reference] = component.merging(["bom-ref": reference]) { _, new in new }
      return reference
    }
    for image in images {
      let repository = image.name.split(separator: "/").last.map(String.init) ?? image.name
      let url =
        "pkg:oci/\(encode(repository))@\(image.digest)?arch=\(encode(image.architecture))&repository_url=\(encode(image.name))"
      let reference = add(
        [
          "type": "container", "name": image.name, "version": subject.version, "purl": url,
          "description": "Container image for \(image.platform)",
        ], url)
      edges[packageURL(subject), default: []].insert(reference)
      var contents: Set<String> = []
      if let system = image.system {
        // Scanners choose their list of vulnerabilities by this name and version.
        let distribution = ([system.id] + [system.version].compactMap { $0 }).joined(separator: "-")
        var component: [String: Any] = ["type": "operating-system", "name": system.id]
        component["version"] = system.version
        contents.insert(add(component, "os/\(distribution)"))
        for package in system.packages {
          let url = packageURL(package, of: system.id, distribution: distribution)
          var component: [String: Any] = ["type": "library", "name": package.name, "version": package.version, "purl": url]
          // A distribution does not promise a valid SPDX expression.
          if let license = package.license { component["licenses"] = [["license": ["name": license]]] }
          contents.insert(add(component, url))
        }
      }
      edges[reference] = contents
      for content in contents { edges[content] = edges[content] ?? [] }
    }
    components += added.values
  }

  /// `pkg:deb/debian/libc6@2.41-12?arch=amd64&distro=debian-13&upstream=glibc`.
  private static func packageURL(_ package: OperatingSystem.Package, of system: String, distribution: String) -> String {
    // Package URLs of both kinds have lowercase names.
    let name = "\(encode(system))/\(encode(package.name.lowercased()))@\(encode(package.version))"
    let url = "pkg:\(package.kind.rawValue)/\(name)?arch=\(encode(package.architecture))&distro=\(encode(distribution))"
    return package.source.map { "\(url)&upstream=\(encode($0))" } ?? url
  }

  /// Encodes a part of a package URL.
  private static func encode(_ text: String) -> String {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_~:")
    return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
  }

  private static func isPackage(_ component: [String: Any]) -> Bool {
    (component["properties"] as? [[String: Any]] ?? []).contains {
      $0["name"] as? String == "swift-entity" && $0["value"] as? String == "swift-package"
    }
  }

  /// A tool gets a random reference, so its package URL replaces it.
  private static func nameTools(_ value: Any?) -> Any? {
    guard var tools = value as? [String: Any], let components = tools["components"] as? [[String: Any]] else { return value }
    tools["components"] = components.map { component in
      var component = component
      component["bom-ref"] = component["purl"]
      return component
    }
    return tools
  }

  /// Removes the directory of a dependency that is on this machine, and the version `unknown` of one that has none.
  private static func withoutLocalPaths(_ component: [String: Any]) throws -> [String: Any] {
    var component = component
    if component["version"] as? String == "unknown" { component["version"] = nil }
    if let url = component["purl"] as? String, let path = url.range(of: "?path=") {
      component["purl"] = String(url[..<path.lowerBound])
    }
    if var pedigree = component["pedigree"] as? [String: Any], let commits = pedigree["commits"] as? [[String: Any]] {
      pedigree["commits"] = try commits.map { commit in
        guard let url = commit["url"] as? String else { return commit }
        if url.hasPrefix("/") || url.hasPrefix("file:") { return commit.filter { $0.key != "url" } }
        // Swift names the package after the end of its URL, so the name and the references can have the secret of a query too.
        guard !url.contains(where: { "?#".contains($0) }), !isAmbiguous(url) else {
          let name = publicName(component["bom-ref"] as? String ?? "", url).map { "the dependency \($0)" } ?? "a dependency"
          throw ReleaseError(
            "The URL of \(name) can hold a secret that would be published in the SBOM. Use a URL without a query or a fragment, and percent-encode the characters / ? # @ in a password and @ in a path."
          )
        }
        return commit
      }
      component["pedigree"] = pedigree
    }
    return component
  }

  /// Whether an `@` after the host can be the end of a password with a raw slash, question mark, or number sign.
  private static func isAmbiguous(_ url: String) -> Bool {
    url.range(
      of: #"(?i)^(ssh://[^/?#:@]*:|[a-z+]+ssh://[^/?#:@]*:|[a-z][a-z0-9+.-]*://(?<!ssh://)[^/?#:@]*[:@]).*[/?#].*@"#,
      options: .regularExpression) != nil
  }

  /// The name of a dependency without a part of its URL that can be a secret, or nil when they cannot be told apart.
  private static func publicName(_ identity: String, _ url: String) -> String? {
    func hasQuery(_ text: Substring) -> Bool { text.contains { "?#".contains($0) } }
    let isPassword = url.range(of: #"://[^/?#:@]*:[^/?#@]*[^/?#@0-9][^/?#@]*[/?#].*@"#, options: .regularExpression) != nil
    if isPassword || !hasQuery(url[...]) {
      let end = url.lastIndex(of: "@").map { url[$0...] } ?? url[...]
      return identity.contains("@") || !end.contains("/") || hasQuery(end) ? nil : identity
    }
    guard !isAmbiguous(url) else { return nil }
    return withoutCredentials(String(url.prefix { !"?#".contains($0) })).split(separator: "/").last.map(String.init)
  }

  /// Removes the user and the password from every URL in the value, since a user can be a token. An SSH user, such as `git`, stays
  /// without its password.
  private static func withoutCredentials(_ value: Any) -> Any {
    switch value {
    case let text as String: return withoutCredentials(text)
    case let list as [Any]: return list.map { withoutCredentials($0) }
    case let object as [String: Any]: return object.mapValues { withoutCredentials($0) }
    default: return value
    }
  }

  private static func withoutCredentials(_ text: String) -> String {
    text.replacingOccurrences(
      of: #"(?i)(ssh://[^\s/?#:@]*)[^\s/?#]*@"#, with: "$1@", options: .regularExpression
    ).replacingOccurrences(of: #"(?i)([a-z][a-z0-9+.-]*://)(?<!ssh://)[^\s/?#]*@"#, with: "$1", options: .regularExpression)
  }

  /// `pkg:swift/github.com/owner/name@1.3.0`, or `pkg:swift/name@1.3.0` when the remote is a directory.
  static func packageURL(_ subject: Subject) -> String {
    let remote = subject.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
    var namespace: [String] = []
    if let url = URLComponents(string: remote), url.scheme != nil, let host = url.host, !host.isEmpty {
      namespace = [host.lowercased()] + url.path.split(separator: "/").dropLast().map(String.init)
    } else if !remote.contains("://"), let colon = remote.firstIndex(of: ":"), !remote[..<colon].contains("/") {
      // git@github.com:owner/name.git
      let host = remote[..<colon].split(separator: "@").last.map { $0.lowercased() } ?? ""
      namespace = [host] + remote[remote.index(after: colon)...].split(separator: "/").dropLast().map(String.init)
    }
    return "pkg:swift/\((namespace + [subject.name]).map(encode).joined(separator: "/"))@\(encode(subject.version))"
  }

  /// A UUID of version 8, which RFC 9562 leaves to the application, from the contents of the document.
  private static func serialNumber(_ contents: Data) -> String {
    var digits = Array(SHA256.hex(contents).prefix(32))
    digits[12] = "8"
    digits[16] = Array("89ab")[(digits[16].hexDigitValue ?? 0) & 3]
    let groups = [digits[0..<8], digits[8..<12], digits[12..<16], digits[16..<20], digits[20..<32]]
    return "urn:uuid:" + groups.map { String($0) }.joined(separator: "-")
  }
}
