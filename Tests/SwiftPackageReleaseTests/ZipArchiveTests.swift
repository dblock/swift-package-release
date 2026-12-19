import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct ZipArchiveTests {
  @Test func listsFilesAndDirectories() throws {
    let data = ZipWriter.archive([
      .init(path: "bin/", mode: 0o040755), .init(path: "bin/tool", data: Data("tool".utf8), mode: 0o100755),
      .init(path: "README", data: Data("hi".utf8), mode: 0),
    ])
    #expect(
      try ZipArchive.entries(data, name: "x") == [
        .init(path: "bin", isDirectory: true, size: 0), .init(path: "bin/tool", isDirectory: false, size: 4),
        .init(path: "README", isDirectory: false, size: 2),
      ])
  }

  @Test(arguments: ["../x", "a/../../x", "/etc/x", "a\\b", "C:x", "a//b", "./a", "a\u{1}b"])
  func rejectsUnsafePaths(_ path: String) {
    let data = ZipWriter.archive([.init(path: path, data: Data("x".utf8))])
    #expect(thrownError { _ = try ZipArchive.entries(data, name: "x") }?.message.hasPrefix("The artifact x has an unsafe path") == true)
  }

  @Test func rejectsASymbolicLink() {
    let data = ZipWriter.archive([.init(path: "link", data: Data("/etc/passwd".utf8), mode: 0o120777)])
    #expect(throws: ReleaseError("The artifact x has an entry that is not a regular file, link.")) {
      try ZipArchive.entries(data, name: "x")
    }
  }

  @Test func rejectsASymbolicLinkFromAnotherSystem() {
    let data = ZipWriter.archive([.init(path: "link", data: Data("/etc".utf8), mode: 0o120777, host: 16)])
    #expect(throws: ReleaseError("The artifact x has an entry that is not a regular file, link.")) {
      try ZipArchive.entries(data, name: "x")
    }
  }

  @Test func rejectsTwoEntriesWithTheSamePath() {
    let data = ZipWriter.archive([.init(path: "a", data: Data("1".utf8)), .init(path: "a", data: Data("2".utf8))])
    #expect(throws: ReleaseError("The artifact x has two entries named a.")) { try ZipArchive.entries(data, name: "x") }
  }

  @Test func rejectsAnEncryptedEntry() {
    var data = ZipWriter.archive([.init(path: "a", data: Data("x".utf8))])
    // The flags of the central directory entry, which follows the 31-byte local header and the 1-byte file.
    let central = 30 + 1 + 1
    data[central + 8] |= 1
    #expect(throws: ReleaseError("The artifact x has an encrypted entry.")) { try ZipArchive.entries(data, name: "x") }
  }

  @Test(arguments: [Data(), Data("not a zip file at all, just some text that is long enough".utf8)])
  func rejectsWhatIsNotAZipFile(_ data: Data) {
    #expect(throws: ReleaseError("The artifact x is not a valid ZIP file.")) { try ZipArchive.entries(data, name: "x") }
  }

  @Test func rejectsATruncatedDirectory() {
    var data = ZipWriter.archive([.init(path: "a", data: Data("x".utf8))])
    // Point the central directory past the end.
    data[data.count - 6] = 0xFF
    #expect(throws: ReleaseError("The artifact x is not a valid ZIP file.")) { try ZipArchive.entries(data, name: "x") }
  }

  @Test func rejectsZIP64() {
    var data = ZipWriter.archive([.init(path: "a", data: Data("x".utf8))])
    data[data.count - 12] = 0xFF
    data[data.count - 11] = 0xFF
    #expect(throws: ReleaseError("The artifact x is a ZIP64 file, which is larger than spr downloads.")) {
      try ZipArchive.entries(data, name: "x")
    }
  }

  @Test func rejectsANameThatIsNotUTF8() {
    var data = ZipWriter.archive([.init(path: "a", data: Data("x".utf8))])
    // The name in the central directory.
    data[30 + 1 + 1 + 46] = 0xFF
    #expect(throws: ReleaseError("The artifact x has an entry whose name is not UTF-8.")) { try ZipArchive.entries(data, name: "x") }
  }
}
