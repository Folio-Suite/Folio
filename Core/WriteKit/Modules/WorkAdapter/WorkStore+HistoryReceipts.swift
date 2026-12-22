// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import FolioKit
import Foundation
import UndoKit

extension WorkStore {
  /// Remove obsolete command evidence from a closed staged or reset host store.
  static func stripHistoryReceipts(at storeURL: URL) throws {
    let storeModel = try model()
    let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
      ofType: NSSQLiteStoreType, at: storeURL)
    guard storeModel.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) else {
      throw writeError()
    }
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: storeModel)
    let store = try coordinator.addPersistentStore(
      ofType: NSSQLiteStoreType, configurationName: nil,
      at: storeURL, options: [NSSQLitePragmasOption: ["journal_mode": "DELETE"]])
    var removed = false
    defer { if !removed { try? coordinator.remove(store) } }
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    try context.performAndWait {
      do {
        for receipt in try context.fetch(WorkHistoryReceiptRecord.fetchRequest()) {
          context.delete(receipt)
        }
        if context.hasChanges { try context.save() }
      } catch {
        context.rollback()
        throw error
      }
    }
    try coordinator.remove(store)
    removed = true
  }

  /// Host-owned evidence of one authoritative Command outcome.
  struct HistoryReceipt: Sendable {
    let commandID: UUID
    let fingerprint: String
    let accepted: Bool
    let evidence: Data
  }

  struct HistoryCommit {
    let revision: Int64
    let edits: [WorkEdit]
    let resources: [WorkResource]
  }

  /// Save the authored state and its outcome receipt in one SQLite transaction.
  /// The caller owns the private, closed working store and serializes access to it.
  static func commitHistory(
    at storeURL: URL, workIdentifier: FolioIdentifier,
    change: HistoryCommit, receipt: HistoryReceipt
  ) throws {
    let storeModel = try model()
    let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
      ofType: NSSQLiteStoreType, at: storeURL)
    guard storeModel.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) else {
      throw writeError()
    }
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: storeModel)
    let store = try coordinator.addPersistentStore(
      ofType: NSSQLiteStoreType, configurationName: nil,
      at: storeURL, options: [NSSQLitePragmasOption: ["journal_mode": "DELETE"]])
    var removed = false
    defer { if !removed { try? coordinator.remove(store) } }
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    try context.performAndWait {
      do {
        let existing = WorkHistoryReceiptRecord.fetchRequest()
        existing.predicate = NSPredicate(
          format: "%K == %@", #keyPath(WorkHistoryReceiptRecord.commandID),
          receipt.commandID.uuidString)
        existing.fetchLimit = 1
        guard try context.fetch(existing).isEmpty else { throw writeError() }

        let works = try context.fetch(WorkRecord.fetchRequest())
        guard works.count == 1, let work = works.first,
          work.identifier == workIdentifier.rawValue, work.historyRevision == change.revision
        else { throw writeError() }
        if receipt.accepted {
          guard change.revision < Int64.max, !change.edits.isEmpty else { throw writeError() }
          for edit in change.edits { try apply(edit, to: work, in: context) }
          if change.edits.contains(where: { !$0.resources.isEmpty }) {
            work.resourceMembership = try PropertyListEncoder().encode(change.resources)
          }
          work.historyRevision = change.revision + 1
        }
        let storedReceipt = try insert(
          WorkHistoryReceiptRecord.self, entity: "HistoryReceipt", in: context)
        storedReceipt.commandID = receipt.commandID.uuidString
        storedReceipt.fingerprint = receipt.fingerprint
        storedReceipt.accepted = receipt.accepted
        storedReceipt.evidence = receipt.evidence
        // A private store owns a single Work. Storing its scalar identity avoids
        // fetching all prior receipt IDs to maintain a to-many inverse on every save.
        storedReceipt.workIdentifier = workIdentifier.rawValue
        try context.save()
      } catch {
        context.rollback()
        throw error
      }
    }
    try coordinator.remove(store)
    removed = true
  }

  /// Collect only accepted identities. UndoKit compares these to finalized and
  /// pending tokens before reopening the original working pair.
  static func acceptedTokens(at storeURL: URL, registration: WorkHistoryRegistration,
                             generation: UUID) throws -> Set<HistoryToken> {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: try model())
    let store = try coordinator.addPersistentStore(
      ofType: NSSQLiteStoreType, configurationName: nil, at: storeURL,
      options: [NSReadOnlyPersistentStoreOption: true, NSSQLitePragmasOption: ["journal_mode": "DELETE"]])
    defer { try? coordinator.remove(store) }
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    return try context.performAndWait {
      let request = WorkHistoryReceiptRecord.fetchRequest()
      request.predicate = NSPredicate(format: "accepted == YES")
      request.fetchBatchSize = 128
      var tokens = Set<HistoryToken>()
      for receipt in try context.fetch(request) {
        guard receipt.workIdentifier == registration.work, let raw = receipt.commandID,
          let command = UUID(uuidString: raw), let fingerprint = receipt.fingerprint,
          let evidence = receipt.evidence else { throw WorkHistoryError.invalidPackage }
        let token = try WorkHistoryAdapter.acceptedToken(
          command: command, scope: registration.scope, generation: generation,
          fingerprint: fingerprint, data: evidence)
        guard tokens.insert(token).inserted else { throw WorkHistoryError.invalidPackage }
      }
      return tokens
    }
  }

  /// A missing receipt is unresolved to the host; it never proves rejection.
  static func historyReceipt(at storeURL: URL, commandID: UUID) throws -> HistoryReceipt? {
    let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
      ofType: NSSQLiteStoreType, at: storeURL)
    let storeModel = try model()
    guard storeModel.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) else {
      throw malformed()
    }
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: storeModel)
    let store = try coordinator.addPersistentStore(
      ofType: NSSQLiteStoreType, configurationName: nil,
      at: storeURL,
      options: [
        NSReadOnlyPersistentStoreOption: true,
        NSSQLitePragmasOption: ["journal_mode": "DELETE"],
      ])
    var removed = false
    defer { if !removed { try? coordinator.remove(store) } }
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    let receipt: HistoryReceipt? = try context.performAndWait {
      let works = try context.fetch(WorkRecord.fetchRequest())
      guard works.count == 1, let work = works.first,
        work.identifier != nil
      else { throw malformed() }
      let request = WorkHistoryReceiptRecord.fetchRequest()
      request.predicate = NSPredicate(
        format: "%K == %@", #keyPath(WorkHistoryReceiptRecord.commandID), commandID.uuidString)
      request.fetchLimit = 2
      try validateRequiredScalars(
        context, onlyEntity: "HistoryReceipt", matching: request.predicate)
      let matches = try context.fetch(request)
      guard matches.count <= 1 else { throw malformed() }
      guard let object = matches.first else { return nil }
      guard let rawID = object.commandID,
        let storedID = UUID(uuidString: rawID), storedID == commandID,
        let fingerprint = object.fingerprint,
        let evidence = object.evidence,
        object.workIdentifier == work.identifier
      else { throw malformed() }
      return HistoryReceipt(
        commandID: storedID, fingerprint: fingerprint,
        accepted: object.accepted, evidence: evidence)
    }
    try coordinator.remove(store)
    removed = true
    return receipt
  }
}
