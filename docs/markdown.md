# Updating Markdown Sections

`MarkdownSection`, in the `SwiftPackageRelease` library, edits one section of a Markdown file without rewriting the rest. A `spr` release sets versions with [references](configuration.md#references); use this type for other text, from a Swift script or executable of your own.

```swift
import Foundation
import SwiftPackageRelease

let section = try MarkdownSection("## Release Status")
try section.edit(URL(fileURLWithPath: "README.md")) {
  try section.replacingBody(in: $0, with: "The current release is 1.3.0.")
}
```

## Selecting a Section

- The heading is a complete ATX heading line, from `#` to `######`, that starts its line.
- Exactly one heading must match, ignoring lines in code blocks, block quotes, list items and HTML blocks, including comments. A missing or repeated heading throws.
- The section runs to the next heading of the same or a higher level, including its subsections. A setext heading ends a section too.

## Editing

| Method | Result |
| ------ | ------ |
| `body(in:)` | The body of the section. |
| `replacingBody(in:with:)` | The document with another body, separated from the headings around it by blank lines. |
| `replacingFirst(_:with:in:)` | The first occurrence of a text in the body replaced. |
| `replacingAll(_:with:in:)` | Every occurrence of a text in the body replaced. |
| `replacingMatches(of:with:in:)` | Every match of a regular expression replaced, where `$1` stands for the first group. |

The methods return the new document and write nothing. `edit(_:_:)` rewrites a file with the result, follows a symbolic link, and leaves the file alone when the edit throws or changes nothing. A file that is not UTF-8 throws. The heading and the other sections never change, and line endings stay LF or CRLF; a file that mixes them throws. An edit that would add a heading that ends the section, change the headings around it, or leave a code block or a comment open, throws. So does a document that already leaves one open. The parser reads headings, code blocks and HTML blocks, and is not a full CommonMark parser.
