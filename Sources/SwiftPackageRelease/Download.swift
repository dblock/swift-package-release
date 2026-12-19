import Foundation

/// One entry of `download` in `spr.json`: files built elsewhere, downloaded into a directory after the release commit.
public protocol Download: Sendable {
  /// The directory that receives the files, relative to the package root.
  var into: String { get }
  /// Fetches the files and hands each one to the writer, which puts it under `into`.
  func download(fetcher: Fetcher, writer: DownloadWriter) throws
  /// Whether the other download is the same entry.
  func isEqual(to other: any Download) -> Bool
}

extension Download where Self: Equatable {
  public func isEqual(to other: any Download) -> Bool { (other as? Self) == self }
}

/// Every artifact of the current GitHub Actions run whose name matches, each ZIP extracted.
public struct ArtifactDownload: Download, Equatable {
  /// An artifact name, or a glob.
  public let name: String
  public let into: String

  public init(name: String, into: String) {
    self.name = name
    self.into = into
  }

  public func download(fetcher: Fetcher, writer: DownloadWriter) throws {
    var count = 0
    try fetcher.artifacts(matching: try DownloadEntry.matcher(name)) { artifact in
      count += 1
      try extract(artifact, writer: writer)
      writer.report("Downloaded the artifact \(artifact.name) into \(into).")
    }
    guard count > 0 else { throw ReleaseError("No artifact of this run matches \(name).") }
  }

  /// Lists the entries of an artifact, refuses unsafe ones, extracts it with `unzip` into a temporary directory, and moves the files in.
  private func extract(_ artifact: FetchedFile, writer: DownloadWriter) throws {
    let entries = try ZipArchive.entries(artifact.data, name: artifact.name)
    // The sizes are what the archive declares, and each extracted file must then have its declared size.
    guard entries.reduce(UInt64(0), { $0 + $1.size }) <= UInt64(Downloads.limit) else {
      throw ReleaseError("The artifact \(artifact.name) expands to more than \(Downloads.limit / (1 << 20)) MiB.")
    }
    let staging = FileManager.default.temporaryDirectory.appendingPathComponent("spr-unzip-\(UUID().uuidString)")
    let files = staging.appendingPathComponent("files")
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: staging) }
    let archive = staging.appendingPathComponent("artifact.zip")
    try artifact.data.write(to: archive)
    do {
      try writer.runner.output("unzip", ["-q", "-n", archive.path, "-d", files.path], in: staging)
    } catch let error as ReleaseError {
      throw ReleaseError("Cannot extract the artifact \(artifact.name). \(error.message)")
    }
    // What unzip wrote must be exactly the regular files and directories the listing showed.
    let listed = Set(entries.filter { !$0.isDirectory }.map(\.path))
    var extracted = Set<String>()
    for path in FileManager.default.enumerator(atPath: files.path)?.allObjects as? [String] ?? [] {
      switch try ReleaseAssets.fileType(files.appendingPathComponent(path)) {
      case .typeDirectory: continue
      case .typeRegular: extracted.insert(path)
      default: throw ReleaseError("The artifact \(artifact.name) has an entry that is not a regular file, \(path).")
      }
    }
    guard extracted == listed else { throw ReleaseError("The artifact \(artifact.name) did not extract as its listing shows.") }
    for entry in entries {
      let path = "\(into)/\(entry.path)"
      if entry.isDirectory {
        try writer.createDirectory(path)
        continue
      }
      let source = files.appendingPathComponent(entry.path)
      guard try SHA256.file(source).size == entry.size else {
        throw ReleaseError("The artifact \(artifact.name) did not extract as its listing shows.")
      }
      try writer.copy(source, to: path)
    }
  }
}

/// Every asset of a published release of this repository whose name matches.
public struct ReleaseAssetDownload: Download, Equatable {
  /// The tag of the release.
  public let tag: String
  /// An asset name, or a glob.
  public let name: String
  public let into: String

  public init(tag: String, name: String, into: String) {
    self.tag = tag
    self.name = name
    self.into = into
  }

  public func download(fetcher: Fetcher, writer: DownloadWriter) throws {
    var count = 0
    try fetcher.releaseAssets(tag: tag, matching: try DownloadEntry.matcher(name)) { asset in
      count += 1
      guard DownloadEntry.isFileName(asset.name) else { throw ReleaseError("The release \(tag) has an asset with an unsafe name.") }
      try writer.write(asset.data, to: "\(into)/\(asset.name)")
      writer.report("Downloaded \(asset.name) of the release \(tag) into \(into).")
    }
    guard count > 0 else { throw ReleaseError("No asset of the release \(tag) matches \(name).") }
  }
}

/// One HTTPS file, which must have this SHA-256, saved under a name.
public struct URLDownload: Download, Equatable {
  public let url: URL
  /// The lowercase hexadecimal SHA-256 the file must have.
  public let sha256: String
  /// The file name under `into`.
  public let name: String
  public let into: String

  public init(url: URL, sha256: String, name: String, into: String) {
    self.url = url
    self.sha256 = sha256
    self.name = name
    self.into = into
  }

  public func download(fetcher: Fetcher, writer: DownloadWriter) throws {
    let data = try fetcher.file(at: url)
    guard SHA256.hex(data) == sha256 else {
      throw ReleaseError("The download \(name) does not have the SHA-256 in \(Configuration.fileName).")
    }
    try writer.write(data, to: "\(into)/\(name)")
    writer.report("Downloaded \(name) into \(into).")
  }
}

/// Writes downloaded files under the package root. A file is never overwritten, so two downloads of the same path fail.
public final class DownloadWriter {
  let root: URL
  let runner: CommandRunner
  /// Reports progress, such as a file that was downloaded.
  public let report: Reporter
  private var written = Set<String>()

  init(root: URL, runner: CommandRunner, report: @escaping Reporter) {
    self.root = root
    self.runner = runner
    self.report = report
  }

  /// Creates a directory, relative to the root, and its parents.
  public func createDirectory(_ path: String) throws {
    do {
      try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
    } catch {
      throw ReleaseError("Cannot create \(path): \(error.localizedDescription)")
    }
  }

  /// Writes data to a new file, relative to the root.
  public func write(_ data: Data, to path: String) throws {
    try create(path) { try data.write(to: $0, options: .withoutOverwriting) }
  }

  /// Copies a file to a new file, relative to the root.
  public func copy(_ source: URL, to path: String) throws {
    try create(path) { try FileManager.default.copyItem(at: source, to: $0) }
  }

  private func create(_ path: String, _ body: (URL) throws -> Void) throws {
    let url = root.appendingPathComponent(path)
    guard written.insert(path).inserted, !FileManager.default.fileExists(atPath: url.path) else {
      throw ReleaseError("Two downloads write \(path).")
    }
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try body(url)
    } catch {
      throw ReleaseError("Cannot write \(path): \(error.localizedDescription)")
    }
  }
}

/// Decodes a `download` entry of `spr.json` as the kind of download its keys name.
struct AnyDownload: Decodable {
  let download: any Download

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: DownloadEntry.Key.self)
    switch (container.contains(.artifact), container.contains(.release), container.contains(.url)) {
    case (true, false, false): download = try ArtifactDownload(from: decoder)
    case (false, true, false): download = try ReleaseAssetDownload(from: decoder)
    case (false, false, true): download = try URLDownload(from: decoder)
    default:
      try DownloadEntry.refuseUnknownKeys(decoder)
      _ = try DownloadEntry.into(container)
      throw DownloadEntry.invalid("each download takes exactly one of \"artifact\", \"release\", or \"url\".")
    }
  }
}

extension ArtifactDownload: Decodable {
  public init(from decoder: Decoder) throws {
    let entry = try DownloadEntry(decoder, keys: [.artifact], "an artifact download takes only \"artifact\" and \"into\".")
    self.init(name: try entry.pattern(.artifact), into: entry.into)
  }
}

extension ReleaseAssetDownload: Decodable {
  public init(from decoder: Decoder) throws {
    let entry = try DownloadEntry(decoder, keys: [.release, .asset], "a release download takes only \"release\", \"asset\", and \"into\".")
    guard let tag = try entry.text(.release), !tag.isEmpty,
      !tag.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
    else { throw DownloadEntry.invalid("a download's \"release\" must be a tag.") }
    guard entry.container.contains(.asset) else { throw DownloadEntry.invalid("a release download needs \"asset\".") }
    self.init(tag: tag, name: try entry.pattern(.asset), into: entry.into)
  }
}

extension URLDownload: Decodable {
  public init(from decoder: Decoder) throws {
    let entry = try DownloadEntry(
      decoder, keys: [.url, .sha256, .name], "a URL download takes only \"url\", \"sha256\", \"name\", and \"into\".")
    guard let value = try entry.text(.url), let components = URLComponents(string: value), components.scheme?.lowercased() == "https",
      let host = components.host, !host.isEmpty, components.user == nil, components.password == nil, components.fragment == nil,
      let url = components.url
    else { throw DownloadEntry.invalid("a download's \"url\" must be an HTTPS URL without credentials or a fragment.") }
    guard let sha256 = try entry.text(.sha256), SHA256.isDigest(sha256) else {
      throw DownloadEntry.invalid("a URL download needs \"sha256\", 64 hexadecimal digits.")
    }
    let name = try entry.text(.name) ?? String(components.path.split(separator: "/").last ?? "")
    guard DownloadEntry.isFileName(name) else {
      throw DownloadEntry.invalid("a URL download needs a file name. Set \"name\" when the URL does not end in one.")
    }
    self.init(url: url, sha256: sha256.lowercased(), name: name, into: entry.into)
  }
}

/// The keys and checks that every kind of download entry shares.
struct DownloadEntry {
  enum Key: String, CodingKey, CaseIterable {
    case artifact, release, asset, url, sha256, name, into
  }

  private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
  }

  let container: KeyedDecodingContainer<Key>
  let into: String

  /// Reads an entry that may have only these keys besides `into`, and checks its `into`.
  init(_ decoder: Decoder, keys: Set<Key>, _ message: String) throws {
    try Self.refuseUnknownKeys(decoder)
    container = try decoder.container(keyedBy: Key.self)
    into = try Self.into(container)
    for key in Key.allCases where key != .into && !keys.contains(key) && container.contains(key) { throw Self.invalid(message) }
  }

  /// The `into` of an entry, which must be a relative directory outside `.git`.
  static func into(_ container: KeyedDecodingContainer<Key>) throws -> String {
    guard let into = try container.decodeIfPresent(String.self, forKey: .into), !into.isEmpty else {
      throw Self.invalid("each download needs \"into\".")
    }
    let segments = into.split(separator: "/", omittingEmptySubsequences: false)
    guard !into.hasPrefix("/"), !into.contains("\\"), !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
      segments.first?.lowercased() != ".git"
    else {
      throw Self.invalid("the download directory \"\(into)\" must be relative to the package root, outside .git, without . or .. segments.")
    }
    return into
  }

  static func invalid(_ message: String) -> ReleaseError { ReleaseError("Invalid \(Configuration.fileName): \(message)") }

  static func refuseUnknownKeys(_ decoder: Decoder) throws {
    for key in try decoder.container(keyedBy: AnyKey.self).allKeys where Key(rawValue: key.stringValue) == nil {
      throw invalid("a download has an unknown key \"\(key.stringValue)\".")
    }
  }

  func text(_ key: Key) throws -> String? { try container.decodeIfPresent(String.self, forKey: key) }

  /// A name or glob, which must not be empty.
  func pattern(_ key: Key) throws -> String {
    guard let value = try text(key), !value.isEmpty else { throw Self.invalid("a download's \"\(key.rawValue)\" is empty.") }
    do {
      _ = try Glob(value)
    } catch let error as ReleaseError {
      throw Self.invalid(error.message)
    }
    return value
  }

  /// Matches a name exactly, or as a glob when it has a glob character.
  static func matcher(_ pattern: String) throws -> (String) -> Bool {
    let glob = try Glob(pattern)
    return { Glob.isPattern(pattern) ? glob.matches($0) : $0 == pattern }
  }

  /// Whether a name can be a file name inside a directory.
  static func isFileName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.contains { "/\\:".contains($0) }
      && !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
  }
}
