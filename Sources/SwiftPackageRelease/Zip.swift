import Foundation

/// Reads the central directory of a ZIP file, so that its entries can be checked before anything is extracted.
enum ZipArchive {
  struct Entry: Equatable, Sendable {
    /// The path in the archive, without a trailing `/` for a directory.
    let path: String
    let isDirectory: Bool
    /// The size after extraction.
    let size: UInt64
  }

  /// The entries of an archive. A path that is absolute, has `..`, `.`, or an empty segment, a backslash, a colon, or a control
  /// character, an entry that is neither a regular file nor a directory, such as a symbolic link, and an encrypted entry are errors.
  static func entries(_ data: Data, name: String) throws -> [Entry] {
    try data.withUnsafeBytes { try entries(UnsafeRawBufferPointer($0), name: name) }
  }

  private static func entries(_ bytes: UnsafeRawBufferPointer, name: String) throws -> [Entry] {
    let invalid = ReleaseError("The artifact \(name) is not a valid ZIP file.")
    func u16(_ offset: Int) throws -> Int {
      guard offset >= 0, offset + 2 <= bytes.count else { throw invalid }
      return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
    }
    func u32(_ offset: Int) throws -> UInt64 {
      guard offset >= 0, offset + 4 <= bytes.count else { throw invalid }
      return (0..<4).reduce(UInt64(0)) { $0 | UInt64(bytes[offset + $1]) << (8 * UInt64($1)) }
    }
    func int(_ value: UInt64) throws -> Int {
      guard value <= UInt64(bytes.count) else { throw invalid }
      return Int(value)
    }

    // The end of central directory record is in the last 22 bytes plus a comment of up to 65,535 bytes.
    var end: Int?
    var offset = bytes.count - 22
    while offset >= max(0, bytes.count - 22 - 65_535) {
      if try u32(offset) == 0x0605_4b50 {
        end = offset
        break
      }
      offset -= 1
    }
    guard let end else { throw invalid }
    let count = try u16(end + 10)
    let directory = try u32(end + 16)
    guard count != 0xFFFF, directory != 0xFFFF_FFFF else {
      throw ReleaseError("The artifact \(name) is a ZIP64 file, which is larger than spr downloads.")
    }

    var entries: [Entry] = []
    var paths = Set<String>()
    var position = try int(directory)
    for _ in 0..<count {
      guard try u32(position) == 0x0201_4b50 else { throw invalid }
      let host = try u16(position + 4) >> 8
      let flags = try u16(position + 8)
      let size = try u32(position + 24)
      let nameLength = try u16(position + 28)
      let extraLength = try u16(position + 30)
      let commentLength = try u16(position + 32)
      let attributes = try u32(position + 38)
      let nameStart = position + 46
      guard nameStart + nameLength + extraLength <= bytes.count else { throw invalid }
      guard size != 0xFFFF_FFFF else { throw ReleaseError("The artifact \(name) is a ZIP64 file, which is larger than spr downloads.") }
      guard flags & 1 == 0 else { throw ReleaseError("The artifact \(name) has an encrypted entry.") }
      guard let raw = String(bytes: bytes[nameStart..<nameStart + nameLength], encoding: .utf8) else {
        throw ReleaseError("The artifact \(name) has an entry whose name is not UTF-8.")
      }
      // unzip applies Unix modes from most hosts, so read them whenever they are there.
      let mode = attributes >> 16 & 0o170000
      let isDirectory = raw.hasSuffix("/") || mode == 0o040000 || (host == 0 && attributes & 0x10 != 0)
      let path = isDirectory && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
      guard safe(path) else { throw ReleaseError("The artifact \(name) has an unsafe path, \(raw).") }
      guard isDirectory ? mode == 0 || mode == 0o040000 : mode == 0 || mode == 0o100000 else {
        throw ReleaseError("The artifact \(name) has an entry that is not a regular file, \(raw).")
      }
      guard paths.insert(path).inserted else { throw ReleaseError("The artifact \(name) has two entries named \(path).") }
      entries.append(Entry(path: path, isDirectory: isDirectory, size: isDirectory ? 0 : size))
      position = nameStart + nameLength + extraLength + commentLength
    }
    return entries
  }

  /// Whether a relative path stays inside the directory it is extracted into.
  static func safe(_ path: String) -> Bool {
    !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\") && !path.contains(":")
      && !path.unicodeScalars.contains { $0.properties.generalCategory == .control }
      && !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
  }
}
