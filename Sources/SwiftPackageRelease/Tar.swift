import Foundation

/// Reads a tar archive held in memory: ustar, with the PAX and GNU extensions for long names.
enum Tar {
  struct Entry {
    enum Kind {
      case file, directory
      /// A link, a device, or another entry without contents.
      case other
    }
    let path: String
    let kind: Kind
    let data: Data
  }

  /// Every regular file by its path, without a leading `./`. The contents of all entries together stay within the limit.
  static func files(_ archive: Data, limit: Int) throws -> [String: Data] {
    var files: [String: Data] = [:]
    try read(archive, limit: limit) { entry in
      guard entry.kind == .file else { return }
      var path = entry.path
      while path.hasPrefix("./") { path.removeFirst(2) }
      guard files.updateValue(entry.data, forKey: path) == nil else { throw ReleaseError("It holds \(path) twice.") }
    }
    return files
  }

  /// Passes every entry on, in the order of the archive. The contents of all entries together stay within the limit.
  static func read(_ archive: Data, limit: Int, each: (Entry) throws -> Void) throws {
    let notTar = ReleaseError("It is not a tar archive.")
    guard archive.count >= 512 else { throw notTar }
    var remaining = limit
    var offset = archive.startIndex
    var longName: String?
    var paxSize: Int?
    while archive.endIndex - offset >= 512 {
      let header = [UInt8](archive[offset..<offset + 512])
      if header.allSatisfy({ $0 == 0 }) { break }
      let checksum = header.enumerated().reduce(0) { $0 + Int((148..<156).contains($1.offset) ? 32 : $1.element) }
      guard number(header[148..<156]) == checksum else { throw notTar }
      let type = header[156]
      let isExtension = "xgLK".utf8.contains(type)
      guard let size = (isExtension ? nil : paxSize) ?? number(header[124..<136]) else { throw notTar }
      guard size <= remaining else { throw ReleaseError("It holds more than \(limit) bytes.") }
      remaining -= size
      let start = offset + 512
      let padded = (size + 511) / 512 * 512
      guard size <= archive.endIndex - start else { throw ReleaseError("The archive is cut short.") }
      let data = archive[start..<start + size]
      offset = start + min(padded, archive.endIndex - start)
      switch type {
      case UInt8(ascii: "x"):
        let records = try pax(data)
        longName = records["path"] ?? longName
        if let value = records["size"] {
          guard let parsed = Int(value), parsed >= 0 else { throw notTar }
          paxSize = parsed
        }
      case UInt8(ascii: "L"): longName = text(data)
      case UInt8(ascii: "g"), UInt8(ascii: "K"): break
      default:
        var path = longName ?? text(header[0..<100])
        if longName == nil, header[257..<262].elementsEqual("ustar".utf8), header[263] == 0x30 {
          let prefix = text(header[345..<500])
          if !prefix.isEmpty { path = "\(prefix)/\(path)" }
        }
        longName = nil
        paxSize = nil
        let isFile = type == 0 || type == UInt8(ascii: "0") || type == UInt8(ascii: "7")
        // Old archives mark a directory only with the slash.
        let isDirectory = type == UInt8(ascii: "5") || isFile && path.hasSuffix("/")
        try each(Entry(path: path, kind: isDirectory ? .directory : isFile ? .file : .other, data: data))
      }
    }
  }

  private static func text<Bytes: Sequence>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
    String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
  }

  /// An octal field, or the base-256 one that GNU tar writes for large values.
  private static func number(_ field: ArraySlice<UInt8>) -> Int? {
    if let first = field.first, first & 0x80 != 0 {
      var value = Int(first & 0x7f)
      for byte in field.dropFirst() {
        guard value <= Int.max >> 8 else { return nil }
        value = value << 8 | Int(byte)
      }
      return value
    }
    let digits = text(field).trimmingCharacters(in: .whitespaces)
    guard let value = Int(digits, radix: 8), value >= 0 else { return nil }
    return value
  }

  /// The `<length> <key>=<value>\n` records of a PAX header.
  private static func pax(_ data: Data) throws -> [String: String] {
    var records: [String: String] = [:]
    var rest = data
    let damaged = ReleaseError("It has a damaged PAX header.")
    while !rest.isEmpty, rest.first != 0 {
      guard let space = rest.firstIndex(of: 32), let length = Int(String(decoding: rest[rest.startIndex..<space], as: UTF8.self)),
        length > space - rest.startIndex + 1, length <= rest.count
      else { throw damaged }
      let record = rest[(space + 1)..<(rest.startIndex + length - 1)]
      guard let equals = record.firstIndex(of: UInt8(ascii: "=")) else { throw damaged }
      records[String(decoding: record[record.startIndex..<equals], as: UTF8.self)] = String(
        decoding: record[(equals + 1)...], as: UTF8.self)
      rest = rest.dropFirst(length)
    }
    return records
  }
}
