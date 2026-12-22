import Foundation
import Testing

@testable import SwiftPackageRelease

@Suite struct CleanCheckoutTests {
  @Test func listsTheChanges() {
    let message = CleanCheckout.message(
      "The checkout has uncommitted changes",
      changes: [CheckoutChange(status: " M", path: "CHANGELOG.md"), CheckoutChange(status: "??", path: "notes.txt")])
    #expect(message == "The checkout has uncommitted changes (2 paths):\n   M CHANGELOG.md\n  ?? notes.txt")
  }

  @Test func namesTheIgnoreLinesForSwiftPackageManagerOutput() {
    let message = CleanCheckout.message(
      "The validation commands changed the checkout",
      changes: [
        CheckoutChange(status: "??", path: ".build/"), CheckoutChange(status: "??", path: "Benchmarks/.swiftpm/"),
        CheckoutChange(status: "??", path: "Package.resolved"), CheckoutChange(status: " M", path: "README.md"),
      ])
    #expect(
      message == """
        The validation commands changed the checkout (4 paths):
          ?? .build/
          ?? Benchmarks/.swiftpm/
          ?? Package.resolved
           M README.md
        Swift Package Manager wrote these into the checkout; add them to .gitignore (or commit Package.resolved):
          /.build/
          /Benchmarks/.swiftpm/
          /Package.resolved
        """)
  }

  @Test(arguments: [
    CheckoutChange(status: " M", path: "Package.resolved"),
    CheckoutChange(status: "??", path: "build/"),
    CheckoutChange(status: "??", path: ".build"),
    CheckoutChange(status: "??", path: "Package.resolved/"),
    CheckoutChange(status: "??", path: "My.build/"),
  ])
  func ignoresOtherChanges(_ change: CheckoutChange) {
    #expect(CleanCheckout.ignores(for: [change]).isEmpty)
    #expect(!CleanCheckout.message("Changed", changes: [change]).contains(".gitignore"))
  }

  @Test func omitsTheLockfileHintWithoutALockfile() {
    let message = CleanCheckout.message("Changed", changes: [CheckoutChange(status: "??", path: ".build/")])
    #expect(message.hasSuffix("add them to .gitignore:\n  /.build/"))
  }

  @Test func shortensALongList() {
    let changes = (1...25).map { CheckoutChange(status: "??", path: "file\($0).txt") }
    let lines = CleanCheckout.message("Changed", changes: changes).components(separatedBy: "\n")
    #expect(lines.first == "Changed (25 paths):")
    #expect(lines.count == 22)
    #expect(lines.last == "  ... 5 more")
  }
}
