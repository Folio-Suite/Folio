// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import FolioKit
import Foundation

struct WorkVersion {
  let checkpoint: UUID?
  let sequence: Int64
  let group: UUID?
  let state: WorkHistoryState
}

struct WorkPreview {
  let origin: UUID
  let revision: Int64
  let generation: UUID?
  let result: WorkHistoryState
}

/// A transient projection of the edits in a recovery plan, scoped to two states.
/// Retain only changed relationships. Never build a graph of history entries.
struct ParagraphTrace {
  private var sources: [String: Set<String>] = [:]
  private var descendants: [String: Set<String>] = [:]

  mutating func finish(reversed: Bool) {
    for (child, parents) in sources {
      for parent in parents { descendants[parent, default: []].insert(child) }
    }
    if reversed { swap(&sources, &descendants) }
  }

  mutating func accept(_ edit: WorkEdit) {
    guard case .paragraphs(_, _, let previous, let next) = edit else { return }
    let prior = Set(previous.map(\.identifier))
    let following = Set(next.map(\.identifier))
    let origins = Set(prior.flatMap { sources[$0] ?? [$0] })
    let boundaryChange = !prior.isDisjoint(with: following) && (prior.count == 1 || following.count == 1)
    for id in following {
      if boundaryChange {
        sources[id] = origins
      } else if !prior.contains(id) {
        sources[id] = []
      }
    }
    for id in prior.subtracting(following) { sources[id] = nil }
  }

  func relatives(of identifier: FolioIdentifier, earlier: Bool) -> Set<String> {
    let key = identifier.rawValue
    return (earlier ? descendants : sources)[key] ?? [key]
  }

  func related(_ earlier: FolioIdentifier, _ later: FolioIdentifier) -> Bool {
    sources[later.rawValue]?.contains(earlier.rawValue) ?? (earlier == later)
  }
}

enum WorkRestoration {
  case work
  case unit(FolioIdentifier)
  case paragraph(FolioIdentifier, into: FolioIdentifier, replacing: Set<FolioIdentifier>, insertion: Int)

  func applying(source: WorkHistoryState, to live: WorkHistoryState) throws -> WorkHistoryState {
    guard source.manuscript.identifier == live.manuscript.identifier else { throw WorkHistoryError.invalidPackage }
    var units = live.manuscript.units
    switch self {
    case .work: return source
    case .unit(let id):
      guard let original = source.manuscript.units.firstIndex(where: { $0.identifier == id }) else {
        throw WorkHistoryError.invalidPackage
      }
      if let index = units.firstIndex(where: { $0.identifier == id }) {
        units[index] = source.manuscript.units[original]
      } else {
        units.insert(source.manuscript.units[original], at: min(original, units.count))
      }
    case .paragraph(let id, let target, let selected, let insertion):
      guard let original = source.manuscript.units.lazy.flatMap(\.paragraphs).first(where: { $0.identifier == id }),
        let index = units.firstIndex(where: { $0.identifier == target }) else { throw WorkHistoryError.invalidPackage }
      let unit = units[index]
      let affected = unit.paragraphs.filter { selected.contains($0.identifier) }
      guard affected.count == selected.count, (0...unit.paragraphs.count).contains(insertion) else {
        throw WorkHistoryError.rejected
      }
      let location = unit.paragraphs.firstIndex { selected.contains($0.identifier) } ?? insertion
      // Insertion creates an independent copy. Replacement preserves the
      // selected destination's identity, even if the source still exists elsewhere.
      let identity = affected.first(where: { $0.identifier == id })?.identifier
        ?? affected.first?.identifier ?? .make()
      let restored = TextParagraph(identifier: identity, runs: original.runs, alignment: original.alignment)
      var paragraphs = unit.paragraphs.filter { !selected.contains($0.identifier) }
      paragraphs.insert(restored, at: location)
      units[index] = try TextUnit(identifier: unit.identifier, title: unit.title,
        paragraphs: paragraphs, formattingWarningDismissed: unit.formattingWarningDismissed)
    }
    return WorkHistoryState(manuscript: try Manuscript(identifier: live.manuscript.identifier, units: units),
                            resources: live.resources)
  }
}
