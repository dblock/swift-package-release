import Foundation

/// Finds the users and passwords of the URLs in a text, also in the qualifiers of a package URL, where a URL can be percent-encoded
/// as a whole or in part. It reads bytes instead of using regular expressions, which find nothing in a text that is too long for them.
struct URLCredentials {
  /// The text without users and passwords.
  let clean: String
  /// Whether a password can be longer than what is removed, because it can have a character that ends it in a valid URL.
  let isAmbiguous: Bool

  /// A text that is only a URL has no spaces, so one in it can be in the password.
  init(_ text: String, isURL: Bool = false) {
    let bytes = Array(text.utf8)
    let scan = Scan(bytes, isPackage: text.prefix(4).lowercased().hasPrefix("pkg:"), isURL: isURL)
    var removed = Array(repeating: false, count: bytes.count)
    var isAmbiguous = false
    for scheme in scan.characters.indices where scan.hasScheme(at: scheme) {
      let (users, canContinue) = scan.credentials(after: scheme)
      for index in users { removed[index] = true }
      isAmbiguous = isAmbiguous || canContinue
    }
    self.isAmbiguous = isAmbiguous
    clean = removed.contains(true) ? String(decoding: zip(bytes, removed).filter { !$1 }.map(\.0), as: UTF8.self) : text
  }

  private struct Scan {
    /// The bytes, with the characters that separate the parts of a URL decoded, and where each starts in the text.
    private(set) var characters: [UInt8] = []
    private var starts: [Int] = []
    /// For each place, the next one with a space, a qualifier, an `@`, and an `@` that can end a password. The end is the last place.
    private var spaces: [Int]
    private var qualifiers: [Int]
    private var ats: [Int]
    private var passwordEnds: [Int]

    init(_ bytes: [UInt8], isPackage: Bool, isURL: Bool) {
      let codes: [[UInt8]: Character] = [
        Array("3a".utf8): ":", Array("2f".utf8): "/", Array("3f".utf8): "?", Array("23".utf8): "#", Array("40".utf8): "@",
      ]
      var index = 0
      while index < bytes.count {
        starts.append(index)
        if bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.count,
          let character = codes[bytes[index + 1...index + 2].map { $0 | 0x20 }]?.asciiValue
        {
          characters.append(character)
          index += 3
        } else {
          characters.append(bytes[index])
          index += 1
        }
      }
      starts.append(bytes.count)
      let count = characters.count
      spaces = Array(repeating: count, count: count + 1)
      (qualifiers, ats, passwordEnds) = (spaces, spaces, spaces)
      for place in characters.indices.reversed() {
        let character = characters[place]
        spaces[place] = !isURL && Self.isSpace(character) ? place : spaces[place + 1]
        qualifiers[place] = isPackage && isQualifier(at: place) ? place : qualifiers[place + 1]
        ats[place] = character == UInt8(ascii: "@") ? place : ats[place + 1]
        passwordEnds[place] = character == UInt8(ascii: "@") && canEndPassword(at: place) ? place : passwordEnds[place + 1]
      }
    }

    private static func isSpace(_ character: UInt8) -> Bool { character == 0x20 || (0x09...0x0D).contains(character) }

    private func has(_ text: StaticString, at place: Int) -> Bool {
      place >= 0 && place + text.utf8CodeUnitCount <= characters.count
        && (0..<text.utf8CodeUnitCount).allSatisfy { characters[place + $0] == text.utf8Start[$0] }
    }

    private func isRaw(_ place: Int) -> Bool { starts[place + 1] - starts[place] == 1 }

    /// The next qualifier of a package URL, such as `&arch=`.
    private func isQualifier(at place: Int) -> Bool {
      guard has("&", at: place) else { return false }
      let name = characters[(place + 1)...].prefix {
        switch $0 | 0x20 {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"): return true
        default: return $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-")
        }
      }
      guard let first = name.first, (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(first | 0x20) else { return false }
      return has("=", at: name.endIndex)
    }

    /// Whether what follows the `@` can be a host. In a path, an `@` starts the scope of a package, or a version. The name of a
    /// branch can be a host too, but not a digest, a commit or a version, also
    /// one that Go makes from a commit.
    private func canEndPassword(at place: Int) -> Bool {
      guard !has("/", at: place - 1) else { return false }
      let ends = Array("/?#<>\"".utf8)
      let next = characters[(place + 1)...].prefix(200).prefix { !ends.contains($0) && !Self.isSpace($0) }
      guard next.count < 200 else { return true }
      return String(decoding: next, as: UTF8.self).range(
        of:
          #"(?i)^(?:(?:sha\d+:)?[0-9a-f]{40,}|v?\d+\.\d+\.\d+(?:-[0-9a-z-]+(?:\.\d+)*(?:\.\d{14}-[0-9a-f]{12})?)?(?:(?:\+|%2B)[0-9a-z.+-]*)?)(?:&.*)?$"#,
        options: .regularExpression) == nil
    }

    func hasScheme(at place: Int) -> Bool { has("://", at: place) }

    /// The bytes with the user and the password of the URL whose scheme ends here, and whether the password can go on after them.
    func credentials(after scheme: Int) -> (users: Range<Int>, canContinue: Bool) {
      var start = scheme + 3
      // Many tools ignore more slashes, but a file has no host.
      let hasHost = !has("file", at: scheme - 4)
      let isEncoded = !(scheme..<scheme + 3).allSatisfy(isRaw)
      if hasHost { while has("/", at: start), isEncoded || isRaw(start) { start += 1 } }
      let first = start
      var hasPassword = false
      // In a URL that is not encoded, only the characters themselves end the user, and in an encoded one the codes do too.
      if !isEncoded { skipUser(from: &start, &hasPassword, isRaw: true) }
      var end = start
      // An encoded slash can start the user, so it goes only when a user follows.
      if hasHost, start == first { while has("/", at: start) { start += 1 } }
      let host = start
      if !isEncoded, start > first { skipUser(from: &start, &hasPassword, isRaw: true) }
      skipUser(from: &start, &hasPassword, isRaw: false)
      if start > host { end = start }
      let users = starts[first]..<starts[end]

      end = hostEnd(start, isRaw: false)
      var colon = start
      if has("[", at: start), let bracket = characters[start..<end].firstIndex(of: UInt8(ascii: "]")) {
        colon = bracket + 1
        // An IPv6 address.
        let isAddress = String(decoding: characters[start + 1..<bracket], as: UTF8.self).allSatisfy { $0.isHexDigit || ":.%".contains($0) }
        if !isAddress { colon = start }
      }
      colon = characters[colon..<end].firstIndex(of: UInt8(ascii: ":")) ?? end
      if colon < end {
        let port = characters[(colon + 1)..<end]
        let isPort = (1...5).contains(port.count) && port.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
        // Without a port there, it is a user and the start of a password, which any later @ can end.
        if !isPort { return (users, ats[end] < spaces[end]) }
      }
      return (users, (colon < end || hasPassword) && passwordEnds[end] < min(spaces[end], qualifiers[end]))
    }

    private func hostEnd(_ start: Int, isRaw onlyRaw: Bool) -> Int {
      var end = start
      while end < min(spaces[start], qualifiers[start]) {
        if has("/", at: end) || has("?", at: end) || has("#", at: end), !onlyRaw || isRaw(end) { break }
        end += 1
      }
      return end
    }

    private func skipUser(from start: inout Int, _ hasPassword: inout Bool, isRaw onlyRaw: Bool) {
      let host = characters[start..<hostEnd(start, isRaw: onlyRaw)]
      guard let at = host.indices.last(where: { has("@", at: $0) && (!onlyRaw || isRaw($0)) }) else { return }
      if host[..<at].contains(UInt8(ascii: ":")) { hasPassword = true }
      start = at + 1
    }
  }
}
