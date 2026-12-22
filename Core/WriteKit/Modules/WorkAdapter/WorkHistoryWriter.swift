// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import UndoKit

/// A private Work copy has one scope. All windows share this registration and writer.
@MainActor final class WorkHistoryWriter {
  private let sessions = HistorySessions()
  private let operation: HistoryOperation<WorkHistoryCommand>
  let adapter: WorkHistoryAdapter
  let session: HistorySession

  init(_ history: WorkHistorySession, validatingGeneration: UUID? = nil) async throws {
    let adapter = WorkHistoryAdapter(session: history)
    self.adapter = adapter
    operation = try adapter.operation()
    let configuration = HistorySessionConfiguration(
      historyURL: history.historyStore, scope: history.registration.scope,
      workingIdentity: history.registration.workingIdentity, mode: history.openMode)
    let operations = [operation.erased]
    if let generation = validatingGeneration ?? history.recoveryCopy?.record.generation {
      let registration = history.registration
      let url = history.hostStore
      session = await sessions.open(documentURL: url, mode: history.openMode, lease: adapter) {
        HistorySessionSetup(configuration: configuration, operations: operations, acceptedTokens: { current in
          guard generation == current else { throw WorkHistoryError.invalidPackage }
          return try WorkStore.acceptedTokens(at: url, registration: registration, generation: current)
        })
      }
    } else {
      session = await sessions.open(configuration: configuration, lease: adapter, operations: operations)
    }
    if let issue = session.status.issue {
      await session.close()
      throw issue
    }
    sessions.entriesDidChange = { [weak history] in history?.didChange?() }
  }

  /// Command handles belong to the generation in which they were acquired.
  func commands() throws -> HistoryCommands<WorkHistoryCommand> {
    try session.commands(for: operation)
  }

  func close() async throws {
    await session.close()
    if let issue = session.status.issue { throw issue }
    guard session.status.phase == .closed else { throw WorkHistoryError.busy }
  }
}

/// Restoration provenance travels as group metadata. The persisted member stays a Work change.
struct WorkHistoryCommand: Sendable, Encodable {
  let change: WorkHistoryChange
  let origin: UUID?

  init(_ change: WorkHistoryChange, origin: UUID? = nil) {
    self.change = change
    self.origin = origin
  }
}

extension WorkHistoryAdapter: HistoryHostLease {
  func open(_ mode: HistoryOpenMode) async throws {
    guard let session, !session.closed, session.openMode == mode else { throw WorkHistoryError.busy }
    try WorkResourceStore.checkRegularFile(session.hostStore)
  }

  // The Work owns the private copy. Each Core Data transaction closes its own store.
  func close() async throws {}

  func operation() throws -> HistoryOperation<WorkHistoryCommand> {
    // Commands and accepted effects share the existing version-1 Work payload.
    let effect = HistoryCodec<WorkHistoryChange>.binaryPropertyList(
      identifier: "app.foliosuite.work.content.change.plist.binary")
    let command = HistoryCodec<WorkHistoryCommand>(
      identifier: effect.identifier, encode: { try effect.encode($0.change) },
      decode: { try WorkHistoryCommand(effect.decode($0)) })
    return try HistoryOperation(
      operation: WorkHistorySession.family, commandCodec: command, effectCodec: effect, handler: self,
      fingerprint: { Data(SHA256.hash(data: try PropertyListEncoder().encode($0))) },
      metadata: { commands in
        let origin = commands.first?.origin
        guard commands.allSatisfy({ $0.origin == origin }) else { throw WorkHistoryError.rejected }
        return HistoryOperationMetadata(restorationOrigin: origin)
      })
  }
}
