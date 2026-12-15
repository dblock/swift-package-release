// swift-tools-version:6.0
import PackageDescription

let package = Package(
  name: "swift-package-release",
  platforms: [.macOS(.v13)],
  products: [
    .library(name: "SwiftPackageRelease", targets: ["SwiftPackageRelease"]),
    .executable(name: "spr", targets: ["spr"]),
  ],
  targets: [
    .target(name: "SwiftPackageRelease"),
    .executableTarget(name: "spr", dependencies: ["SwiftPackageRelease"]),
    .testTarget(name: "SwiftPackageReleaseTests", dependencies: ["SwiftPackageRelease", "spr"]),
  ]
)
