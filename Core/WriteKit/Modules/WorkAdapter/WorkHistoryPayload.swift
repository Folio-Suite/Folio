// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import FolioKit
import Foundation

/// Versioned host data. UndoKit never interprets this representation.
struct WorkHistoryPayloadRun: Codable, Sendable {
  let string: String
  let emphasis: UInt
  let bold: Bool
  let italic: Bool
  let underline: Bool
  let strikethrough: Bool
}

struct WorkHistoryPayloadParagraph: Codable, Sendable {
  let identifier: String
  let alignment: UInt
  let runs: [WorkHistoryPayloadRun]
}

struct WorkHistoryPayloadUnit: Codable, Sendable {
  let identifier: String
  let title: String
  let dismissed: Bool
  let paragraphs: [WorkHistoryPayloadParagraph]
}

extension WorkHistoryPayloadParagraph {
  init(_ value: TextParagraph) {
    identifier = value.identifier.rawValue
    alignment = value.alignment.rawValue
    runs = value.runs.map { run in
      WorkHistoryPayloadRun(
        string: run.string, emphasis: run.emphasis.rawValue,
        bold: run.presentation.bold, italic: run.presentation.italic,
        underline: run.presentation.underline, strikethrough: run.presentation.strikethrough)
    }
  }

  func value() throws -> TextParagraph {
    guard let alignment = ParagraphAlignment(rawValue: alignment) else { throw WorkStore.malformed() }
    let text = try runs.map { run in
      guard let emphasis = TextEmphasis(rawValue: run.emphasis),
        run.string.rangeOfCharacter(from: CharacterSet(charactersIn: "\r\n\u{2029}")) == nil
      else { throw WorkStore.malformed() }
      return TextRun(string: run.string, emphasis: emphasis, presentation: TextPresentation(
        bold: run.bold, italic: run.italic, underline: run.underline, strikethrough: run.strikethrough))
    }
    return try TextParagraph(identifier: FolioIdentifier(rawValue: identifier), runs: text, alignment: alignment)
  }
}

extension WorkHistoryPayloadUnit {
  init(_ value: TextUnit) {
    identifier = value.identifier.rawValue
    title = value.title
    dismissed = value.formattingWarningDismissed
    paragraphs = value.paragraphs.map(WorkHistoryPayloadParagraph.init)
  }

  func value() throws -> TextUnit {
    try TextUnit(identifier: FolioIdentifier(rawValue: identifier), title: title,
      paragraphs: paragraphs.map { try $0.value() }, formattingWarningDismissed: dismissed)
  }
}

struct WorkHistoryPayload: Codable, Sendable {
  private let identifier: String
  private let units: [WorkHistoryPayloadUnit]

  init(_ manuscript: Manuscript) {
    identifier = manuscript.identifier.rawValue
    units = manuscript.units.map(WorkHistoryPayloadUnit.init)
  }

  func manuscript() throws -> Manuscript {
    guard units.count <= 100_000 else { throw WorkStore.malformed() }
    let result = try Manuscript(identifier: FolioIdentifier(rawValue: identifier), units: units.map { try $0.value() })
    var seen: Set<FolioIdentifier> = [result.identifier]
    for unit in result.units {
      guard seen.insert(unit.identifier).inserted,
        unit.paragraphs.allSatisfy({ seen.insert($0.identifier).inserted }) else { throw WorkStore.malformed() }
    }
    return result
  }

  static func encode(_ manuscript: Manuscript) throws -> Data {
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    return try encoder.encode(Self(manuscript))
  }

  static func decode(_ data: Data) throws -> Manuscript {
    guard data.count <= 16 * 1_024 * 1_024 else { throw WorkStore.malformed() }
    return try PropertyListDecoder().decode(Self.self, from: data).manuscript()
  }
}

/// A coherent Work checkpoint or command boundary; resource bytes stay out of history payloads.
struct WorkHistoryState: Equatable, Sendable {
  let manuscript: Manuscript
  let resources: [WorkResource]
}

struct WorkHistoryStatePayload: Codable, Sendable {
  let manuscript: WorkHistoryPayload
  let resources: [WorkResource]

  let group: UUID?

  init(_ state: WorkHistoryState, group: UUID? = nil) {
    self.group = group
    manuscript = WorkHistoryPayload(state.manuscript)
    resources = state.resources
  }

  func state() throws -> WorkHistoryState {
    try WorkResourceStore.validateMembership(resources)
    return WorkHistoryState(manuscript: try manuscript.manuscript(), resources: resources)
  }

  static func encode(_ state: WorkHistoryState, group: UUID? = nil) throws -> Data {
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    return try encoder.encode(Self(state, group: group))
  }

  static func decode(_ data: Data) throws -> WorkHistoryState {
    guard data.count <= 16 * 1_024 * 1_024 else { throw WorkStore.malformed() }
    return try PropertyListDecoder().decode(Self.self, from: data).state()
  }
}
