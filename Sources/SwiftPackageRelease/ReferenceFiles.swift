import Foundation

/// The new text of a file that a reference matches.
private struct ReferenceEdit {
  let file: String
  let text: String
  let updated: String
}

// MARK: Files of References

extension ReleaseWorkflow {
  /// Checks that the references can be set to a version, without changing anything.
  func checkReferences(_ references: [Configuration.Reference], version: Version) throws {
    let edits = try references.flatMap { try referenceEdits(for: $0, version: version).edits }
    if configuration.tagUpdates == .none {
      try refuseChanges(edits.filter { $0.updated != $0.text }.map(\.file), by: "the references would change")
    }
  }

  /// Stops a release whose tag has to point at the source commit when something changes files.
  func refuseChanges(_ files: [String], by cause: String) throws {
    guard configuration.tagUpdates == .none, !files.isEmpty else { return }
    let names = Set(files).sorted().joined(separator: ", ")
    throw ReleaseError("\"tag-updates\" is \"none\", which releases the source commit as it is, but \(cause) \(names).")
  }

  /// Sets the references to a version, and adds their files to `changed` before writing them, so that a failure can put them back.
  /// One reference after the other, since several can change the same file.
  func setReferences(_ references: [Configuration.Reference], to version: Version, changed: inout [String]) throws {
    let others = changed
    var files = Set<String>()
    for reference in references {
      let (edits, skipped) = try referenceEdits(for: reference, version: version)
      files.formUnion(edits.map(\.file))
      changed = others + files.subtracting(others).sorted()
      for edit in edits { try write(edit.updated, to: edit.file) }
      guard let skipped else { continue }
      report("\(reference.file) sets \(version) in \(edits.map(\.file).joined(separator: ", ")).")
      if !skipped.isEmpty { report("\(reference.file) skips files that the pattern does not match: \(skipped.joined(separator: ", ")).") }
    }
  }

  /// Whether any file of the references does not have a version yet.
  func referencesChange(_ references: [Configuration.Reference], to version: Version) throws -> Bool {
    try references.flatMap { try referenceEdits(for: $0, version: version).edits }.contains { $0.updated != $0.text }
  }

  /// The files that a reference sets to a version, and those that its glob matches and its pattern does not. Without
  /// a glob, nothing is skipped, which is nil.
  private func referenceEdits(
    for reference: Configuration.Reference, version: Version
  ) throws -> (edits: [ReferenceEdit], skipped: [String]?) {
    guard let glob = try referenceGlob(reference.file) else {
      let text = try read(reference.file)
      let edit = ReferenceEdit(file: reference.file, text: text, updated: try References.updated(text, for: reference, version: version))
      // Also when the file has the version already, since the next one would change it after the release is public. A tag-only
      // release starts no next version, so there a workflow that has the version already is never pushed.
      let unchanged = configuration.branchUpdates == .none && edit.updated == edit.text
      guard try unchanged || firstWorkflow(in: [reference.file]) == nil else {
        throw ReleaseError(
          "The reference file \(reference.file) is a workflow, which the token of a workflow cannot push. Remove the reference.")
      }
      return ([edit], nil)
    }
    let expression = try References.expression(for: reference)
    var edits: [ReferenceEdit] = []
    var skipped: [String] = []
    for file in try git.trackedFiles() where glob.matches(file) {
      let type = try? ReleaseAssets.fileType(root.appendingPathComponent(file))
      // Git lists a submodule as one path, which is a directory.
      if type == .typeDirectory { continue }
      guard type == .typeRegular else {
        throw ReleaseError("The reference file \(file), which \(reference.file) matches, is not a regular file.")
      }
      guard let data = FileManager.default.contents(atPath: root.appendingPathComponent(file).path) else {
        throw ReleaseError("Cannot read \(file).")
      }
      let text = String(decoding: data, as: UTF8.self)
      // Decoding replaces bytes that are not UTF-8, and writing the text would change them.
      if Data(text.utf8) == data,
        let updated = try References.replacing(
          expression, in: text, for: Configuration.Reference(file: file, pattern: reference.pattern), version: version)
      {
        edits.append(ReferenceEdit(file: file, text: text, updated: updated))
      } else {
        skipped.append(file)
      }
    }
    guard !edits.isEmpty else {
      throw ReleaseError(
        skipped.isEmpty
          ? "The reference file \(reference.file) matches no file that Git tracks."
          : "The pattern for \(reference.file) does not match in any file: \(reference.pattern)")
    }
    let pushed = configuration.branchUpdates == .none ? edits.filter { $0.updated != $0.text } : edits
    if let workflow = try firstWorkflow(in: pushed.map(\.file)) {
      throw ReleaseError(
        "The reference file \(reference.file) sets a version in \(workflow), which the token of a workflow cannot push. Use a glob that does not match it."
      )
    }
    return (edits, skipped)
  }

  /// The glob of a reference, or nil when it names one file. A name with glob characters that exists, such as `[id].md`, is that file.
  private func referenceGlob(_ file: String) throws -> Glob? {
    guard Glob.isPattern(file), (try? ReleaseAssets.fileType(root.appendingPathComponent(file))) == nil else { return nil }
    let glob = try Glob(file)
    guard glob.isRelative else {
      throw ReleaseError(
        "The reference file \"\(file)\" must be relative to the package root, without .., backslashes, or empty segments.")
    }
    // In a longer segment, `**` would match like `*` and miss files without a message.
    guard !glob.hasPartialRecursion else {
      throw ReleaseError("The reference file \"\(file)\" has a ** that is not a whole segment.")
    }
    return glob
  }

  /// The first file that is in `.github/workflows` of the repository, of which the package can be a directory.
  /// Without regard to case, since `.GitHub` names the same directory on macOS.
  private func firstWorkflow(in files: [String]) throws -> String? {
    let prefix = try git.run(["rev-parse", "--show-prefix"])
    return files.first { file in
      var path: [Substring] = []
      for segment in (prefix + file).split(separator: "/") where segment != "." {
        if segment == ".." { _ = path.popLast() } else { path.append(segment) }
      }
      return path.prefix(2).map { $0.lowercased() } == [".github", "workflows"]
    }
  }
}
