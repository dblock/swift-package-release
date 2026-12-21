import Foundation
import Testing

@testable import SwiftPackageRelease

struct ContainerImageTests {
  private func scratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spr-image-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func read(_ archive: Data, limit: Int = ContainerImage.limit) throws -> ContainerImage {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("image.tar")
    try archive.write(to: file)
    var reader = ContainerArchiveReader(runner: ProcessRunner())
    reader.limit = limit
    return try reader.read(file)
  }

  private func gunzip(_ data: Data) throws -> Data {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    try data.write(to: directory.appendingPathComponent("data.gz"))
    let result = try ProcessRunner().run("sh", ["-c", "gzip -dc data.gz > data"], in: directory)
    #expect(result.status == 0, "\(result.error)")
    return try Data(contentsOf: directory.appendingPathComponent("data"))
  }

  @Test func compressesDeterministicallyWhatGzipReads() throws {
    var noise: UInt64 = 0x9E37_79B9
    let random = Data(
      (0..<200_000).map { _ -> UInt8 in
        noise = noise &* 6_364_136_223_846_793_005 &+ 1
        return UInt8(truncatingIfNeeded: noise >> 56)
      })
    let text = Data(String(repeating: "swift package release ", count: 20_000).utf8)
    for data in [Data(), Data("a".utf8), text, random, text + random + text] {
      let compressed = Gzip.compress(data)
      #expect(compressed == Gzip.compress(data))
      #expect(compressed.prefix(10) == Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff]))
      #expect(try gunzip(compressed) == data)
    }
    #expect(Gzip.compress(text).count < text.count / 20)
    #expect(Gzip.compress(random).count < random.count + 200)
  }

  @Test func refusesATruncatedOrDamagedCompressedFile() throws {
    let inside = ImageArchive.tar([("app", Data("hello".utf8))])
    let compressed = Gzip.compress(inside)
    var damaged = compressed
    damaged[damaged.count - 5] ^= 1
    for layer in [Data(compressed.dropLast(8)), damaged] {
      let message = thrownError { _ = try read(ImageArchive.layout(layer: layer, tar: inside)) }?.message ?? ""
      #expect(message.contains("gzip cannot decompress it"), "\(message)")
    }
    #expect(thrownError { _ = try read(Data(Gzip.compress(ImageArchive.saved()).dropLast(8))) } != nil)
  }

  @Test func readsDockerSaveAndLayoutArchives() throws {
    let saved = try read(ImageArchive.saved())
    #expect(saved.platform == "linux/amd64")
    #expect(saved.layers.map(\.mediaType) == [ContainerImage.layerType])
    #expect(try gunzip(saved.layers[0].data) == ImageArchive.tar([("app", Data("hello".utf8))]))
    #expect(try read(ImageArchive.saved()).manifest == saved.manifest)

    let layout = try read(ImageArchive.layout())
    #expect(layout.platform == "linux/arm64")

    // A compressed layer and a compressed archive go through, and the layer is pushed as it is.
    let inside = ImageArchive.tar([("app", Data("hello".utf8))])
    let compressed = Gzip.compress(inside)
    let kept = try read(Gzip.compress(ImageArchive.layout(layer: compressed, tar: inside)))
    #expect(kept.layers[0].data == compressed)

    let index = try ContainerImage.index([saved, layout])
    #expect(try ContainerImage.index([layout, saved]) == index)
  }

  @Test func refusesWhatItCannotPublish() throws {
    let zstd = Data([0x28, 0xb5, 0x2f, 0xfd, 0, 0, 0, 0])
    let tampered = ImageArchive.tar([
      ("manifest.json", Data(#"[{"Config":"\#(String(repeating: "0", count: 64)).json","Layers":[]}]"#.utf8)),
      ("\(String(repeating: "0", count: 64)).json", ImageArchive.config(architecture: "amd64", layers: [])),
    ])
    let cases: [(Data, String)] = [
      (zstd, "zstd"), (ImageArchive.layout(layer: zstd), "zstd"), (tampered, "another digest than its name"),
      (Data("not a tar".utf8), "not a tar archive"), (ImageArchive.tar([("a", Data())]), "no manifest.json or index.json"),
      (ImageArchive.tar([("a", Data()), ("a", Data())]), "a twice"),
      (ImageArchive.layout(layer: Gzip.compress(Data("another".utf8))), "digest"),
    ]
    for (archive, expected) in cases {
      let message = thrownError { _ = try read(archive) }?.message ?? ""
      #expect(message.contains(expected), "\(message)")
    }
    for archive in [ImageArchive.saved(), Gzip.compress(ImageArchive.saved())] {
      #expect(thrownError { _ = try read(archive, limit: 1000) } != nil)
    }
    let image = try read(ImageArchive.saved())
    #expect(
      thrownError { _ = try ContainerImage.index([image, image]) }?.message == "Two container images are for the platform linux/amd64.")
  }
}
