import Foundation

/// A file attached to a GitHub Release, as the inventory records it.
public struct ReleaseAsset: Codable, Equatable, Sendable {
  public let name: String
  public let size: Int
  /// The SHA-256 of the file, as 64 lowercase hexadecimal digits.
  public let sha256: String

  public init(name: String, size: Int, sha256: String) {
    self.name = name
    self.size = size
    self.sha256 = sha256
  }
}

/// The `<name>-<version>.assets.json` file that binds the attached files to the package, the version, and the release commit.
public struct AssetInventory: Codable, Equatable, Sendable {
  /// The package name, the last part of the remote's URL without `.git`.
  public let name: String
  public let version: String
  /// The release commit, which the tag points at.
  public let commit: String
  public let assets: [ReleaseAsset]

  public init(name: String, version: String, commit: String, assets: [ReleaseAsset]) {
    self.name = name
    self.version = version
    self.commit = commit
    self.assets = assets
  }

  public static func fileName(name: String, version: String) -> String { "\(name)-\(version).assets.json" }

  /// The name of a package after its remote URL, the last part without `.git`, such as `swift-package-release` for
  /// `git@github.com:dblock/swift-package-release.git`.
  public static func packageName(remoteURL: String) -> String? {
    var text = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
    while text.hasSuffix("/") { text.removeLast() }
    guard let last = text.split(whereSeparator: { $0 == "/" || $0 == ":" || $0 == "\\" }).last else { return nil }
    let name = last.hasSuffix(".git") ? String(last.dropLast(4)) : String(last)
    return name.isEmpty || name == "." || name == ".." ? nil : name
  }
}

/// Copies of the files a release attaches, kept outside the checkout for the run, with their inventory.
struct RetainedAssets: Equatable, Sendable {
  let directory: URL
  let inventory: AssetInventory
  /// The inventory file itself, which is attached after the other files.
  let inventoryAsset: ReleaseAsset
  /// The retained copy of the SBOM, which is also among the assets.
  var sbom: SBOM?

  /// Every file to attach, the inventory last.
  var all: [ReleaseAsset] { inventory.assets + [inventoryAsset] }

  /// Checks that every retained file still has the size and SHA-256 it was retained with.
  func verify() throws {
    for asset in all {
      let url = directory.appendingPathComponent(asset.name)
      guard try ReleaseAssets.isRegularFile(url), try SHA256.file(url) == (asset.sha256, asset.size) else {
        throw ReleaseError("The retained asset \(asset.name) changed after it was retained.")
      }
    }
  }
}

/// Selects, retains, and checks the files a release attaches.
enum ReleaseAssets {
  /// Checks that an asset pattern is relative to the root and stays inside it.
  static func validate(pattern: String) throws {
    guard !pattern.isEmpty else { throw ReleaseError("Invalid \(Configuration.fileName): an assets pattern is empty.") }
    let glob: Glob
    do {
      glob = try Glob(pattern)
    } catch let error as ReleaseError {
      throw ReleaseError("Invalid \(Configuration.fileName): the assets pattern is not a glob. \(error.message)")
    }
    guard glob.isRelative else {
      throw ReleaseError(
        "Invalid \(Configuration.fileName): the assets pattern \"\(pattern)\" must be relative to the package root, without .. or empty segments."
      )
    }
  }

  /// What a search finds, for its errors.
  enum Selection {
    case assets
    /// Files that a generated SBOM includes. An entry is also the file with exactly that name.
    case included

    func matches(_ glob: Glob, _ path: String) -> Bool {
      glob.matches(path) || (self == .included && glob.pattern == path)
    }

    func mayMatch(_ glob: Glob, below directory: String) -> Bool {
      glob.mayMatch(below: directory) || (self == .included && glob.pattern.hasPrefix(directory + "/"))
    }

    /// Checks that an error can show the path.
    func checkPath(_ path: String) throws { if self == .included { try IncludedSBOM.checkPath(path) } }

    func subject(_ path: String) -> String { self == .assets ? "The asset \(path)" : "The file \(path) that sbom includes" }

    var linkAdvice: String { self == .assets ? "Assets must be regular files." : "It must be a regular file." }

    func missing(_ pattern: String, isDirectory: Bool) -> ReleaseError {
      switch (self, isDirectory) {
      case (.assets, true):
        ReleaseError(
          "The assets pattern \"\(pattern)\" matches only directories. Archive them in the package-command and attach the archives.")
      case (.assets, false): ReleaseError("The assets pattern \"\(pattern)\" matches no file.")
      case (.included, true): ReleaseError("sbom includes \"\(pattern)\", which matches only directories.")
      case (.included, false):
        ReleaseError("sbom includes \"\(pattern)\", which matches no file. Build it in the package-command, or download it.")
      }
    }
  }

  /// The files under the root that the patterns match, by path relative to the root. Every pattern must match a regular file, a match
  /// that is a symbolic link is an error, and `.git` and directories that are symbolic links are never searched.
  static func select(patterns: [String], in root: URL, as selection: Selection = .assets) throws -> [String] {
    let globs = try patterns.map(Glob.init)
    var matched = Set<String>()
    var directories = Set<String>()
    var found: [String] = []
    func walk(_ relative: String) throws {
      let url = relative.isEmpty ? root : root.appendingPathComponent(relative)
      let names: [String]
      do {
        names = try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
      } catch {
        try selection.checkPath(relative)
        throw ReleaseError("Cannot read \(relative.isEmpty ? "the package root" : relative): \(error.localizedDescription)")
      }
      for name in names where !(relative.isEmpty && name == ".git") {
        let path = relative.isEmpty ? name : "\(relative)/\(name)"
        let type: FileAttributeType?
        do {
          type = try fileType(url.appendingPathComponent(name))
        } catch {
          try selection.checkPath(path)
          throw error
        }
        let matching = globs.filter { selection.matches($0, path) }
        if type != .typeDirectory, !matching.isEmpty { try selection.checkPath(path) }
        switch type {
        case .typeDirectory:
          for glob in matching { directories.insert(glob.pattern) }
          if globs.contains(where: { selection.mayMatch($0, below: path) }) { try walk(path) }
        case .typeRegular where !matching.isEmpty:
          found.append(path)
          for glob in matching { matched.insert(glob.pattern) }
        case .typeSymbolicLink where !matching.isEmpty:
          throw ReleaseError("\(selection.subject(path)) is a symbolic link. \(selection.linkAdvice)")
        default:
          if !matching.isEmpty { throw ReleaseError("\(selection.subject(path)) is not a regular file.") }
        }
      }
    }
    try walk("")
    for pattern in patterns where !matched.contains(pattern) {
      if selection == .included, let link = linkedDirectory(of: pattern, in: root) {
        throw ReleaseError(
          "sbom includes \"\(pattern)\", but \(link) is a symbolic link, which spr does not follow. Name the real directory.")
      }
      throw selection.missing(pattern, isDirectory: directories.contains(pattern))
    }
    return found
  }

  /// The first directory in the path of the pattern that is a symbolic link.
  private static func linkedDirectory(of pattern: String, in root: URL) -> String? {
    let segments = pattern.split(separator: "/")
    return (1..<max(segments.count, 1)).map { segments.prefix($0).joined(separator: "/") }
      .first { (try? fileType(root.appendingPathComponent($0))) == .typeSymbolicLink }
  }

  /// Copies the selected files and the SBOM, a file with the path to name in errors, unchanged into a new directory, and writes their
  /// inventory next to them.
  static func retain(
    paths: [String], sbom: (path: String, file: URL)? = nil, from root: URL, into directory: URL, name: String, version: String,
    commit: String
  ) throws -> RetainedAssets {
    let inventoryName = AssetInventory.fileName(name: name, version: version)
    // GitHub compares asset names without case, and macOS file systems do too.
    var names = Set<String>()
    var assets: [ReleaseAsset] = []
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
      throw ReleaseError("Cannot create \(directory.path): \(error.localizedDescription)")
    }
    var files = paths.map { (path: $0, file: root.appendingPathComponent($0)) }
    if let sbom, !files.contains(where: { $0.file.path == sbom.file.path }) { files.append(sbom) }
    for (path, source) in files {
      let fileName = String(path.split(separator: "/").last ?? "")
      guard isAssetName(fileName) else {
        throw ReleaseError(
          "The asset \(path) has a name that GitHub would change. Use letters, digits, and . _ - + only, not starting with a dot.")
      }
      guard fileName.lowercased() != inventoryName.lowercased() else {
        throw ReleaseError("The asset \(path) has the name of the inventory that spr attaches, \(inventoryName).")
      }
      guard names.insert(fileName.lowercased()).inserted else {
        throw ReleaseError("Two assets are named \(fileName). Each attached file needs a distinct name.")
      }
      let destination = directory.appendingPathComponent(fileName)
      guard try isRegularFile(source) else { throw ReleaseError("The asset \(path) is not a regular file.") }
      do {
        try FileManager.default.copyItem(at: source, to: destination)
      } catch {
        throw ReleaseError("Cannot retain \(path): \(error.localizedDescription)")
      }
      let (sha256, size) = try SHA256.file(destination)
      assets.append(ReleaseAsset(name: fileName, size: size, sha256: sha256))
    }
    let document = try sbom.map { try SBOM(contentsOf: directory.appendingPathComponent($0.file.lastPathComponent)) }
    let inventory = AssetInventory(name: name, version: version, commit: commit, assets: assets)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(inventory) + Data("\n".utf8)
    let url = directory.appendingPathComponent(inventoryName)
    do {
      try data.write(to: url, options: .withoutOverwriting)
    } catch {
      throw ReleaseError("Cannot write \(inventoryName): \(error.localizedDescription)")
    }
    return RetainedAssets(
      directory: directory, inventory: inventory,
      inventoryAsset: ReleaseAsset(name: inventoryName, size: data.count, sha256: SHA256.hex(data)), sbom: document)
  }

  /// Replaces `{artifact-directory}`, `{release-version}`, and `{release-commit}` in the arguments of a command.
  static func expand(_ command: [String], placeholders: [String: String]) -> [String] {
    command.map { argument in
      placeholders.reduce(argument) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
    }
  }

  /// Whether GitHub keeps a name as it is, and `gh release upload` reads it as a file name. A `#` starts a label there, and GitHub
  /// replaces spaces and other characters.
  static func isAssetName(_ name: String) -> Bool {
    !name.isEmpty && !name.hasPrefix(".")
      && name.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-+".unicodeScalars.contains($0)) }
  }

  static func isRegularFile(_ url: URL) throws -> Bool {
    try fileType(url) == .typeRegular
  }

  /// The type of a file, without following a symbolic link.
  static func fileType(_ url: URL) throws -> FileAttributeType? {
    do {
      return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
    } catch {
      throw ReleaseError("Cannot read \(url.path): \(error.localizedDescription)")
    }
  }
}
