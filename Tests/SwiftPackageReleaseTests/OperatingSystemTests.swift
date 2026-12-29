import Foundation
import Testing

@testable import SwiftPackageRelease

struct OperatingSystemTests {
  private typealias Entry = (name: String, type: String, data: Data)

  private static let alpine = "NAME=\"Alpine Linux\"\nID=alpine\nVERSION_ID=3.25.1\n"
  private static let debian = "ID=debian\nVERSION_ID=\"13\"\n"
  private static let musl = "C:Q1abc=\nP:musl\nV:1.2.6-r2\nA:x86_64\nL:MIT\no:musl\nF:lib\nR:ld-musl-x86_64.so.1\n\n"
  private static let ssl = "P:libssl3\nV:3.5.4-r0\nA:x86_64\nL:Apache-2.0\no:openssl\n\n"

  private func file(_ path: String, _ contents: String) -> Entry { (path, "0", Data(contents.utf8)) }
  private func link(_ path: String) -> Entry { (path, "2", Data()) }
  private func directory(_ path: String) -> Entry { (path, "5", Data()) }

  /// The operating system of an image with these layers, read from an image file.
  private func system(_ layers: [[Entry]]) throws -> OperatingSystem? {
    let archive = FileManager.default.temporaryDirectory.appendingPathComponent("spr-system-test-\(UUID().uuidString).tar")
    try ImageArchive.saved(layers: layers.map { ImageArchive.tar($0) }).write(to: archive)
    defer { try? FileManager.default.removeItem(at: archive) }
    return try ContainerArchiveReader(runner: ProcessRunner()).readWithOperatingSystem(archive).1
  }

  private func names(_ layers: [Entry]...) throws -> [String]? { try system(layers)?.packages.map(\.name) }

  private func refuses(_ layers: [[Entry]], _ reason: String) {
    let message = thrownError { _ = try system(layers) }?.message
    #expect(
      message
        == "Its operating system packages cannot be listed, because \(reason). Set sbom to the path of an SBOM that the project builds.")
  }

  @Test func findsNoneInAnImageFromScratch() throws {
    #expect(try system([[file("widget", "program")]]) == nil)
    #expect(try system([]) == nil)
  }

  @Test func readsAlpinePackagesWithTheirSourceAndLicense() throws {
    let system = try system([
      [
        link("etc/os-release"), file("usr/lib/os-release", Self.alpine), file("lib/apk/db/installed", Self.musl + Self.ssl),
      ]
    ])
    func package(_ name: String, _ version: String, _ source: String?, _ license: String) -> OperatingSystem.Package {
      OperatingSystem.Package(kind: .apk, name: name, version: version, architecture: "x86_64", source: source, license: license)
    }
    #expect(
      system
        == OperatingSystem(
          id: "alpine", version: "3.25.1",
          packages: [package("musl", "1.2.6-r2", nil, "MIT"), package("libssl3", "3.5.4-r0", "openssl", "Apache-2.0")]))
  }

  @Test func readsWolfiWithItsDatabaseBelowUsrAndNoVersion() throws {
    let system = try system([
      [file("etc/os-release", "ID=wolfi\r\n"), link("lib"), file("./usr/lib/apk/db/installed", Self.musl)]
    ])
    #expect(system?.id == "wolfi")
    #expect(system?.version == nil)
    #expect(system?.packages.map(\.name) == ["musl"])
  }

  @Test func prefersTheReleaseFileInEtc() throws {
    let system = try system([
      [file("usr/lib/os-release", Self.alpine), link("etc/os-release"), file("lib/apk/db/installed", Self.musl)],
      [file("etc/os-release", "ID=derived\nVERSION_ID=\"\"\n")],
    ])
    #expect(system?.id == "derived")
    #expect(system?.version == nil)
  }

  @Test func leavesOutRemovedDebianPackages() throws {
    let status = """
      Package: libc6
      Status: install ok installed
      Architecture: amd64
      Source: glibc (2.41-12)
      Version: 2.41-12+deb13u1
      Description: GNU C Library
       Version: not a field

      Package: gone
      Status: deinstall ok config-files
      Architecture: amd64
      Version: 1

      Package: held
      Status: hold ok installed
      Architecture: all
      Source: other
      Version: 1:2.0
      """
    let system = try system([[file("usr/lib/os-release", Self.debian), file("var/lib/dpkg/status", status)]])
    func package(_ name: String, _ version: String, _ architecture: String, _ source: String) -> OperatingSystem.Package {
      OperatingSystem.Package(kind: .deb, name: name, version: version, architecture: architecture, source: source, license: nil)
    }
    #expect(system?.version == "13")
    #expect(
      system?.packages == [package("libc6", "2.41-12+deb13u1", "amd64", "glibc@2.41-12"), package("held", "1:2.0", "all", "other")])
  }

  @Test func readsTheFileOfEachDistrolessPackage() throws {
    let base = [
      file("usr/lib/os-release", Self.debian),
      file("var/lib/dpkg/status.d/base-files", "Package: base-files\nVersion: 13\nArchitecture: amd64\n"),
      file("var/lib/dpkg/status.d/base-files.md5sums", "0  etc/passwd\n"),
    ]
    let zone = file("var/lib/dpkg/status.d/tzdata", "Package: tzdata\nVersion: 2026c-0\nArchitecture: all\n")
    #expect(try names(base, [zone]) == ["base-files", "tzdata"])
  }

  @Test func appliesLaterLayers() throws {
    let base = [file("usr/lib/os-release", Self.alpine), file("lib/apk/db/installed", Self.musl)]
    #expect(
      try names(base, [directory("lib/apk/db/"), file("lib/apk/db/installed", Self.musl + Self.ssl)]) == ["musl", "libssl3"])
    // An opaque directory hides earlier layers, and keeps the files of its own layer before and after it.
    #expect(try names(base, [file("lib/apk/db/installed", Self.ssl), file("lib/apk/.wh..wh..opq", "")]) == ["libssl3"])
    // A link that replaces a directory hides the files in it.
    #expect(try names(base, [link("lib"), file("usr/lib/apk/db/installed", Self.ssl)]) == ["libssl3"])
    for removed in ["lib/apk/db/.wh.installed", ".wh.lib", "lib/.wh..wh..opq"] {
      refuses([base, [file(removed, "")]], "it is based on alpine and has no apk or dpkg packages")
    }
    // Everything of the base can go.
    #expect(try system([base, [file(".wh..wh..opq", "")]]) == nil)
  }

  /// The operating system of these layers, with limits of 1 MiB for a file and 2 MiB for all of them.
  private func limited(_ layers: [Entry]...) throws -> OperatingSystem? {
    var reader = OperatingSystemReader()
    reader.fileLimit = 1 << 20
    reader.totalLimit = 2 << 20
    for layer in layers { try reader.add(ImageArchive.tar(layer), limit: ContainerImage.limit) }
    return try reader.operatingSystem(os: "linux")
  }

  private func refusal(_ reason: String) -> String {
    "Its operating system packages cannot be listed, because \(reason). Set sbom to the path of an SBOM that the project builds."
  }

  /// A dpkg file of one package, with this many bytes.
  private func package(_ name: String, size: Int) -> Entry {
    let fields = "Package: \(name)\nVersion: 1\nArchitecture: all\nDescription: "
    return file("var/lib/dpkg/status.d/\(name)", fields + String(repeating: "x", count: size - fields.utf8.count))
  }

  @Test func refusesAFileThatIsTooLarge() throws {
    #expect(OperatingSystemReader().fileLimit == 64 * 1024 * 1024)
    let release = file("usr/lib/os-release", Self.debian)
    let large = package("large", size: (1 << 20) + 1)
    #expect(try limited([release, package("full", size: 1 << 20)])?.packages.map(\.name) == ["full"])
    let message = refusal("var/lib/dpkg/status.d/large is larger than 1 MiB")
    #expect(thrownError { _ = try limited([release, large]) }?.message == message)
    #expect(thrownError { _ = try limited([release, large], [package("small", size: 100)]) }?.message == message)
    // A later layer can replace or remove it.
    #expect(try limited([release, large], [package("large", size: 100)])?.packages.map(\.name) == ["large"])
    let removed = file("var/lib/dpkg/status.d/.wh.large", "")
    #expect(try limited([release, large], [removed, package("small", size: 100)])?.packages.map(\.name) == ["small"])
    // Other files of any size do not matter.
    #expect(
      try limited([release, package("small", size: 100), file("widget", String(repeating: "x", count: 3 << 20))])?.packages.count == 1)
    let etc = file("etc/os-release", Self.debian + String(repeating: "\n", count: 1 << 20))
    #expect(
      thrownError { _ = try limited([release, etc, package("small", size: 100)]) }?.message
        == refusal("etc/os-release is larger than 1 MiB"))
  }

  @Test func refusesFilesThatAreTooLargeTogether() throws {
    #expect(OperatingSystemReader().totalLimit == 256 * 1024 * 1024)
    let release = file("usr/lib/os-release", Self.debian)
    let (one, two, three) = (package("a", size: 1 << 20), package("b", size: 1000 << 10), package("c", size: 100 << 10))
    #expect(try limited([release, one], [two])?.packages.count == 2)
    let message = refusal("var/lib/dpkg/status.d/c and the other system files are larger than 2 MiB together")
    #expect(thrownError { _ = try limited([release, one, two, three]) }?.message == message)
    #expect(thrownError { _ = try limited([release, one], [two], [three]) }?.message == message)
    // A file that was replaced or removed before does not count, and one that is removed later does.
    #expect(try limited([release, one], [two], [one], [two])?.packages.count == 2)
    #expect(try limited([release, one, two, one, two])?.packages.count == 2)
    #expect(try limited([release, one], [two], [file("var/lib/dpkg/status.d/.wh.a", ""), three])?.packages.count == 2)
    #expect(thrownError { _ = try limited([release, one, two, three], [file("var/lib/dpkg/status.d/.wh.a", "")]) }?.message == message)
  }

  @Test func refusesTheDatabasesOfOtherSystems() throws {
    let base = [file("usr/lib/os-release", Self.alpine), file("lib/apk/db/installed", Self.musl)]
    for database in ["var/lib/rpm/Packages", "usr/lib/sysimage/rpm/rpmdb.sqlite", "var/lib/pacman/local/zlib-1.3-1/desc"] {
      let reason = "spr cannot read \(database)"
      // CentOS 6 has no os-release file.
      refuses([[file(database, "packages")]], reason)
      refuses([base + [file(database, "packages")]], reason)
      refuses([[link(database)]], reason)
      #expect(try system([[file(database, "")]]) == nil)
      // A later layer can remove or empty it.
      let path = database as NSString
      for later in ["\(path.deletingLastPathComponent)/.wh.\(path.lastPathComponent)", database] {
        #expect(try names(base + [file(database, "packages")], [file(later, "")]) == ["musl"])
      }
    }
  }

  @Test func refusesWhatItCannotRead() throws {
    let release = file("usr/lib/os-release", Self.alpine)
    refuses([[file("etc/os-release", "ID=\"fedora\"\n")]], "it is based on fedora and has no apk or dpkg packages")
    refuses([[file("lib/apk/db/installed", Self.musl)]], "it has no readable os-release file")
    refuses([[link("etc/os-release")]], "it has no readable os-release file")
    refuses([[file("etc/os-release", "NAME=x\n")]], "its os-release file has no ID")
    refuses([[release, link("lib/apk/db/installed")]], "lib/apk/db/installed is not a regular file")
    refuses([[release, file("lib/apk/db/installed", "P:musl\nA:x86_64\n")]], "lib/apk/db/installed has a package without the field V")
    #expect(
      thrownError { _ = try OperatingSystemReader().operatingSystem(os: "windows") }?.message.contains("it is a windows image") == true)
    var reader = OperatingSystemReader()
    #expect(thrownError { try reader.add(Data("not a tar".utf8), limit: 1024) }?.message == "It is not a tar archive.")
  }
}
