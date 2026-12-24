import Foundation

/// The software bill of materials that a project builds and a release publishes: SPDX 2 JSON or CycloneDX JSON, the documents that
/// `actions/attest` signs.
public struct SBOM: Equatable, Sendable {
  /// The largest document that `actions/attest` accepts.
  static let limit = 16 * 1024 * 1024

  public let file: URL
  /// The type of the attestation that `actions/attest` signs for this document.
  public let predicateType: String

  /// Reads a document, and throws when it is missing, too large, or neither format.
  public init(contentsOf file: URL) throws {
    let name = file.lastPathComponent
    guard FileManager.default.fileExists(atPath: file.path), try ReleaseAssets.isRegularFile(file) else {
      throw ReleaseError("The SBOM \(name) is not a regular file.")
    }
    let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber
    guard let size, size.intValue <= Self.limit else {
      throw ReleaseError("The SBOM \(name) is larger than 16 MiB, the most that GitHub attests.")
    }
    guard let type = Self.predicateType(try Data(contentsOf: file)) else {
      throw ReleaseError("The SBOM \(name) is not SPDX 2 JSON, or CycloneDX JSON with a serialNumber and a specVersion.")
    }
    self.file = file
    self.predicateType = type
  }

  /// The parts of a document that name its format. A key that holds something else than text makes the document invalid.
  private struct Header: Decodable {
    let spdxVersion: String?
    let identifier: String?
    let bomFormat: String?
    let serialNumber: String?
    let specVersion: String?

    enum CodingKeys: String, CodingKey {
      case spdxVersion, bomFormat, serialNumber, specVersion
      case identifier = "SPDXID"
    }
  }

  private static func predicateType(_ data: Data) -> String? {
    guard let header = try? JSONDecoder().decode(Header.self, from: data) else { return nil }
    if let version = header.spdxVersion, header.identifier?.isEmpty == false {
      let minor = version.dropFirst("SPDX-2.".count)
      guard version.hasPrefix("SPDX-2."), !minor.isEmpty, minor.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
      return "https://spdx.dev/Document/v2.\(minor)"
    }
    guard header.bomFormat == "CycloneDX", header.serialNumber?.isEmpty == false, header.specVersion?.isEmpty == false else {
      return nil
    }
    return "https://cyclonedx.org/bom"
  }

  /// The path of a configured SBOM relative to the root, without `.` segments. Throws when it leaves the root, or when GitHub would
  /// not keep its name.
  static func path(_ path: String) throws -> String {
    let segments = path.split(separator: "/", omittingEmptySubsequences: false).filter { $0 != "." }
    guard let name = segments.last, !path.contains("\\"), !segments.contains(".."), !segments.contains(""), segments.first != ".git" else {
      throw ReleaseError(
        "Invalid \(Configuration.fileName): sbom must be the path of a file inside the package, such as .build/release.spdx.json.")
    }
    guard ReleaseAssets.isAssetName(String(name)) else {
      throw ReleaseError(
        "Invalid \(Configuration.fileName): sbom has a name that GitHub would change. Use letters, digits, and . _ - + only, not starting with a dot."
      )
    }
    return segments.joined(separator: "/")
  }

  /// Checks that the project built the file, inside the root rather than behind a symbolic link.
  static func check(_ path: String, in root: URL) throws {
    var url = root
    for segment in path.split(separator: "/") {
      url.appendPathComponent(String(segment))
      guard let type = try? ReleaseAssets.fileType(url) else {
        throw ReleaseError("The SBOM \(path) does not exist. Build it in the package-command, or download it.")
      }
      guard type != .typeSymbolicLink else {
        throw ReleaseError("The SBOM \(path) is a symbolic link, or in one. It must be a regular file inside the package.")
      }
    }
  }
}
