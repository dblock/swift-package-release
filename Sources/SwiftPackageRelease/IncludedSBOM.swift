import Foundation

/// The components and dependencies of a CycloneDX file of the project, which a generated SBOM lists too. Each reference starts with
/// the name of the file, so that files cannot conflict.
struct IncludedSBOM {
  /// The references of the components that the released package depends on.
  private(set) var roots: [String] = []
  private(set) var components: [[String: Any]] = []
  private(set) var dependencies: [String: Set<String>] = [:]

  /// Earlier versions allow unknown fields, which are not valid in the generated document.
  private static let versions = ["1.4", "1.5", "1.6"]

  /// What a file can have. Anything else would be missing from the generated document. Annotations are comments, and the ones of some
  /// tools have the current time.
  private static let fields: Set<String> = [
    "$schema", "bomFormat", "specVersion", "serialNumber", "version", "metadata", "annotations", "components", "dependencies",
  ]

  /// Finds the files that the entries name, by path relative to the root. Two files cannot have the same name.
  static func select(_ entries: [String], in root: URL) throws -> [String] {
    let paths = try ReleaseAssets.select(patterns: entries, in: root, as: .included)
    try checkNames(paths)
    return paths
  }

  /// Checks an entry of the configuration, before the files exist, and returns it without `.` segments.
  static func entry(_ value: String) throws -> String {
    let entry = value.split(separator: "/", omittingEmptySubsequences: false).filter { $0 != "." }.joined(separator: "/")
    guard !canHavePassword(value), !canHavePassword(entry) else {
      throw ReleaseError(
        "Invalid \(Configuration.fileName): sbom includes a URL with a password, and it must be a path or a glob inside the package.")
    }
    let glob: Glob
    do {
      glob = try Glob(entry)
    } catch let error as ReleaseError {
      throw ReleaseError("Invalid \(Configuration.fileName): sbom includes \"\(entry)\", which is not a glob. \(error.message)")
    }
    guard glob.isRelative else {
      throw ReleaseError(
        "Invalid \(Configuration.fileName): sbom includes \"\(entry)\", which must be a path or a glob inside the package, such as .build/portal.cdx.json."
      )
    }
    guard !glob.hasPartialRecursion else {
      throw ReleaseError(
        "Invalid \(Configuration.fileName): sbom includes \"\(entry)\", where ** must stand alone between slashes.")
    }
    return entry
  }

  /// Checks that an error can show the path of a file.
  static func checkPath(_ path: String) throws {
    guard !canHavePassword(path), !canHavePassword((path as NSString).lastPathComponent) else {
      throw ReleaseError("sbom includes a file whose path has a URL with a password. Rename it.")
    }
  }

  /// Checks that the paths have distinct names, which references start with.
  static func checkNames(_ paths: [String]) throws {
    try paths.sorted().forEach(checkPath)
    var names: Set<String> = []
    for name in Set(paths).sorted().map({ ($0 as NSString).lastPathComponent }) {
      // The name ends there in a reference.
      guard !name.contains("#") else { throw ReleaseError("sbom includes the file \(name), whose name cannot have a #. Rename it.") }
      guard names.insert(name).inserted else {
        throw ReleaseError("sbom includes two files with the name \(name). Rename one.")
      }
    }
  }

  /// Reads the file at a path relative to the root.
  init(_ path: String, in root: URL) throws {
    do {
      let file = root.appendingPathComponent(path)
      let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber
      guard let size, size.intValue <= SBOM.limit else { throw ReleaseError("it is larger than 16 MiB") }
      guard let data = try? Data(contentsOf: file) else { throw ReleaseError("it cannot be read. Check its permissions") }
      guard let document = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else {
        throw ReleaseError("it is not JSON")
      }
      try self.init(document, file: file.lastPathComponent)
    } catch {
      let reason = (error as? ReleaseError)?.message ?? error.localizedDescription
      throw ReleaseError("Cannot include \(path) in the generated SBOM: \(reason)\(reason.hasSuffix(".") ? "" : ".")")
    }
  }

  private init(_ value: Any, file: String) throws {
    let document = value as? [String: Any] ?? [:]
    guard document["bomFormat"] as? String == "CycloneDX", let version = document["specVersion"] as? String,
      Self.versions.contains(version)
    else {
      let version = document["specVersion"].map(Self.shown) ?? "missing"
      throw ReleaseError("it must be CycloneDX JSON of a version from 1.4 to 1.6, and its specVersion is \(version)")
    }
    for (name, field) in document.sorted(by: { $0.key < $1.key }) where !Self.fields.contains(name) && !Self.isEmpty(field) {
      throw ReleaseError(
        "it has \(Self.canHavePassword(name) ? Self.hidden : name), and spr includes only components and their dependencies")
    }
    // The rest of the metadata describes the file, and most tools change it with each run.
    let metadata = document["metadata"] as? [String: Any]
    let main = metadata?["component"].flatMap { $0 is NSNull ? nil : $0 }
    var listed = main.map { [($0, "/metadata/component")] } ?? []
    listed += try Self.list(document, "components").enumerated().map { ($0.element, "/components/\($0.offset)") }
    guard !listed.isEmpty else { throw ReleaseError("it lists no components") }
    let named = try listed.map { value, place in
      guard var component = value as? [String: Any],
        ["type", "name"].allSatisfy({ (component[$0] as? String)?.isEmpty == false })
      else { throw ReleaseError("it has a component without a type or name") }
      // It is first, so that no later error shows a password.
      guard !Self.hasAmbiguousPassword(Self.published(component)) else {
        let name = component["name"].map(Self.shown) ?? Self.hidden
        throw ReleaseError(
          "a URL of \(name == Self.hidden ? "a component" : "the component \(name)") can have a password that would be published. Percent-encode the characters / ? # @ in the password, or remove the URL"
        )
      }
      component = Self.withoutCredentials(component) as? [String: Any] ?? [:]
      try Self.check(component)
      // The format does not require a reference.
      if Self.field(component, "bom-ref") == nil { component["bom-ref"] = place }
      return component
    }
    var known: Set<String> = []
    components = try Self.withoutCopies(named).map { try Self.prefix(Self.published($0), file, &known) as? [String: Any] ?? [:] }
    // Without a main component, nothing says which of them the others belong to.
    roots = (main == nil ? components : Array(components.prefix(1))).compactMap { $0["bom-ref"] as? String }

    func resolve(_ value: Any?) throws -> String {
      if let name = value.map({ Self.withoutCredentials($0, isURL: true) }) as? String, known.contains("\(file)#\(name)") {
        return "\(file)#\(name)"
      }
      throw ReleaseError("its dependencies name \(value.map(Self.shown) ?? "nothing"), which is none of its components")
    }
    for value in try Self.list(document, "dependencies") {
      let dependency = value as? [String: Any] ?? [:]
      guard try Self.list(dependency, "provides").isEmpty else { throw Self.cryptographicAssets }
      dependencies[try resolve(dependency["ref"]), default: []].formUnion(try Self.list(dependency, "dependsOn").map(resolve))
    }
  }

  // MARK: Components

  private static let types: Set<String> = [
    "application", "container", "cryptographic-asset", "data", "device", "device-driver", "file", "firmware", "framework", "library",
    "machine-learning-model", "operating-system", "platform",
  ]

  /// Checks the main fields of a component and of those inside it. They are the ones that people write by hand.
  private static func check(_ component: [String: Any]) throws {
    let name = shown(component["name"] ?? "")
    if let type = component["type"] as? String, !types.contains(type) {
      throw ReleaseError("the component \(name) has the type \(shown(type)), which CycloneDX does not have")
    }
    for field in ["group", "version", "description", "scope", "purl"] {
      if let value = component[field], !(value is String) {
        throw ReleaseError("the component \(name) has the \(field) \(shown(value)), which must be text")
      }
    }
    for inner in try list(component, "components") { try check(inner as? [String: Any] ?? [:]) }
  }

  /// Merges the components that are the same package. npm before 11.1 lists a package once for each directory that it is installed in,
  /// always with the same reference.
  private static func withoutCopies(_ components: [[String: Any]]) throws -> [[String: Any]] {
    func isSame(_ one: [String: Any], _ other: [String: Any]) -> Bool {
      ["bom-ref", "type", "group", "name", "version", "purl"].allSatisfy {
        field(one, $0).map(text) == field(other, $0).map(text)
      }
    }
    var copies: [[[String: Any]]] = []
    var places: [String: Int] = [:]
    for component in components {
      let reference = text(component["bom-ref"] ?? "")
      guard let place = places[reference], isSame(copies[place][0], component) else {
        // Another package with the same reference is an error later.
        if places[reference] == nil { places[reference] = copies.count }
        copies.append([component])
        continue
      }
      guard isPrivate(copies[place][0]) == isPrivate(component) else {
        throw ReleaseError(
          "it lists \(shown(component["bom-ref"] ?? "")) both as a private package and as a public one; rename the private package")
      }
      copies[place].append(component)
    }
    return copies.map(merge)
  }

  /// Adds what only the other copies have to the first one.
  private static func merge(_ copies: [[String: Any]]) -> [String: Any] {
    guard var merged = copies.first, copies.count > 1 else { return copies.first ?? [:] }
    var lists: [String: [Any]] = [:]
    var seen: [String: Set<String>] = [:]
    for copy in copies {
      for (name, value) in copy where name != "scope" {
        if merged[name] == nil { merged[name] = value }
        guard merged[name] is [Any], let values = value as? [Any] else { continue }
        for value in values where seen[name, default: []].insert(text(value)).inserted { lists[name, default: []].append(value) }
      }
    }
    merged.merge(lists) { $1 }
    // A package that is required in one place is required, and one without a scope is too.
    let scopes = Set(copies.map { $0["scope"] as? String ?? "required" })
    if scopes.count > 1, let scope = ["required", "optional"].first(where: scopes.contains) { merged["scope"] = scope }
    return merged
  }

  /// Whether npm refuses to publish the package, so that its package URL would mean another one in the registry. The package URL of a
  /// Git dependency has the repository, so it is right for a private package too.
  private static func isPrivate(_ component: [String: Any]) -> Bool {
    guard (component["purl"] as? String)?.contains("vcs_url=") != true else { return false }
    return (component["properties"] as? [Any] ?? []).contains {
      let property = $0 as? [String: Any]
      return property?["name"] as? String == "cdx:npm:package:private" && property?["value"] as? String == "true"
    }
  }

  /// Leaves out what is not published of a component and of those inside it.
  private static func published(_ value: Any) -> Any {
    if let values = value as? [Any] { return values.map(published) }
    guard var object = value as? [String: Any] else { return value }
    // It says where a scanner found the component, with paths of that machine.
    object["evidence"] = nil
    // It signs the references that change.
    object["signature"] = nil
    if isPrivate(object) { object["purl"] = nil }
    return object.mapValues(published)
  }

  /// Puts the name of the file in front of the references in a component, and adds them to the known ones.
  private static func prefix(_ value: Any, _ file: String, _ known: inout Set<String>) throws -> Any {
    if let values = value as? [Any] { return try values.map { try prefix($0, file, &known) } }
    guard var object = value as? [String: Any] else { return value }
    if object["cryptoProperties"] != nil { throw cryptographicAssets }
    // The data of a machine learning model.
    if let reference = object["ref"] {
      throw ReleaseError("it has a component that refers to \(shown(reference)), and spr includes only references in dependencies")
    }
    if let licenses = object["licenses"] as? [Any], licenses.count > 1,
      licenses.contains(where: { ($0 as? [String: Any]).flatMap { field($0, "expression") } != nil })
    {
      throw ReleaseError("it has a component with a license expression and other licenses; join them in one expression")
    }
    for (name, field) in object.sorted(by: { $0.key < $1.key }) {
      guard name == "bom-ref" else {
        object[name] = try prefix(field, file, &known)
        continue
      }
      guard let reference = field as? String, !reference.isEmpty else {
        throw ReleaseError("it has the bom-ref \(shown(field)), which must be text")
      }
      guard known.insert("\(file)#\(reference)").inserted else {
        throw ReleaseError("two of its components have the bom-ref \(shown(field))")
      }
      object[name] = "\(file)#\(reference)"
    }
    return object
  }

  /// They refer to each other in many fields.
  private static var cryptographicAssets: ReleaseError {
    ReleaseError("it lists cryptographic assets, which spr does not include")
  }

  // MARK: Values

  /// The fields that are only a URL.
  private static let urls: Set<String> = ["bom-ref", "purl", "url"]

  /// Removes users and passwords from every URL, also inside other text, and fields that are null, which mean nothing.
  private static func withoutCredentials(_ value: Any, isURL: Bool = false) -> Any {
    switch value {
    case let text as String: return URLCredentials(text, isURL: isURL).clean
    case let list as [Any]: return list.map { withoutCredentials($0, isURL: isURL) }
    case let object as [String: Any]:
      var clean: [String: Any] = [:]
      for (name, field) in object where !(field is NSNull) { clean[name] = withoutCredentials(field, isURL: isURL || urls.contains(name)) }
      return clean
    default: return value
    }
  }

  /// Whether the value has a URL whose password can be longer than what `withoutCredentials` removes, or a field name with one. No
  /// field of the format has a URL as its name.
  private static func hasAmbiguousPassword(_ value: Any, isURL: Bool = false) -> Bool {
    switch value {
    case let text as String: return URLCredentials(text, isURL: isURL).isAmbiguous
    case let list as [Any]: return list.contains { hasAmbiguousPassword($0, isURL: isURL) }
    case let object as [String: Any]:
      return object.contains { canHavePassword($0.key) || hasAmbiguousPassword($0.value, isURL: isURL || urls.contains($0.key)) }
    default: return false
    }
  }

  /// Whether the text, which should have no URL, has one with a user or a password.
  private static func canHavePassword(_ text: String) -> Bool {
    let credentials = URLCredentials(text, isURL: true)
    return credentials.isAmbiguous || credentials.clean != text
  }

  /// The value for an error, without passwords.
  private static func shown(_ value: Any) -> String {
    hasAmbiguousPassword(value, isURL: true) ? hidden : text(withoutCredentials(value, isURL: true))
  }

  private static let hidden = "a value that can have a password"

  /// The list in a field, which can be missing.
  private static func list(_ object: [String: Any], _ name: String) throws -> [Any] {
    guard let value = field(object, name) else { return [] }
    guard let list = value as? [Any] else { throw ReleaseError("its \(name) are not a list") }
    return list
  }

  /// A field that is not null.
  private static func field(_ object: [String: Any], _ name: String) -> Any? {
    object[name].flatMap { $0 is NSNull ? nil : $0 }
  }

  private static func isEmpty(_ value: Any) -> Bool {
    value is NSNull || (value as? [Any])?.isEmpty == true || (value as? [String: Any])?.isEmpty == true
  }

  /// The value as JSON, which is the same for equal values.
  private static func text(_ value: Any) -> String {
    let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
    return (try? JSONSerialization.data(withJSONObject: value, options: options)).map { String(decoding: $0, as: UTF8.self) } ?? ""
  }
}
