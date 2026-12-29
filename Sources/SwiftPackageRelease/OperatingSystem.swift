import Foundation

/// The operating system in a container image, with its installed packages.
struct OperatingSystem: Equatable, Sendable {
  struct Package: Equatable, Sendable {
    /// The type of its package URL.
    enum Kind: String, Sendable {
      case apk, deb
    }
    let kind: Kind
    let name: String
    let version: String
    let architecture: String
    /// The source package, when its name or version differs. Vulnerability databases often list only that one.
    let source: String?
    let license: String?
  }

  /// The `ID` of `os-release`, such as `alpine`.
  let id: String
  /// The `VERSION_ID` of `os-release`, which rolling releases lack.
  let version: String?
  let packages: [Package]
}

/// Finds the operating system of a container image in its layers, from the text databases of apk (Alpine, Wolfi) and dpkg (Debian,
/// Ubuntu, distroless). An operating system whose packages it cannot read is an error, never a shorter list.
struct OperatingSystemReader {
  /// Where an image names its operating system. The first is often a link to the second, and comes first when it is a file.
  private static let releases = ["etc/os-release", "usr/lib/os-release"]
  /// The second is the path of systems whose `lib` is a link to `usr/lib`.
  private static let apk: Set<String> = ["lib/apk/db/installed", "usr/lib/apk/db/installed"]
  private static let dpkg = "var/lib/dpkg/status"
  /// Distroless images have a file for each package here.
  private static let dpkgDirectory = "var/lib/dpkg/status.d/"
  /// The databases of rpm and pacman.
  private static let unreadable = ["var/lib/rpm/", "usr/lib/sysimage/rpm/", "var/lib/pacman/local/"]

  /// A file that matters here, as a container sees it.
  private enum File {
    case contents(Data)
    /// A link or another entry that is not a regular file.
    case other
    /// A file that was not kept, with the reason. Only a later layer that replaces or removes it makes the image readable.
    case tooLarge(String)

    var size: Int {
      if case .contents(let data) = self { return data.count }
      return 0
    }
  }
  private var files: [String: File] = [:]

  /// The most bytes that one file can have, and that all files can have together at any point while the layers are read, since they
  /// are held in memory.
  var fileLimit = 64 << 20
  var totalLimit = 256 << 20

  /// Adds the tar archive of the next layer, which replaces and removes files of the earlier ones.
  mutating func add(_ layer: Data, limit: Int) throws {
    var added: [String: File] = [:]
    var addedSize = 0
    try Tar.read(layer, limit: limit) { entry in
      let parts = entry.path.utf8.split(separator: UInt8(ascii: "/")).map { String(Substring($0)) }.filter { $0 != "." }
      guard let name = parts.last else { return }
      let directory = parts.dropLast()
      // A marker file removes what earlier layers have, and nothing of its own layer.
      if name == ".wh..wh..opq" { return remove(below: directory.joined(separator: "/")) }
      if name.hasPrefix(".wh.") {
        let removed = (directory + [String(name.dropFirst(4))]).joined(separator: "/")
        files[removed] = nil
        return remove(below: removed)
      }
      let path = parts.joined(separator: "/")
      files[path] = nil
      if entry.kind == .directory { return }
      // A file or a link can also take the place of a directory.
      remove(below: path)
      if Self.isUnreadable(path) {
        // An empty file, such as a lock, is no database.
        added[path] = entry.kind == .file && entry.data.isEmpty ? nil : .other
      } else if Self.isRead(path) {
        addedSize -= added[path]?.size ?? 0
        let file = entry.kind == .file ? kept(entry.data, beside: addedSize) : .other
        addedSize += file.size
        added[path] = file
      }
    }
    files.merge(added) { _, new in new }
  }

  /// The contents of a file, unless they are too large to keep beside the other files of the layer and those of earlier layers.
  private func kept(_ data: Data, beside addedSize: Int) -> File {
    guard data.count <= fileLimit else { return .tooLarge("is larger than \(fileLimit >> 20) MiB") }
    let held = files.values.reduce(addedSize) { $0 + $1.size }
    guard data.count <= totalLimit - held else {
      return .tooLarge("and the other system files are larger than \(totalLimit >> 20) MiB together")
    }
    // A copy, since a slice would keep the whole layer in memory.
    return .contents(Data([UInt8](data)))
  }

  private mutating func remove(below directory: String) {
    guard !directory.isEmpty else { return files.removeAll() }
    files = files.filter { !$0.key.hasPrefix(directory + "/") }
  }

  private static func isUnreadable(_ path: String) -> Bool { unreadable.contains { path.hasPrefix($0) } }

  private static func isRead(_ path: String) -> Bool {
    if releases.contains(path) || apk.contains(path) || path == dpkg { return true }
    return path.hasPrefix(dpkgDirectory) && !path.dropFirst(dpkgDirectory.count).contains("/") && !path.hasSuffix(".md5sums")
  }

  /// The operating system of the layers, or nil when there is none, as in an image `FROM scratch`. `os` is the one of the image.
  func operatingSystem(os: String) throws -> OperatingSystem? {
    func unsupported(_ reason: String) -> ReleaseError {
      ReleaseError(
        "Its operating system packages cannot be listed, because \(reason). Set sbom to the path of an SBOM that the project builds.")
    }
    guard os == "linux" else { throw unsupported("it is a \(os) image") }
    guard !files.isEmpty else { return nil }
    let paths = files.keys.sorted()
    // Old systems have such a database and no os-release file.
    if let path = paths.first(where: Self.isUnreadable) { throw unsupported("spr cannot read \(path)") }
    for path in paths {
      if case .tooLarge(let reason) = files[path] { throw unsupported("\(path) \(reason)") }
    }
    let release = Self.releases.lazy.compactMap { path -> Data? in
      if case .contents(let data) = files[path] { return data }
      return nil
    }.first
    guard let release else { throw unsupported("it has no readable os-release file") }
    let settings = Self.settings(release)
    guard let id = settings["ID"], !id.isEmpty else { throw unsupported("its os-release file has no ID") }
    var packages: [OperatingSystem.Package] = []
    for path in paths where !Self.releases.contains(path) {
      guard case .contents(let data) = files[path] else { throw unsupported("\(path) is not a regular file") }
      do {
        packages += try Self.apk.contains(path) ? Self.apkPackages(data) : Self.dpkgPackages(data)
      } catch let error as ReleaseError {
        throw unsupported("\(path) has \(error.message)")
      }
    }
    guard !packages.isEmpty else { throw unsupported("it is based on \(id) and has no apk or dpkg packages") }
    return OperatingSystem(id: id, version: settings["VERSION_ID"].flatMap { $0.isEmpty ? nil : $0 }, packages: packages)
  }

  /// The lines of a file. A character of Swift can join a carriage return with the line feed, so this splits the bytes.
  private static func lines(_ data: Data) -> [Data] { data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) }

  private static func text(_ data: Data) -> String {
    String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The `KEY=value` lines of `os-release`.
  private static func settings(_ data: Data) -> [String: String] {
    var settings: [String: String] = [:]
    for line in lines(data) {
      guard let equals = line.firstIndex(of: UInt8(ascii: "=")) else { continue }
      settings[text(line[..<equals])] = text(line[(equals + 1)...]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }
    return settings
  }

  /// The packages of apk, which has fields of one letter.
  private static func apkPackages(_ data: Data) throws -> [OperatingSystem.Package] {
    try records(data, fields: ["P", "V", "A", "L", "o"]).map { fields in
      let name = try required("P", fields)
      return OperatingSystem.Package(
        // The source has the version of the package.
        kind: .apk, name: name, version: try required("V", fields), architecture: try required("A", fields),
        source: fields["o"].flatMap { $0 == name || $0.isEmpty ? nil : $0 }, license: fields["L"].flatMap { $0.isEmpty ? nil : $0 })
    }
  }

  /// The packages of dpkg, without the removed ones that left only their configuration.
  private static func dpkgPackages(_ data: Data) throws -> [OperatingSystem.Package] {
    try records(data, fields: ["Package", "Status", "Version", "Architecture", "Source"]).compactMap { fields in
      // The files of distroless images have no status.
      if let state = fields["Status"]?.split(separator: " ").last, ["not-installed", "config-files"].contains(state) { return nil }
      let name = try required("Package", fields)
      // The version is there only when it differs: `glibc` or `glibc (2.41-12)`.
      let source = fields["Source"].map { $0.replacingOccurrences(of: " (", with: "@").replacingOccurrences(of: ")", with: "") }
      return OperatingSystem.Package(
        kind: .deb, name: name, version: try required("Version", fields), architecture: try required("Architecture", fields),
        source: source.flatMap { $0 == name || $0.isEmpty ? nil : $0 }, license: nil)
    }
  }

  /// The fields with these names of each package. An empty line ends a package, and a line that starts with a space continues a field.
  private static func records(_ data: Data, fields names: Set<String>) -> [[String: String]] {
    var records: [[String: String]] = []
    var fields: [String: String] = [:]
    var isPackage = false
    for line in lines(data) + [Data()] {
      if line.allSatisfy({ $0 == UInt8(ascii: " ") || (9...13).contains($0) }) {
        if isPackage { records.append(fields) }
        (fields, isPackage) = ([:], false)
        continue
      }
      isPackage = true
      guard let first = line.first, first != UInt8(ascii: " "), first != UInt8(ascii: "\t"),
        let colon = line.firstIndex(of: UInt8(ascii: ":"))
      else { continue }
      let name = String(decoding: line[..<colon], as: UTF8.self)
      if names.contains(name), fields[name] == nil { fields[name] = text(line[(colon + 1)...]) }
    }
    return records
  }

  private static func required(_ name: String, _ fields: [String: String]) throws -> String {
    guard let value = fields[name], !value.isEmpty else { throw ReleaseError("a package without the field \(name)") }
    return value
  }
}
