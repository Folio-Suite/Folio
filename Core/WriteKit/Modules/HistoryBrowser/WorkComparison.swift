// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import FolioKit

/// A display-only difference. Ranges use UTF-16 offsets in each original paragraph.
struct InlineComparison {
  private struct Token: Equatable {
    let string: String
    let emphasis: TextEmphasis
    let presentation: TextPresentation
  }

  let left: [NSRange]
  let right: [NSRange]

  init(_ earlier: TextParagraph, _ later: TextParagraph) {
    let first = Self.tokens(earlier)
    let second = Self.tokens(later)
    // Bound the quadratic worst case of CollectionDifference for long pastes.
    if first.count + second.count > 4_096 {
      let head = zip(first, second).prefix(while: ==).count
      let tail = zip(first.dropFirst(head).reversed(), second.dropFirst(head).reversed()).prefix(while: ==).count
      left = Self.ranges(first, changed: Set(head..<(first.count - tail)))
      right = Self.ranges(second, changed: Set(head..<(second.count - tail)))
      return
    }
    let difference = second.difference(from: first)
    var removed = Set<Int>()
    var added = Set<Int>()
    for change in difference {
      switch change {
      case .remove(let index, _, _): removed.insert(index)
      case .insert(let index, _, _): added.insert(index)
      }
    }
    left = Self.ranges(first, changed: removed)
    right = Self.ranges(second, changed: added)
  }

  private static func ranges(_ tokens: [Token], changed: Set<Int>) -> [NSRange] {
    var start = 0
    var ranges: [NSRange] = []
    for (index, token) in tokens.enumerated() {
      let length = token.string.utf16.count
      if changed.contains(index) {
        if let last = ranges.last, NSMaxRange(last) == start {
          ranges[ranges.count - 1].length += length
        } else { ranges.append(NSRange(location: start, length: length)) }
      }
      start += length
    }
    return ranges
  }

  private static func tokens(_ paragraph: TextParagraph) -> [Token] {
    var tokens: [Token] = []
    for run in paragraph.runs {
      let text = run.string
      func add(_ slice: Substring) {
        if !slice.isEmpty {
          tokens.append(Token(string: String(slice), emphasis: run.emphasis, presentation: run.presentation))
        }
      }
      var cursor = text.startIndex
      text.enumerateSubstrings(in: text.startIndex..<text.endIndex,
        options: [.byWords, .substringNotRequired]) { _, range, _, _ in
        add(text[cursor..<range.lowerBound])
        add(text[range])
        cursor = range.upperBound
      }
      add(text[cursor...])
    }
    return tokens
  }
}

@MainActor enum WorkComparison {
  static func render(_ state: WorkHistoryState, against other: WorkHistoryState,
                     trace: ParagraphTrace?, earlier: Bool) -> NSAttributedString {
    let result = NSMutableAttributedString()
    let units = Dictionary(uniqueKeysWithValues: other.manuscript.units.enumerated().map { ($1.identifier, $0) })
    let color: NSColor = earlier ? .systemOrange : .systemTeal
    for (position, unit) in state.manuscript.units.enumerated() {
      let index = units[unit.identifier]
      let counterpart = index.map { other.manuscript.units[$0] }
      let changed = counterpart?.title != unit.title || index != position
      result.append(NSAttributedString(string: "\(position + 1)   \(unit.title)\n\n",
        attributes: [.font: NSFont.boldSystemFont(ofSize: 16), .foregroundColor: changed ? color : NSColor.labelColor]))
      append(unit, counterpart: counterpart, trace: trace, earlier: earlier, to: result)
    }
    for resource in state.resources {
      let changed = !other.resources.contains(resource)
      result.append(caption("▧  \(resource.filename)  ·  \(resource.byteCount.formatted()) B",
        color: changed ? color : .secondaryLabelColor))
    }
    return result
  }

  private static func append(_ unit: TextUnit, counterpart: TextUnit?, trace: ParagraphTrace?,
                             earlier: Bool, to result: NSMutableAttributedString) {
    let color: NSColor = earlier ? .systemOrange : .systemTeal
    let others = counterpart?.paragraphs ?? []
    let indices = Dictionary(uniqueKeysWithValues: others.enumerated().map { ($1.identifier.rawValue, $0) })
    for (number, paragraph) in unit.paragraphs.enumerated() {
      let related = trace?.relatives(of: paragraph.identifier, earlier: earlier) ?? [paragraph.identifier.rawValue]
      let positions = related.compactMap { indices[$0] }.sorted()
      let match = indices[paragraph.identifier.rawValue]
      let opposite = match.map { others[$0] }
      let labels = labels(for: paragraph, other: opposite, number: number, positions: positions, earlier: earlier)
      let ranges: [NSRange]
      if let opposite, opposite != paragraph {
        let diff = earlier ? InlineComparison(paragraph, opposite) : InlineComparison(opposite, paragraph)
        ranges = earlier ? diff.left : diff.right
      } else {
        ranges = opposite == nil ? [NSRange(location: 0, length: paragraph.string.utf16.count)] : []
      }
      let details = paragraph != opposite ? attributes(paragraph) : []
      let heading = (["¶ \(number + 1)"] + labels + details).joined(separator: "  ·  ")
      result.append(caption(heading, color: labels.isEmpty ? .secondaryLabelColor : color))
      let body = NSMutableAttributedString()
      for run in paragraph.runs {
        body.append(NSAttributedString(string: run.string, attributes: editorAttributes(
          emphasis: run.emphasis, presentation: run.presentation, alignment: paragraph.alignment)))
      }
      for range in ranges where range.length > 0 {
        body.addAttribute(.backgroundColor, value: color.withAlphaComponent(0.24), range: range)
      }
      result.append(body)
      result.append(NSAttributedString(string: "\n\n"))
    }
  }

  private static func labels(for paragraph: TextParagraph, other: TextParagraph?, number: Int,
                             positions: [Int], earlier: Bool) -> [String] {
    if positions.count > 1 {
      let marker = earlier ? HistoryText.split : HistoryText.merge
      return [marker + " ↔ " + positions.map { "¶ \($0 + 1)" }.joined(separator: ", ")]
    }
    if let index = positions.first, index != number || other == nil {
      return ["↔ ¶ \(index + 1)"]
    }
    if other == nil { return [earlier ? HistoryText.removed : HistoryText.added] }
    return paragraph == other ? [] : [HistoryText.changed]
  }

  private static func caption(_ text: String, color: NSColor) -> NSAttributedString {
    NSAttributedString(string: text + "\n", attributes: [
      .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: color,
    ])
  }

  private static func attributes(_ paragraph: TextParagraph) -> [String] {
    var result = [HistoryText.alignment(paragraph.alignment)]
    for run in paragraph.runs {
      var labels: [String] = []
      if run.emphasis != .none { labels.append(HistoryText.emphasis(run.emphasis)) }
      if run.presentation.bold { labels.append(HistoryText.bold) }
      if run.presentation.italic { labels.append(HistoryText.italic) }
      if run.presentation.underline { labels.append(HistoryText.underline) }
      if run.presentation.strikethrough { labels.append(HistoryText.strike) }
      if !labels.isEmpty {
        result.append("“\(run.string.prefix(24))” " + labels.joined(separator: ", "))
      }
    }
    return result
  }
}
