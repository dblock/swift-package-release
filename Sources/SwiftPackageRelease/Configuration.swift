import Foundation

/// The optional, data-only `spr.json` at the root of a package.
public struct Configuration: Equatable, Sendable {
  /// A file and a regular expression with exactly one capture group, which is replaced with a version.
  public struct Reference: Codable, Equatable, Sendable {
    public var file: String
    public var pattern: String

    public init(file: String, pattern: String) {
      self.file = file
      self.pattern = pattern
    }
  }

  public static let fileName = "spr.json"

  /// The changelog, relative to the root.
  public var changelog = "CHANGELOG.md"
  /// A prefix for tag names, such as `v`. Empty by default, which is what Swift Package Manager examples use.
  public var tagPrefix = ""
  /// The remote that receives the release.
  public var remote = "origin"
  /// The branch that releases are made from. Defaults to the remote's default branch.
  public var branch: String?
  /// Files whose version follows the package: updated to the release in the release commit and to the next version afterwards.
  public var versionReferences: [Reference] = []
  /// Files that pin the released version, such as installation snippets, updated in the release commit only.
  public var releaseReferences: [Reference] = []
  /// Commands run in the root after the release edits and before anything is committed, such as `["swift", "test"]`.
  public var validate: [[String]] = []
  /// Whether to create a GitHub Release from the changelog notes.
  public var githubRelease = true

  public init() {}

  /// Reads `spr.json` from the root, or returns the defaults when there is none.
  public static func load(from root: URL) throws -> Configuration {
    let url = root.appendingPathComponent(fileName)
    guard FileManager.default.fileExists(atPath: url.path) else { return Configuration() }
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch {
      throw ReleaseError("Cannot read \(fileName): \(error.localizedDescription)")
    }
    do {
      return try JSONDecoder().decode(Configuration.self, from: data)
    } catch let error as ReleaseError {
      throw error
    } catch let DecodingError.keyNotFound(key, _) {
      throw ReleaseError("Invalid \(fileName): missing \"\(key.stringValue)\".")
    } catch let DecodingError.typeMismatch(_, context) {
      throw ReleaseError("Invalid \(fileName): \(context.codingPath.map(\.stringValue).joined(separator: ".")) has the wrong type.")
    } catch {
      throw ReleaseError("Invalid \(fileName): \(error.localizedDescription)")
    }
  }
}

extension Configuration: Decodable {
  private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
  }

  private static let knownKeys: Set<String> = [
    "changelog", "tagPrefix", "remote", "branch", "versionReferences", "releaseReferences", "validate", "githubRelease",
  ]

  public init(from decoder: Decoder) throws {
    self.init()
    let container = try decoder.container(keyedBy: AnyKey.self)
    // Reject unknown keys so that a typo is not silently ignored.
    for key in container.allKeys where !Configuration.knownKeys.contains(key.stringValue) {
      throw ReleaseError("Invalid \(Configuration.fileName): unknown key \"\(key.stringValue)\".")
    }
    func key(_ name: String) -> AnyKey { AnyKey(stringValue: name)! }
    changelog = try container.decodeIfPresent(String.self, forKey: key("changelog")) ?? changelog
    tagPrefix = try container.decodeIfPresent(String.self, forKey: key("tagPrefix")) ?? tagPrefix
    remote = try container.decodeIfPresent(String.self, forKey: key("remote")) ?? remote
    branch = try container.decodeIfPresent(String.self, forKey: key("branch"))
    versionReferences = try container.decodeIfPresent([Reference].self, forKey: key("versionReferences")) ?? []
    releaseReferences = try container.decodeIfPresent([Reference].self, forKey: key("releaseReferences")) ?? []
    validate = try container.decodeIfPresent([[String]].self, forKey: key("validate")) ?? []
    githubRelease = try container.decodeIfPresent(Bool.self, forKey: key("githubRelease")) ?? githubRelease
  }
}
