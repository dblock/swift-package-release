import Foundation

/// A semantic version: numeric major, minor, and patch parts, and optional prerelease identifiers, as in `1.2.0-rc.1`. Build
/// metadata is not supported.
public struct Version: Comparable, Hashable, CustomStringConvertible, Sendable {
  public let major: Int
  public let minor: Int
  public let patch: Int
  /// The dot-separated identifiers after the `-`, such as `["rc", "1"]`, or none for a final release.
  public let prerelease: [String]

  public init(major: Int, minor: Int, patch: Int, prerelease: [String] = []) {
    self.major = major
    self.minor = minor
    self.patch = patch
    self.prerelease = prerelease
  }

  /// Parses `1.2.3` or `1.2.3-rc.1`, following SemVer 2.0. Anything else, including a leading `v`, a missing part, build metadata,
  /// or an empty or invalid prerelease identifier, is rejected.
  public init?(_ string: String) {
    let core: Substring
    var prerelease: [String] = []
    if let dash = string.firstIndex(of: "-") {
      core = string[..<dash]
      let identifiers = string[string.index(after: dash)...].split(separator: ".", omittingEmptySubsequences: false)
      for identifier in identifiers {
        guard Self.isPrereleaseIdentifier(identifier) else { return nil }
        prerelease.append(String(identifier))
      }
    } else {
      core = string[...]
    }
    let parts = core.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3 else { return nil }
    var numbers: [Int] = []
    for part in parts {
      guard Self.isNumber(part), let number = Int(part) else { return nil }
      numbers.append(number)
    }
    self.init(major: numbers[0], minor: numbers[1], patch: numbers[2], prerelease: prerelease)
  }

  /// Whether this is a prerelease, such as `1.2.0-rc.1`.
  public var isPrerelease: Bool { !prerelease.isEmpty }

  /// The final release this version leads to, `1.2.0` for `1.2.0-rc.1`.
  public var final: Version { Version(major: major, minor: minor, patch: patch) }

  public var description: String {
    "\(major).\(minor).\(patch)" + (prerelease.isEmpty ? "" : "-" + prerelease.joined(separator: "."))
  }

  /// SemVer precedence: a prerelease comes before its final release, and identifiers compare one by one, numerically when both
  /// are numbers, numbers before other identifiers, and a shorter list first when one is a prefix of the other.
  public static func < (lhs: Version, rhs: Version) -> Bool {
    if (lhs.major, lhs.minor, lhs.patch) != (rhs.major, rhs.minor, rhs.patch) {
      return (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
    switch (lhs.isPrerelease, rhs.isPrerelease) {
    case (false, _): return false
    case (true, false): return true
    case (true, true): break
    }
    for (left, right) in zip(lhs.prerelease, rhs.prerelease) where left != right {
      switch (isNumber(Substring(left)), isNumber(Substring(right))) {
      // Numbers have no leading zeros, so a longer one is greater, whatever its size.
      case (true, true): return left.count != right.count ? left.count < right.count : left < right
      case (true, false): return true
      case (false, true): return false
      case (false, false): return left < right
      }
    }
    return lhs.prerelease.count < rhs.prerelease.count
  }

  /// A version bumped from this one, without prerelease identifiers. A release bumps the highest final release, not a prerelease.
  public func bumped(_ bump: Bump) -> Version {
    switch bump {
    case .major: return Version(major: major + 1, minor: 0, patch: 0)
    case .minor: return Version(major: major, minor: minor + 1, patch: 0)
    case .patch: return Version(major: major, minor: minor, patch: patch + 1)
    case .exact(let version): return version
    }
  }

  /// The version to work on after releasing this one: the next patch after a final release, and the next prerelease after a
  /// prerelease, which increments its last numeric identifier, or adds `.1` when the last one is not a number. `1.2.0-rc.1` leads
  /// to `1.2.0-rc.2`, and `1.2.0-beta` to `1.2.0-beta.1`.
  public var nextDevelopment: Version {
    guard let last = prerelease.last else { return bumped(.patch) }
    var identifiers = prerelease
    if Self.isNumber(Substring(last)), let number = Int(last) {
      identifiers[identifiers.count - 1] = String(number + 1)
    } else {
      identifiers.append("1")
    }
    return Version(major: major, minor: minor, patch: patch, prerelease: identifiers)
  }

  /// A number without a leading zero, as SemVer requires of version parts and numeric identifiers.
  private static func isNumber(_ text: Substring) -> Bool {
    !text.isEmpty && text.allSatisfy { $0.isASCII && $0.isNumber } && (text == "0" || !text.hasPrefix("0"))
  }

  /// ASCII letters, digits, and hyphens, and no leading zero in a number.
  private static func isPrereleaseIdentifier(_ text: Substring) -> Bool {
    guard !text.isEmpty, text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return false }
    return !text.allSatisfy(\.isNumber) || isNumber(text)
  }
}

/// How to choose the version of a release.
public enum Bump: Equatable, Sendable {
  case major
  case minor
  case patch
  case exact(Version)

  /// Parses `major`, `minor`, `patch`, or a version such as `1.2.3` or `1.2.3-rc.1`.
  public init?(argument: String) {
    switch argument {
    case "major": self = .major
    case "minor": self = .minor
    case "patch": self = .patch
    default:
      guard let version = Version(argument) else { return nil }
      self = .exact(version)
    }
  }
}
