// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "swift-package-release-benchmarks",
  platforms: [.macOS(.v13)],
  dependencies: [
    .package(path: ".."),
    .package(url: "https://github.com/ordo-one/package-benchmark", from: "1.44.0"),
  ],
  targets: [
    .executableTarget(
      name: "Release",
      dependencies: [
        .product(name: "SwiftPackageRelease", package: "swift-package-release"),
        .product(name: "Benchmark", package: "package-benchmark"),
      ],
      path: "Benchmarks/Release",
      plugins: [.plugin(name: "BenchmarkPlugin", package: "package-benchmark")]
    )
  ]
)
