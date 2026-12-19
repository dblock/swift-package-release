import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct SHA256Tests {
  @Test(arguments: [
    ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
    ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
    (
      "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
      "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
    ),
  ])
  func hashesKnownValues(_ text: String, _ expected: String) {
    #expect(SHA256.hex(Data(text.utf8)) == expected)
  }

  @Test func hashesAMillionBytes() {
    #expect(
      SHA256.hex(Data(repeating: UInt8(ascii: "a"), count: 1_000_000))
        == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
  }

  @Test(arguments: [1, 3, 63, 64, 65, 127, 1000])
  func hashesInPiecesLikeAtOnce(_ piece: Int) {
    let data = Data((0..<1500).map { UInt8($0 % 251) })
    var hash = SHA256()
    var offset = 0
    while offset < data.count {
      hash.update(data[offset..<min(offset + piece, data.count)])
      offset += piece
    }
    #expect(hash.finalize() == SHA256.hex(data))
  }

  @Test func hashesAFile() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("spr-sha-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: url) }
    let data = Data(repeating: 7, count: (1 << 20) + 5)
    try data.write(to: url)
    let (sha256, size) = try SHA256.file(url)
    #expect(sha256 == SHA256.hex(data))
    #expect(size == data.count)
    #expect(throws: ReleaseError.self) { try SHA256.file(url.appendingPathExtension("missing")) }
  }

  @Test func recognizesDigests() {
    #expect(SHA256.isDigest(String(repeating: "aF0", count: 21) + "9"))
    #expect(!SHA256.isDigest(String(repeating: "a", count: 63)))
    #expect(!SHA256.isDigest(String(repeating: "g", count: 64)))
  }
}
