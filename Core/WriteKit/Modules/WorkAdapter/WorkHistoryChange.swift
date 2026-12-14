// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import FolioKit
import Foundation

/// A reversible edit to a single Work. Only a submitted command is tied to an
/// absolute revision. Its effects check the affected values again on each replay.
struct WorkHistoryChange: Codable, Sendable {
  let manuscript: String
  let revision: Int64?
  let edits: [WorkEdit]

  init(before: WorkHistoryState, after: WorkHistoryState, revision: Int64? = nil) {
    manuscript = before.manuscript.identifier.rawValue
    self.revision = revision
    var operations: [WorkEdit] = []
    var units = before.manuscript.units
    let destination = after.manuscript.units
    let retained = Set(destination.map(\.identifier))
    for index in units.indices.reversed() where !retained.contains(units[index].identifier) {
      operations.append(.remove(index, WorkHistoryPayloadUnit(units.remove(at: index))))
    }
    // Moving an early chapter later should cost one move, regardless of
    // how many other chapters shift left by one position.
    if let (start, end) = Self.forwardMove(in: units, to: destination) {
      operations.append(.move(units[start].identifier.rawValue, start, end))
      units.insert(units.remove(at: start), at: end)
    }
    for (index, unit) in destination.enumerated() {
      if index >= units.count || units[index].identifier != unit.identifier {
        if let source = units[index...].firstIndex(where: { $0.identifier == unit.identifier }) {
          units.insert(units.remove(at: source), at: index)
          operations.append(.move(unit.identifier.rawValue, source, index))
        } else {
          operations.append(.insert(index, WorkHistoryPayloadUnit(unit)))
          units.insert(unit, at: index)
          continue
        }
      }
      if units[index] != unit {
        operations += Self.differences(in: units[index], replacingWith: unit)
      }
    }
    if before.resources != after.resources {
      let removed = before.resources.filter { !after.resources.contains($0) }
      let added = after.resources.filter { !before.resources.contains($0) }
      operations.append(.membership(removed, added))
    }
    edits = operations
  }

  private init(manuscript: String, edits: [WorkEdit]) {
    self.manuscript = manuscript
    self.edits = edits
    revision = nil
  }

  var inverse: Self { Self(manuscript: manuscript, edits: edits.reversed().map(\.inverse)) }
  var effect: Self { Self(manuscript: manuscript, edits: edits) }
  var resources: [WorkResource] { edits.flatMap(\.resources) }

  private static func forwardMove(in units: [TextUnit], to destination: [TextUnit]) -> (Int, Int)? {
    guard units.count == destination.count,
      let first = units.indices.first(where: { units[$0].identifier != destination[$0].identifier }),
      let last = destination.firstIndex(where: { $0.identifier == units[first].identifier }), first < last,
      (first..<last).allSatisfy({ units[$0 + 1].identifier == destination[$0].identifier })
    else { return nil }
    return (first, last)
  }

  private static func differences(in old: TextUnit, replacingWith new: TextUnit) -> [WorkEdit] {
    let unit = old.identifier.rawValue
    var result: [WorkEdit] = []
    if old.title != new.title { result.append(.rename(unit, old.title, new.title)) }
    if old.formattingWarningDismissed != new.formattingWarningDismissed {
      result.append(.dismissal(unit, old.formattingWarningDismissed))
    }
    let previous = old.paragraphs
    let next = new.paragraphs
    guard previous != next else { return result }
    // An unchanged paragraph bounds a splice. Two distant formatting edits
    // must not capture all the text between them.
    let positions = Dictionary(next.enumerated().map { ($1.identifier, $0) }, uniquingKeysWith: min)
    var start = 0
    var replacement = 0
    func splice(to end: Int, through stop: Int) {
      guard start < end || replacement < stop else { return }
      if previous[start..<end].map(\.identifier) == next[replacement..<stop].map(\.identifier) {
        for (offset, paragraph) in previous[start..<end].enumerated() {
          let index = replacement + offset
          result.append(.inline(unit, index, ParagraphEdit(paragraph, next[index])))
        }
        return
      }
      let removed = previous[start..<end].map(WorkHistoryPayloadParagraph.init)
      let inserted = next[replacement..<stop].map(WorkHistoryPayloadParagraph.init)
      result.append(.paragraphs(unit, replacement, removed, inserted))
    }
    for (index, paragraph) in previous.enumerated() {
      guard let match = positions[paragraph.identifier], match >= replacement, next[match] == paragraph else {
        continue
      }
      splice(to: index, through: match)
      start = index + 1
      replacement = match + 1
    }
    splice(to: previous.count, through: next.count)
    return result
  }

  /// The same interpreter supplies the proposed live state and isolated previews.
  func applying(to state: WorkHistoryState) throws -> WorkHistoryState {
    guard manuscript == state.manuscript.identifier.rawValue, !edits.isEmpty else { throw WorkStore.malformed() }
    var units = state.manuscript.units
    var resources = state.resources
    for edit in edits { try edit.apply(to: &units, resources: &resources) }
    let result = try Manuscript(identifier: state.manuscript.identifier, units: units)
    if edits.contains(where: \.changesIdentities) {
      var ids: Set<FolioIdentifier> = [result.identifier]
      for unit in units {
        guard ids.insert(unit.identifier).inserted,
          unit.paragraphs.allSatisfy({ ids.insert($0.identifier).inserted }) else { throw WorkStore.malformed() }
      }
    }
    return WorkHistoryState(manuscript: result, resources: resources)
  }
}

enum WorkEdit: Codable, Sendable {
  case rename(String, String, String)
  case dismissal(String, Bool)
  case move(String, Int, Int)
  case insert(Int, WorkHistoryPayloadUnit)
  case remove(Int, WorkHistoryPayloadUnit)
  case inline(String, Int, ParagraphEdit)
  // Ordered source and result IDs preserve split and merge ancestry at this revision.
  case paragraphs(String, Int, [WorkHistoryPayloadParagraph], [WorkHistoryPayloadParagraph])
  case membership([WorkResource], [WorkResource])

  var inverse: Self {
    switch self {
    case .rename(let id, let old, let new): return .rename(id, new, old)
    case .dismissal(let id, let old): return .dismissal(id, !old)
    case .move(let id, let from, let destination): return .move(id, destination, from)
    case .insert(let index, let unit): return .remove(index, unit)
    case .remove(let index, let unit): return .insert(index, unit)
    case .inline(let id, let index, let edit): return .inline(id, index, edit.inverse)
    case .paragraphs(let id, let index, let old, let new): return .paragraphs(id, index, new, old)
    case .membership(let old, let new): return .membership(new, old)
    }
  }

  var changesIdentities: Bool {
    switch self {
    case .insert, .remove: return true
    case .paragraphs(_, _, let old, let new): return old.map(\.identifier) != new.map(\.identifier)
    default: return false
    }
  }

  var resources: [WorkResource] {
    if case .membership(let old, let new) = self { return old + new }
    return []
  }

  func apply(to units: inout [TextUnit], resources: inout [WorkResource]) throws {
    switch self {
    case .insert(let index, let unit):
      guard (0...units.count).contains(index) else { throw WorkStore.malformed() }
      units.insert(try unit.value(), at: index)
    case .remove(let index, let unit):
      guard units.indices.contains(index), try unit.value() == units[index] else { throw WorkStore.malformed() }
      units.remove(at: index)
    case .move(let id, let from, let destination):
      guard units.indices.contains(from), units.indices.contains(destination), units[from].identifier.rawValue == id
      else { throw WorkStore.malformed() }
      units.insert(units.remove(at: from), at: destination)
    case .membership(let removed, let added):
      try Self.update(&resources, removing: removed, adding: added)
    case .rename(let id, _, _), .dismissal(let id, _), .paragraphs(let id, _, _, _), .inline(let id, _, _):
      guard let index = units.firstIndex(where: { $0.identifier.rawValue == id }) else { throw WorkStore.malformed() }
      units[index] = try replacing(in: units[index])
    }
  }

  private static func update(_ resources: inout [WorkResource],
                             removing removed: [WorkResource], adding added: [WorkResource]) throws {
    for item in removed {
      guard let index = resources.firstIndex(of: item) else { throw WorkStore.malformed() }
      resources.remove(at: index)
    }
    resources += added
    resources.sort { $0.identifier.rawValue < $1.identifier.rawValue }
    try WorkResourceStore.validateMembership(resources)
  }

  private func replacing(in unit: TextUnit) throws -> TextUnit {
    var title = unit.title
    var dismissed = unit.formattingWarningDismissed
    var paragraphs = unit.paragraphs
    switch self {
    case .rename(_, let old, let new):
      guard title == old else { throw WorkStore.malformed() }
      title = new
    case .dismissal(_, let old):
      guard dismissed == old else { throw WorkStore.malformed() }
      dismissed = !old
    case .inline(_, let index, let edit):
      guard paragraphs.indices.contains(index) else { throw WorkStore.malformed() }
      paragraphs[index] = try edit.applying(to: paragraphs[index])
    case .paragraphs(_, let index, let old, let new):
      guard index >= 0, index <= paragraphs.count - old.count else { throw WorkStore.malformed() }
      let range = index..<(index + old.count)
      guard try paragraphs[range].elementsEqual(old.map { try $0.value() }) else { throw WorkStore.malformed() }
      paragraphs.replaceSubrange(range, with: try new.map { try $0.value() })
    default: throw WorkStore.malformed()
    }
    return try TextUnit(identifier: unit.identifier, title: title, paragraphs: paragraphs,
      formattingWarningDismissed: dismissed)
  }
}
