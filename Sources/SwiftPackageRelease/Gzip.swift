import Foundation

/// A small gzip writer. `spr` compresses image layers itself, because the `gzip` of each platform writes different bytes, and a
/// layer's digest must be the same wherever an image is published again. Changing these bytes changes the digests of published images.
enum Gzip {
  private static let lengthBases = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
  ]
  private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
  private static let distanceBases = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289,
    16385, 24577,
  ]
  private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
  private static let windowSize = 32768
  private static let chainLimit = 32

  private static let crcTable: [UInt32] = (0..<256).map { index in
    var crc = UInt32(index)
    for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
    return crc
  }

  /// Whether the bytes start as a gzip stream does.
  static func isCompressed(_ data: Data) -> Bool { data.starts(with: [0x1f, 0x8b]) }

  /// The bytes as one gzip stream without a name and with a modification time of zero.
  static func compress(_ data: Data) -> Data {
    data.withUnsafeBytes { raw in
      let input = raw.bindMemory(to: UInt8.self)
      let header: [UInt8] = [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff]
      var body = deflate(input)
      // Data that does not compress is stored as it is, in blocks of at most 65535 bytes.
      if body.count > input.count + 5 * (input.count / 65535 + 1) { body = store(input) }
      var output = Data(header)
      output.append(contentsOf: body)
      var crc: UInt32 = 0xFFFF_FFFF
      for byte in input { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8) }
      for value in [~crc, UInt32(truncatingIfNeeded: input.count)] {
        for shift in [0, 8, 16, 24] { output.append(UInt8(truncatingIfNeeded: value >> UInt32(shift))) }
      }
      return output
    }
  }

  private struct BitWriter {
    var bytes: [UInt8] = []
    private var buffer: UInt32 = 0
    private var count = 0

    mutating func write(_ value: Int, _ width: Int) {
      buffer |= UInt32(value) << UInt32(count)
      count += width
      while count >= 8 {
        bytes.append(UInt8(truncatingIfNeeded: buffer))
        buffer >>= 8
        count -= 8
      }
    }

    /// Huffman codes are written from their most significant bit.
    mutating func code(_ value: Int, _ width: Int) {
      var reversed = 0
      for bit in 0..<width { reversed |= (value >> bit & 1) << (width - 1 - bit) }
      write(reversed, width)
    }

    /// A literal or length symbol with the fixed Huffman codes.
    mutating func symbol(_ value: Int) {
      switch value {
      case 0..<144: code(0x30 + value, 8)
      case 144..<256: code(0x190 + value - 144, 9)
      case 256..<280: code(value - 256, 7)
      default: code(0xC0 + value - 280, 8)
      }
    }

    mutating func finish() {
      if count > 0 { write(0, 8 - count) }
    }
  }

  /// One final block with the fixed Huffman codes, with matches found through chains of three-byte hashes.
  private static func deflate(_ input: UnsafeBufferPointer<UInt8>) -> [UInt8] {
    var writer = BitWriter()
    writer.write(1, 1)
    writer.write(1, 2)
    var head = [Int](repeating: -1, count: windowSize)
    var previous = [Int](repeating: -1, count: windowSize)
    func insert(_ position: Int) {
      guard position + 2 < input.count else { return }
      let key = (Int(input[position]) << 10 ^ Int(input[position + 1]) << 5 ^ Int(input[position + 2])) & (windowSize - 1)
      previous[position % windowSize] = head[key]
      head[key] = position
    }
    var position = 0
    while position < input.count {
      var length = 0
      var distance = 0
      if position + 2 < input.count {
        let key = (Int(input[position]) << 10 ^ Int(input[position + 1]) << 5 ^ Int(input[position + 2])) & (windowSize - 1)
        var candidate = head[key]
        var tries = chainLimit
        let limit = min(258, input.count - position)
        while candidate >= 0, position - candidate <= windowSize, tries > 0 {
          var matched = 0
          while matched < limit, input[candidate + matched] == input[position + matched] { matched += 1 }
          if matched > length {
            length = matched
            distance = position - candidate
            if matched == limit { break }
          }
          let next = previous[candidate % windowSize]
          guard next < candidate else { break }
          candidate = next
          tries -= 1
        }
      }
      if length >= 3 {
        var index = lengthBases.count - 1
        while lengthBases[index] > length { index -= 1 }
        writer.symbol(257 + index)
        writer.write(length - lengthBases[index], lengthExtra[index])
        var code = distanceBases.count - 1
        while distanceBases[code] > distance { code -= 1 }
        writer.code(code, 5)
        writer.write(distance - distanceBases[code], distanceExtra[code])
        for offset in 0..<length { insert(position + offset) }
        position += length
      } else {
        writer.symbol(Int(input[position]))
        insert(position)
        position += 1
      }
    }
    writer.symbol(256)
    writer.finish()
    return writer.bytes
  }

  private static func store(_ input: UnsafeBufferPointer<UInt8>) -> [UInt8] {
    var output: [UInt8] = []
    var start = 0
    repeat {
      let size = min(65535, input.count - start)
      output.append(start + size == input.count ? 1 : 0)
      for value in [size, ~size] {
        output.append(UInt8(truncatingIfNeeded: value))
        output.append(UInt8(truncatingIfNeeded: value >> 8))
      }
      output.append(contentsOf: UnsafeBufferPointer(rebasing: input[start..<start + size]))
      start += size
    } while start < input.count
    return output
  }
}
