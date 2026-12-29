import Foundation

/// A prerelease channel, such as `next`, whose builds are versioned `<next release>-<channel>.<n>`, as in `1.3.0-next.14`.
public enum PrereleaseChannel {
  /// Version arguments that cannot name a channel.
  public static let reserved: Set<String> = ["major", "minor", "patch"]

  /// Whether a channel name is lowercase ASCII letters, digits, and hyphens, and starts with a letter.
  public static func isValid(_ name: String) -> Bool {
    guard let first = name.first, first.isASCII, first.isLowercase else { return false }
    return name.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
  }

  /// The build number of a version of the channel, 14 for `1.3.0-next.14`, or nil when the version is not exactly
  /// `X.Y.Z-<channel>.<n>`.
  public static func build(of version: Version, channel: String) -> Int? {
    guard version.prerelease.count == 2, version.prerelease[0] == channel else { return nil }
    let number = version.prerelease[1]
    // Version has already refused leading zeros, so only digits are left to check.
    guard number.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
    return Int(number)
  }

  /// The version of build `number` of the channel for a release, `1.3.0-next.14` for `1.3.0`, `next`, and 14.
  public static func version(_ release: Version, channel: String, build number: Int) -> Version {
    Version(major: release.major, minor: release.minor, patch: release.patch, prerelease: [channel, String(number)])
  }
}

extension Configuration {
  /// The configured channel that an exact version is a build of, such as `next` for `1.3.0-next.14`, or nil for any other release.
  func channel(of bump: Bump?) -> String? {
    guard case .exact(let version)? = bump else { return nil }
    return channels.keys.first { PrereleaseChannel.build(of: version, channel: $0) != nil }
  }
}
