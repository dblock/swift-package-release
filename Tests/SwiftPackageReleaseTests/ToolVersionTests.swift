import Testing

@testable import SwiftPackageRelease

@Test func toolVersionIsSemanticVersion() {
  let parts = toolVersion.split(separator: ".")
  #expect(parts.count == 3)
  #expect(parts.allSatisfy { Int($0) != nil })
}
