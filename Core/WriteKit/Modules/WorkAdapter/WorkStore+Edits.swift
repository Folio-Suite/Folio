// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import FolioKit
import Foundation

extension WorkStore {
  /// All members have already been interpreted against the accepted Work.
  /// Check the affected records in the same context that saves the receipt.
  static func apply(_ edit: WorkEdit, to work: WorkRecord, in context: NSManagedObjectContext) throws {
    guard let manuscript = work.manuscript else { throw malformed() }
    func unit(_ id: String) throws -> ContentUnitRecord {
      let query = ContentUnitRecord.fetchRequest()
      query.predicate = NSPredicate(format: "%K == %@ AND %K == %@ AND %K == %@",
        #keyPath(ContentUnitRecord.identifier), id,
        #keyPath(ContentUnitRecord.work), work,
        #keyPath(ContentUnitRecord.manuscript), manuscript)
      query.fetchLimit = 2
      let matches = try context.fetch(query)
      guard matches.count == 1, let record = matches.first else { throw malformed() }
      return record
    }
    switch edit {
    case .rename(let id, let prior, let title):
      let record = try unit(id)
      guard record.title == prior else { throw malformed() }
      record.title = title
    case .dismissal(let id, let prior):
      let record = try unit(id)
      guard record.formattingWarningDismissed == prior else { throw malformed() }
      record.formattingWarningDismissed = !prior
    case .move, .remove, .insert:
      try applyOrder(edit, to: work, in: context)
    case .inline(let id, let index, let edit):
      try applyInline(edit, in: unit(id), at: index, context: context)
    case .paragraphs(let id, let index, let old, let new):
      try applyParagraphs(in: unit(id), at: index, old: old, new: new, context: context)
    case .membership:
      // Membership is one property. Write it once for the whole group.
      break
    }
  }

  private static func applyOrder(_ edit: WorkEdit, to work: WorkRecord,
                                 in context: NSManagedObjectContext) throws {
    guard let manuscript = work.manuscript else { throw malformed() }
    var order = try ordered(manuscript.contentUnits, as: ContentUnitRecord.self)
    switch edit {
    case .move(let id, let from, let destination):
      guard order.indices.contains(from), order.indices.contains(destination), order[from].identifier == id
      else { throw malformed() }
      order.insert(order.remove(at: from), at: destination)
    case .remove(let index, let prior):
      guard order.indices.contains(index), order[index].identifier == prior.identifier else { throw malformed() }
      let deleted = order.remove(at: index)
      context.delete(deleted)
    case .insert(let index, let value):
      guard (0...order.count).contains(index) else { throw malformed() }
      order.insert(try encode(value.value(), under: work, in: context), at: index)
    default: throw malformed()
    }
    manuscript.contentUnits = NSOrderedSet(array: order)
  }

  private static func applyInline(
    _ edit: ParagraphEdit, in unit: ContentUnitRecord, at index: Int, context: NSManagedObjectContext
  ) throws {
    guard let order = unit.paragraphs, index >= 0, index < order.count,
      let object = order[index] as? ParagraphRecord, object.unit == unit else { throw malformed() }
    var seen: Set<String> = []
    var counts = DecodedCounts()
    let prior = try decodeParagraph(object, seen: &seen, counts: &counts)
    var changes = Changes()
    _ = try updateParagraph(edit.applying(to: prior), unit: unit,
                            existing: object, context: context, changes: &changes)
  }

  private static func applyParagraphs(
    in unit: ContentUnitRecord, at index: Int, old: [WorkHistoryPayloadParagraph],
    new: [WorkHistoryPayloadParagraph], context: NSManagedObjectContext
  ) throws {
    guard let order = unit.paragraphs, index >= 0, index <= order.count - old.count else { throw malformed() }
    var existing: [String: ParagraphRecord] = [:]
    var seen: Set<String> = []
    var counts = DecodedCounts()
    for (offset, previous) in old.enumerated() {
      guard let object = order[index + offset] as? ParagraphRecord, object.unit == unit,
        try decodeParagraph(object, seen: &seen, counts: &counts) == previous.value() else { throw malformed() }
      existing[previous.identifier] = object
    }
    let reordered = old.map(\.identifier) != new.map(\.identifier)
    let original = reordered ? try ordered(order, as: ParagraphRecord.self) : []
    var changes = Changes()
    let replacements = try new.map { paragraph in
      try updateParagraph(paragraph.value(), unit: unit,
        existing: existing.removeValue(forKey: paragraph.identifier), context: context, changes: &changes)
    }
    if reordered {
      var result = original
      result.replaceSubrange(index..<(index + old.count), with: replacements)
      unit.paragraphs = NSOrderedSet(array: result)
      for object in existing.values { context.delete(object) }
    }
  }
}
