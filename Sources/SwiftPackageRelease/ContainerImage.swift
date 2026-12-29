import Foundation

/// A blob or a manifest that a registry stores by its digest.
struct ContainerBlob: Equatable, Sendable {
  let mediaType: String
  /// `sha256:` and 64 hexadecimal digits.
  let digest: String
  let data: Data

  init(mediaType: String, data: Data) {
    self.mediaType = mediaType
    self.data = data
    digest = "sha256:\(SHA256.hex(data))"
  }

  fileprivate var descriptor: [String: CanonicalJSON] {
    ["mediaType": .string(mediaType), "digest": .string(digest), "size": .number(data.count)]
  }
}

/// JSON written the same way on every platform, with sorted keys and no spaces, so that digests do not depend on Foundation.
private indirect enum CanonicalJSON {
  case string(String)
  case number(Int)
  case array([CanonicalJSON])
  case object([String: CanonicalJSON])

  var text: String {
    switch self {
    case .string(let value): return Self.quoted(value)
    case .number(let value): return String(value)
    case .array(let values): return "[\(values.map(\.text).joined(separator: ","))]"
    case .object(let values):
      return "{\(values.sorted { $0.key < $1.key }.map { "\(Self.quoted($0.key)):\($0.value.text)" }.joined(separator: ","))}"
    }
  }

  private static func quoted(_ value: String) -> String {
    var output = "\""
    for scalar in value.unicodeScalars {
      switch scalar {
      case "\"": output += "\\\""
      case "\\": output += "\\\\"
      default:
        if scalar.value < 0x20 {
          let hex = String(scalar.value, radix: 16)
          output += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
        } else {
          output.unicodeScalars.append(scalar)
        }
      }
    }
    return output + "\""
  }
}

/// One image for one platform, read from a `docker save` archive or an OCI layout.
struct ContainerImage: Sendable {
  static let configType = "application/vnd.oci.image.config.v1+json"
  static let layerType = "application/vnd.oci.image.layer.v1.tar+gzip"
  static let manifestType = "application/vnd.oci.image.manifest.v1+json"
  static let indexType = "application/vnd.oci.image.index.v1+json"
  /// The most bytes an archive, and each of its layers, may hold once uncompressed.
  static let limit = 2 << 30

  let config: ContainerBlob
  let layers: [ContainerBlob]
  let os: String
  let architecture: String
  let variant: String?

  var platform: String { [os, architecture, variant].compactMap { $0 }.joined(separator: "/") }

  /// Adds the name of the image's file to an error.
  static func naming<Result>(_ name: String, _ body: () throws -> Result) throws -> Result {
    do {
      return try body()
    } catch {
      throw ReleaseError("Cannot read the image \(name). \((error as? ReleaseError)?.message ?? error.localizedDescription)")
    }
  }

  /// The blobs the registry must hold before it accepts the manifest.
  var blobs: [ContainerBlob] { [config] + layers }

  var manifest: ContainerBlob {
    Self.document(
      Self.manifestType,
      [
        "schemaVersion": .number(2), "mediaType": .string(Self.manifestType), "config": .object(config.descriptor),
        "layers": .array(layers.map { .object($0.descriptor) }),
      ])
  }

  private static func document(_ type: String, _ value: [String: CanonicalJSON]) -> ContainerBlob {
    ContainerBlob(mediaType: type, data: Data(CanonicalJSON.object(value).text.utf8))
  }

  /// The index of the images, one manifest for each platform, in the order of the platforms.
  static func index(_ images: [ContainerImage]) throws -> ContainerBlob {
    var entries: [String: CanonicalJSON] = [:]
    for image in images {
      var platform: [String: CanonicalJSON] = ["os": .string(image.os), "architecture": .string(image.architecture)]
      if let variant = image.variant { platform["variant"] = .string(variant) }
      var entry = image.manifest.descriptor
      entry["platform"] = .object(platform)
      guard entries.updateValue(.object(entry), forKey: image.platform) == nil else {
        throw ReleaseError("Two container images are for the platform \(image.platform).")
      }
    }
    return document(
      indexType,
      [
        "schemaVersion": .number(2), "mediaType": .string(indexType),
        "manifests": .array(entries.sorted { $0.key < $1.key }.map(\.value)),
      ])
  }
}

/// Reads the image in an archive, and checks every digest, so the registry gets the image the file describes and no other.
struct ContainerArchiveReader {
  let runner: CommandRunner
  var limit = ContainerImage.limit

  private struct Descriptor: Decodable {
    let mediaType: String?
    let digest: String
    let annotations: [String: String]?
  }

  private struct Manifest: Decodable {
    let manifests: [Descriptor]?
    let config: Descriptor?
    let layers: [Descriptor]?
  }

  private struct SavedImage: Decodable {
    // The keys are those of `manifest.json`.
    let config: String
    let layers: [String]

    enum CodingKeys: String, CodingKey {
      case config = "Config"
      case layers = "Layers"
    }
  }

  private struct ImageConfig: Decodable {
    struct RootFS: Decodable {
      let diffIDs: [String]?

      enum CodingKeys: String, CodingKey {
        case diffIDs = "diff_ids"
      }
    }
    let os: String?
    let architecture: String?
    let variant: String?
    let rootfs: RootFS?
  }

  /// Reads the image, and the operating system that its layers hold.
  func readWithOperatingSystem(_ file: URL) throws -> (ContainerImage, OperatingSystem?) {
    var reader = OperatingSystemReader()
    let image = try read(file) { try reader.add($0, limit: limit) }
    return (image, try reader.operatingSystem(os: image.os))
  }

  /// Reads the image. `eachLayer` gets the tar archive of each layer, from the lowest to the highest.
  func read(_ file: URL, eachLayer: (Data) throws -> Void = { _ in }) throws -> ContainerImage {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("spr-image-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    var archive = try Data(contentsOf: file, options: .mappedIfSafe)
    try refuseZstd(archive, "The archive")
    if Gzip.isCompressed(archive) { archive = try decompress(file, in: scratch) }
    let files = try Tar.files(archive, limit: limit)
    if files["manifest.json"] != nil { return try savedImage(files, in: scratch, eachLayer: eachLayer) }
    if files["index.json"] != nil { return try layoutImage(files, in: scratch, eachLayer: eachLayer) }
    throw ReleaseError("It holds no manifest.json or index.json.")
  }

  /// The image of a `docker save` archive, whose `manifest.json` names the files.
  private func savedImage(_ files: [String: Data], in scratch: URL, eachLayer: (Data) throws -> Void) throws -> ContainerImage {
    let listed = try decode([SavedImage].self, try file("manifest.json", in: files), "manifest.json")
    guard listed.count == 1, let saved = listed.first else { throw ReleaseError("manifest.json does not list exactly one image.") }
    let config = try file(saved.config, in: files)
    // A name that holds a digest, as `<hex>.json` and `blobs/sha256/<hex>` do, must match the file.
    var named: Substring = saved.config[...]
    if named.hasPrefix("blobs/sha256/") { named = named.dropFirst(13) } else if named.hasSuffix(".json") { named = named.dropLast(5) }
    if SHA256.isDigest(String(named)), named.lowercased() != SHA256.hex(config) {
      throw ReleaseError("The configuration \(saved.config) has another digest than its name.")
    }
    return try image(config: config, layers: saved.layers.map { ($0, try file($0, in: files)) }, in: scratch, eachLayer: eachLayer)
  }

  /// The image of an OCI layout, which `index.json` leads to.
  private func layoutImage(_ files: [String: Data], in scratch: URL, eachLayer: (Data) throws -> Void) throws -> ContainerImage {
    var manifest = try decode(Manifest.self, try file("index.json", in: files), "index.json")
    // A build that attaches provenance puts an index with the attestations beside the image.
    for _ in 0..<2 {
      guard let manifests = manifest.manifests else { break }
      let images = manifests.filter { $0.annotations?["vnd.docker.reference.type"] != "attestation-manifest" }
      guard images.count == 1, let next = images.first else { throw ReleaseError("index.json does not lead to exactly one image.") }
      manifest = try decode(Manifest.self, try blob(next, in: files), "The manifest")
    }
    guard let config = manifest.config, let layers = manifest.layers else { throw ReleaseError("index.json leads to no image manifest.") }
    return try image(
      config: try blob(config, in: files), layers: layers.map { ($0.digest, try blob($0, in: files)) }, in: scratch, eachLayer: eachLayer)
  }

  private func image(config: Data, layers: [(String, Data)], in scratch: URL, eachLayer: (Data) throws -> Void) throws -> ContainerImage {
    let parsed = try decode(ImageConfig.self, config, "The configuration")
    guard let os = parsed.os, !os.isEmpty, let architecture = parsed.architecture, !architecture.isEmpty else {
      throw ReleaseError("The configuration names no operating system or architecture.")
    }
    let diffIDs = parsed.rootfs?.diffIDs ?? []
    guard diffIDs.count == layers.count else {
      throw ReleaseError("The configuration has \(diffIDs.count) layer digests for \(layers.count) layers.")
    }
    let blobs = try zip(layers, diffIDs).map { layer, diffID -> ContainerBlob in
      let (name, stored) = layer
      try refuseZstd(stored, "The layer \(name)")
      // A layer that is already compressed goes to the registry as it is, and the configuration's digest is of the tar inside.
      let compressed = Gzip.isCompressed(stored)
      var tar = stored
      if compressed {
        let input = scratch.appendingPathComponent("layer.gz")
        try stored.write(to: input)
        tar = try decompress(input, in: scratch)
      }
      guard "sha256:\(SHA256.hex(tar))" == diffID else {
        throw ReleaseError("The layer \(name) has another digest than the configuration lists.")
      }
      try eachLayer(tar)
      return ContainerBlob(mediaType: ContainerImage.layerType, data: compressed ? stored : Gzip.compress(stored))
    }
    return ContainerImage(
      config: ContainerBlob(mediaType: ContainerImage.configType, data: config), layers: blobs, os: os, architecture: architecture,
      variant: parsed.variant)
  }

  /// Decompresses with the system's `gzip` into a file, and stops one byte past the limit.
  private func decompress(_ input: URL, in scratch: URL) throws -> Data {
    let output = scratch.appendingPathComponent("uncompressed-\(UUID().uuidString)")
    let status = scratch.appendingPathComponent("status-\(UUID().uuidString)")
    // A pipeline has the status of its last command, so the status of gzip goes to a file.
    try runner.output(
      "sh",
      [
        "-c", #"{ gzip -dc < "$1"; echo "$?" > "$4"; } | head -c "$2" > "$3""#, "sh", input.path, String(limit + 1), output.path,
        status.path,
      ], in: scratch)
    let data = try Data(contentsOf: output, options: .mappedIfSafe)
    // Past the limit, gzip stops on the closed pipe, so its status says nothing then.
    guard data.count <= limit else { throw ReleaseError("It holds more than \(limit) bytes.") }
    guard try String(contentsOf: status, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == "0" else {
      throw ReleaseError("gzip cannot decompress it, so it is truncated or damaged, or gzip is missing.")
    }
    return data
  }

  private func refuseZstd(_ data: Data, _ what: String) throws {
    if data.starts(with: [0x28, 0xb5, 0x2f, 0xfd]) { throw ReleaseError("\(what) is compressed with zstd, which is not supported.") }
  }

  private func file(_ name: String, in files: [String: Data]) throws -> Data {
    var path = name
    while path.hasPrefix("./") { path.removeFirst(2) }
    guard let data = files[path] else { throw ReleaseError("It holds no \(name).") }
    return data
  }

  private func blob(_ descriptor: Descriptor, in files: [String: Data]) throws -> Data {
    let parts = descriptor.digest.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0] == "sha256", SHA256.isDigest(String(parts[1])) else {
      throw ReleaseError("It names a blob by something other than a SHA-256 digest.")
    }
    let data = try file("blobs/sha256/\(parts[1])", in: files)
    guard SHA256.hex(data) == parts[1].lowercased() else {
      throw ReleaseError("The blob \(descriptor.digest) has another digest than its name.")
    }
    return data
  }

  private func decode<T: Decodable>(_ type: T.Type, _ data: Data, _ what: String) throws -> T {
    do {
      return try JSONDecoder().decode(type, from: Data(data))
    } catch {
      throw ReleaseError("\(what) is not the JSON of a container image.")
    }
  }
}
