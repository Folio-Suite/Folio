// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CryptoKit
import FolioKit
import Foundation

/// A reversible splice within a stable paragraph. Save only changed bytes and
/// run boundaries. A formatting-only edit stores no copy of the authored text.
struct ParagraphEdit: Codable, Sendable {
  let identifier: String
  private let runOffset: Int
  private let byteOffset: Int
  private let before: Fragment
  private let after: Fragment

  private struct Span: Codable, Sendable, Equatable {
    let length: Int
    let emphasis: UInt
    let bold: Bool
    let italic: Bool
    let underline: Bool
    let strikethrough: Bool

    init(_ run: TextRun) {
      length = run.string.utf8.count
      emphasis = run.emphasis.rawValue
      bold = run.presentation.bold
      italic = run.presentation.italic
      underline = run.presentation.underline
      strikethrough = run.presentation.strikethrough
    }

    func run(_ bytes: inout Data.SubSequence) throws -> TextRun {
      guard length >= 0, length <= bytes.count, let value = TextEmphasis(rawValue: emphasis),
        let text = String(data: bytes.prefix(length), encoding: .utf8),
        text.rangeOfCharacter(from: CharacterSet(charactersIn: "\r\n\u{2029}")) == nil else {
        throw WorkStore.malformed()
      }
      bytes = bytes.dropFirst(length)
      return TextRun(string: text, emphasis: value, presentation: TextPresentation(
        bold: bold, italic: italic, underline: underline, strikethrough: strikethrough))
    }
  }

  private struct Fragment: Codable, Sendable {
    let alignment: UInt
    let spans: [Span]
    let digest: Data
    let bytes: Data

    init(_ value: TextParagraph, runs: ArraySlice<TextRun>, data: Data, start: Int, tail: Int) {
      alignment = value.alignment.rawValue
      spans = runs.map(Span.init)
      digest = Data(SHA256.hash(data: data))
      bytes = data.subdata(in: start..<(data.count - tail))
    }
  }

  init(_ previous: TextParagraph, _ next: TextParagraph) {
    identifier = previous.identifier.rawValue
    let head = zip(previous.runs, next.runs).prefix(while: ==).count
    let first = previous.runs.dropFirst(head)
    let second = next.runs.dropFirst(head)
    let tail = zip(first.reversed(), second.reversed()).prefix(while: ==).count
    let old = first.dropLast(tail)
    let new = second.dropLast(tail)
    let left = Data(old.map(\.string).joined().utf8)
    let right = Data(new.map(\.string).joined().utf8)
    let prefix = left == right ? left.count : zip(left, right).prefix(while: ==).count
    let suffix = zip(left.dropFirst(prefix).reversed(), right.dropFirst(prefix).reversed()).prefix(while: ==).count
    runOffset = head
    byteOffset = prefix
    before = Fragment(previous, runs: old, data: left, start: prefix, tail: suffix)
    after = Fragment(next, runs: new, data: right, start: prefix, tail: suffix)
  }

  private init(reversing edit: Self) {
    identifier = edit.identifier
    runOffset = edit.runOffset
    byteOffset = edit.byteOffset
    before = edit.after
    after = edit.before
  }

  var inverse: Self { Self(reversing: self) }

  func applying(to paragraph: TextParagraph) throws -> TextParagraph {
    var runs = paragraph.runs
    guard identifier == paragraph.identifier.rawValue, paragraph.alignment.rawValue == before.alignment,
      let alignment = ParagraphAlignment(rawValue: after.alignment),
      runOffset >= 0, runOffset <= runs.count - before.spans.count else { throw WorkStore.malformed() }
    let range = runOffset..<(runOffset + before.spans.count)
    var data = Data(runs[range].map(\.string).joined().utf8)
    guard runs[range].map(Span.init) == before.spans, Data(SHA256.hash(data: data)) == before.digest,
      byteOffset >= 0, byteOffset <= data.count - before.bytes.count else { throw WorkStore.malformed() }
    let bytes = byteOffset..<(byteOffset + before.bytes.count)
    guard data[bytes] == before.bytes else { throw WorkStore.malformed() }
    data.replaceSubrange(bytes, with: after.bytes)
    guard Data(SHA256.hash(data: data)) == after.digest else { throw WorkStore.malformed() }
    var remaining = data[...]
    let replacement = try after.spans.map { try $0.run(&remaining) }
    guard remaining.isEmpty else { throw WorkStore.malformed() }
    runs.replaceSubrange(range, with: replacement)
    return TextParagraph(identifier: paragraph.identifier, runs: runs, alignment: alignment)
  }
}
