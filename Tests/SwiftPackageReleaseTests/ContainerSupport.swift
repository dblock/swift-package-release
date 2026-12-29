import Foundation

@testable import SwiftPackageRelease

/// Writes tar archives, and the `docker save` and OCI layout archives that a build attaches.
enum ImageArchive {
  static func tar(_ entries: [(String, Data)]) -> Data { tar(entries.map { (name: $0.0, type: "0", data: $0.1) }) }

  /// Entries with their types, such as 5 for a directory and 2 for a symbolic link.
  static func tar(_ entries: [(name: String, type: String, data: Data)]) -> Data {
    var output = Data()
    for (name, type, data) in entries {
      var header = [UInt8](repeating: 0, count: 512)
      func field(_ value: String, _ offset: Int) { for (index, byte) in value.utf8.enumerated() { header[offset + index] = byte } }
      func octal(_ value: Int, _ width: Int) -> String {
        let digits = String(value, radix: 8)
        return String(repeating: "0", count: width - digits.count) + digits
      }
      field(name, 0)
      field("0000644", 100)
      field("0000000", 108)
      field("0000000", 116)
      field(octal(data.count, 11), 124)
      field(octal(0, 11), 136)
      field("        ", 148)
      field(type, 156)
      field("ustar", 257)
      field("00", 263)
      field(octal(header.reduce(0) { $0 + Int($1) }, 6), 148)
      header[154] = 0
      output.append(contentsOf: header)
      output.append(data)
      output.append(Data(count: (512 - data.count % 512) % 512))
    }
    output.append(Data(count: 1024))
    return output
  }

  static func config(architecture: String, layers: [Data]) -> Data {
    let digests = layers.map { "\"sha256:\(SHA256.hex($0))\"" }.joined(separator: ",")
    return Data(#"{"architecture":"\#(architecture)","os":"linux","rootfs":{"type":"layers","diff_ids":[\#(digests)]}}"#.utf8)
  }

  /// A `docker save` archive of one image with one uncompressed layer.
  static func saved(_ architecture: String = "amd64", content: String = "hello") -> Data {
    let layer = tar([("app", Data(content.utf8))])
    let config = config(architecture: architecture, layers: [layer])
    let name = "\(SHA256.hex(config)).json"
    return tar([
      ("manifest.json", Data(#"[{"Config":"\#(name)","Layers":["layer.tar"]}]"#.utf8)), (name, config), ("layer.tar", layer),
    ])
  }

  /// A `docker save` archive of one image with these layers.
  static func saved(_ architecture: String = "amd64", layers: [Data]) -> Data {
    let config = config(architecture: architecture, layers: layers)
    let names = layers.indices.map { "\($0)/layer.tar" }
    let list = names.map { "\"\($0)\"" }.joined(separator: ",")
    return tar([("manifest.json", Data(#"[{"Config":"config","Layers":[\#(list)]}]"#.utf8)), ("config", config)] + zip(names, layers))
  }

  /// An OCI layout archive, with the layer as it is given, compressed or not.
  static func layout(_ architecture: String = "arm64", layer: Data? = nil, tar uncompressed: Data? = nil) -> Data {
    let inside = uncompressed ?? tar([("app", Data("hello".utf8))])
    let stored = layer ?? inside
    let config = config(architecture: architecture, layers: [inside])
    func descriptor(_ type: String, _ data: Data) -> String {
      #"{"mediaType":"\#(type)","digest":"sha256:\#(SHA256.hex(data))","size":\#(data.count)}"#
    }
    let manifest = Data(
      #"{"schemaVersion":2,"config":\#(descriptor("application/vnd.oci.image.config.v1+json", config)),"layers":[\#(descriptor("application/vnd.oci.image.layer.v1.tar", stored))]}"#
        .utf8)
    let index = Data(
      #"{"schemaVersion":2,"manifests":[\#(descriptor("application/vnd.oci.image.manifest.v1+json", manifest))]}"#.utf8)
    return tar(
      [("oci-layout", Data(#"{"imageLayoutVersion":"1.0.0"}"#.utf8)), ("index.json", index)]
        + [config, manifest, stored].map { ("blobs/sha256/\(SHA256.hex($0))", $0) })
  }
}

/// A registry in memory, which records what is written to it.
final class FakeRegistry: ContainerRegistry, @unchecked Sendable {
  private let lock = NSLock()
  private var blobs: Set<String> = []
  private var manifests: [String: String] = [:]
  private var log: [String] = []
  var failure: ReleaseError?
  /// Runs on the first upload, such as to publish a newer version while this one uploads.
  var onUpload: (@Sendable (FakeRegistry) -> Void)?

  private func locked<T>(_ body: () -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body()
  }

  var writes: [String] { locked { log } }
  func digest(_ tag: String) -> String? { locked { manifests[tag] } }
  func seed(_ tag: String, _ digest: String = "sha256:other") { locked { manifests[tag] = digest } }

  func tags() throws -> [String] {
    if let failure { throw failure }
    return locked { manifests.keys.filter { !$0.hasPrefix("sha256:") }.sorted() }
  }

  func hasBlob(_ digest: String) throws -> Bool { locked { blobs.contains(digest) } }

  func putBlob(_ blob: ContainerBlob) throws {
    if let onUpload {
      self.onUpload = nil
      onUpload(self)
    }
    locked {
      blobs.insert(blob.digest)
      log.append("blob \(blob.digest)")
    }
  }

  func manifestDigest(_ reference: String) throws -> String? { locked { manifests[reference] } }

  func putManifest(_ reference: String, _ manifest: ContainerBlob) throws {
    locked {
      manifests[reference] = manifest.digest
      log.append("manifest \(reference)")
    }
  }
}
