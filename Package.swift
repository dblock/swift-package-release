// swift-tools-version:6.0
import PackageDescription

let package = Package(
  name: "swift-package-release",
  platforms: [.macOS(.v13)],
  products: [
    .library(name: "SwiftPackageRelease", targets: ["SwiftPackageRelease"]),
    .library(name: "SwiftPackageReleaseTesting", targets: ["SwiftPackageReleaseTesting"]),
    .executable(name: "spr", targets: ["spr"]),
  ],
  targets: [
    .target(name: "SwiftPackageRelease"),
    .target(name: "SwiftPackageReleaseTesting", dependencies: ["SwiftPackageRelease"]),
    .executableTarget(name: "spr", dependencies: ["SwiftPackageRelease"]),
    .testTarget(name: "SwiftPackageReleaseTests", dependencies: ["SwiftPackageRelease", "SwiftPackageReleaseTesting", "spr"]),
  ]
)
