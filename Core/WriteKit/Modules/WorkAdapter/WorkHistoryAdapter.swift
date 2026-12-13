// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import FolioKit
import Foundation
import UndoKit

// MARK: - Host values and receipts

private struct WorkHistoryStoredEffect: Codable {
  let member: UUID
  let change: WorkHistoryChange
}

private struct WorkHistoryEvidence: Codable {
  let generation: UUID
  let sequence: Int64
  let effects: [WorkHistoryStoredEffect]
}

// MARK: - Raw framework host adapter

/// The framework retains this handler, while its Work Session remains weakly owned.
/// The private host-store copy retains unresolved evidence until close.
@MainActor final class WorkHistoryAdapter {
  weak var session: WorkHistorySession?

  private let payloadLimit: Int

  init(session: WorkHistorySession, payloadLimit: Int = HistoryLimits().maxPayloadBytes) {
    self.session = session
    self.payloadLimit = payloadLimit
  }

  private static let changeCodec = "app.foliosuite.work.content.change.plist.binary"
  private static let stateCodec = "app.foliosuite.work.content.state.plist.binary"

  static func encodeChange(_ change: WorkHistoryChange) throws -> HistoryPayload {
    HistoryPayload(family: WorkHistorySession.family, version: 1,
      data: try WorkHistoryEncoding.encode(
        PropertyListEncoder().encode(change), codec: changeCodec))
  }

  static func encodeState(_ state: WorkHistoryState, group: UUID? = nil) throws -> HistoryPayload {
    HistoryPayload(family: WorkHistorySession.family, version: 1,
      data: try WorkHistoryEncoding.encode(
        WorkHistoryStatePayload.encode(state, group: group), codec: stateCodec))
  }

  static func snapshot(_ payload: HistoryPayload) throws -> WorkHistoryStatePayload {
    guard payload.family == WorkHistorySession.family, payload.version == 1 else {
      throw HistoryFailure(.compatibility, stage: .delivery, disposition: .usable)
    }
    let bytes = try WorkHistoryEncoding.decodeBytes(from: payload.data, codec: stateCodec)
    guard bytes.count <= 16 * 1_024 * 1_024 else { throw WorkStore.malformed() }
    return try PropertyListDecoder().decode(WorkHistoryStatePayload.self, from: bytes)
  }

  static func decodeState(_ payload: HistoryPayload) throws -> WorkHistoryState {
    try snapshot(payload).state()
  }

  static func decodeChange(_ payload: HistoryPayload) throws -> WorkHistoryChange {
    guard payload.family == WorkHistorySession.family, payload.version == 1 else { throw WorkStore.malformed() }
    let bytes = try WorkHistoryEncoding.decodeBytes(from: payload.data, codec: changeCodec)
    guard bytes.count <= 16 * 1_024 * 1_024 else { throw WorkStore.malformed() }
    return try PropertyListDecoder().decode(WorkHistoryChange.self, from: bytes)
  }

  static func canonicalIntentData(for change: WorkHistoryChange) throws -> Data {
    try PropertyListEncoder().encode(change)
  }

  // MARK: Host callbacks

  func deliver(_ delivery: HistoryDelivery) async -> HistoryHostOutcome {
    do {
      let changes = try delivery.members.map { member -> (UUID, WorkHistoryChange) in
        (member.id, try Self.decodeChange(member.payload))
      }
      let outcome = execute(changes, token: delivery.token)
      switch outcome {
      case .rejected: return .rejected
      case .unresolved: return .unresolved
      case .failure(let failure): return .failure(failure)
      case .accepted(let effects):
        guard effects.map(\.memberID) == delivery.members.map(\.id) else { return .unresolved }
        return .accepted(effects)
      @unknown default: return .unresolved
      }
    } catch let failure as HistoryFailure {
      return .failure(failure)
    } catch {
      return .failure(HistoryFailure(.compatibility, stage: .delivery, disposition: .usable))
    }
  }

  // Recovery queries the durable receipt instead of repeating a possibly
  // accepted edit. Absence or unreadable evidence is unresolved, never no-effect.
  func outcome(for token: HistoryToken) async -> HistoryHostOutcome {
    guard let session else { return .unresolved }
    do {
      guard let receipt = try WorkStore.historyReceipt(
        at: session.hostStore, commandID: token.command) else { return .unresolved }
      return try outcome(receipt, token: token, session: session)
    } catch { return .unresolved }
  }

  // MARK: Atomic host evidence

  private func execute(_ members: [(UUID, WorkHistoryChange)], token: HistoryToken)
    -> HistoryHostOutcome {
    guard let session, let work = session.work, !session.closed, !session.omissionPending,
      token.scope == session.registration.scope else {
      return .unresolved
    }
    do {
      if let receipt = try WorkStore.historyReceipt(
        at: session.hostStore, commandID: token.command) {
        return try outcome(receipt, token: token, session: session)
      }
      let prepared: PreparedGroup
      do {
        prepared = try prepare(members, session: session, work: work)
      } catch { return try reject(token, session: session, work: work) }
      let edits = members.flatMap { $0.1.edits }
      if edits.contains(where: { !$0.resources.isEmpty }), !stageResources(work, session: session) {
        return try reject(token, session: session, work: work)
      }
      let evidence = WorkHistoryEvidence(
        generation: token.generation, sequence: token.sequence,
        effects: prepared.receipt)
      try WorkStore.commitHistory(
        at: session.hostStore, workIdentifier: work.identifier,
        change: .init(revision: session.revision, edits: edits, resources: prepared.state.resources),
        receipt: WorkStore.HistoryReceipt(
          commandID: token.command, fingerprint: Self.receiptFingerprint(token),
          accepted: true, evidence: try PropertyListEncoder().encode(evidence)))
      session.revision += 1
      adoptAcceptedState(prepared.state, session: session, work: work)
      return .accepted(prepared.effects)
    } catch {
      // A save error cannot establish no effect; reconciliation reads the atomic receipt.
      return .unresolved
    }
  }

  private struct PreparedGroup {
    var state: WorkHistoryState
    var effects: [HistoryEffect] = []
    var receipt: [WorkHistoryStoredEffect] = []
  }

  private func prepare(_ members: [(UUID, WorkHistoryChange)], session: WorkHistorySession,
                       work: Work) throws -> PreparedGroup {
    var group = PreparedGroup(state: session.committedState)
    for (memberID, change) in members {
      if let revision = change.revision, revision != session.revision { throw WorkHistoryError.rejected }
      let next = try change.applying(to: group.state)
      guard next != group.state else { throw WorkHistoryError.rejected }
      if change.edits.contains(where: \.changesIdentities) {
        try WorkStore.checkIdentifiers(workIdentifier: work.identifier, manuscript: next.manuscript)
      }
      if !change.resources.isEmpty {
        try work.resourceStore.validate(group.state.resources)
        try work.resourceStore.validate(next.resources)
      }
      group.effects.append(try Self.effect(member: memberID, change: change.effect, session: session))
      group.receipt.append(WorkHistoryStoredEffect(member: memberID, change: change.effect))
      group.state = next
    }
    try Self.validateEffects(group.effects, limit: payloadLimit)
    return group
  }

  // Mirror the 1.0 raw host's finalization budgets before the first host write.
  // Resource keys are validated Work identifiers and fixed-size SHA-256 strings.
  static func validateEffects(_ effects: [HistoryEffect], limit: Int) throws {
    var undoBytes = 0
    var redoBytes = 0
    var references = 0
    var keyBytes = 0
    for effect in effects {
      undoBytes += effect.undo.data.count
      redoBytes += effect.redo.data.count
      references += effect.resources.count
      for item in effect.resources {
        keyBytes += item.objectKey.utf8.count + (item.versionKey?.utf8.count ?? 0) + 64
      }
      guard undoBytes <= limit, redoBytes <= limit,
        effect.resources.count <= 1_000, references <= 10_000, keyBytes <= limit
      else { throw WorkHistoryError.rejected }
    }
  }

  private func adoptAcceptedState(
    _ state: WorkHistoryState, session: WorkHistorySession, work: Work
  ) {
    // Main-actor isolation does not prevent later input across async awaits.
    // Advance accepted state without erasing a newer provisional editor snapshot.
    let hasLaterProvisionalInput = work.manuscript != session.committed && work.manuscript != state.manuscript
    session.committed = state.manuscript
    session.committedResources = state.resources
    work.resourceStore.adoptValidated(state.resources)
    if !hasLaterProvisionalInput { work.manuscript = state.manuscript }
  }

  // Resource failure precedes semantic acceptance. A rejection still requires
  // the durable no-effect receipt; an unwritable host store remains unresolved.
  private func stageResources(_ work: Work, session: WorkHistorySession) -> Bool {
    do {
      _ = try work.resourceStore.write(to: session.hostDirectory, extending: true)
      return true
    } catch { return false }
  }

  private func reject(_ token: HistoryToken, session: WorkHistorySession, work: Work) throws
    -> HistoryHostOutcome {
    try WorkStore.commitHistory(
      at: session.hostStore, workIdentifier: work.identifier,
      change: .init(revision: session.revision, edits: [], resources: session.committedResources),
      receipt: WorkStore.HistoryReceipt(
        commandID: token.command, fingerprint: Self.receiptFingerprint(token),
        accepted: false, evidence: Data()))
    return .rejected
  }

  private func outcome(_ receipt: WorkStore.HistoryReceipt, token: HistoryToken,
                       session: WorkHistorySession) throws -> HistoryHostOutcome {
    guard receipt.fingerprint == Self.receiptFingerprint(token) else { return .unresolved }
    guard receipt.accepted else { return .rejected }
    let evidence = try PropertyListDecoder().decode(WorkHistoryEvidence.self, from: receipt.evidence)
    guard evidence.generation == token.generation, evidence.sequence == token.sequence else {
      return .unresolved
    }
    let effects = try evidence.effects.map {
      try Self.effect(member: $0.member, change: $0.change, session: session)
    }
    let stored = try WorkStore.readStore(at: session.hostStore)
    guard let work = session.work, stored.identifier == work.identifier else { return .unresolved }
    guard let resources = stored.resourceMembership else { return .unresolved }
    try work.resourceStore.select(resources)
    session.revision = stored.revision
    session.committedResources = resources
    let hasProvisionalInput = work.manuscript != session.committed
    session.committed = stored.manuscript
    if !hasProvisionalInput { work.manuscript = stored.manuscript }
    return .accepted(effects)
  }

  private static func effect(member: UUID, change: WorkHistoryChange,
                             session: WorkHistorySession) throws -> HistoryEffect {
    HistoryEffect(memberID: member, undo: try encodeChange(change.inverse),
      redo: try encodeChange(change), resources: session.resourceReferences(for: change))
  }

  private static func receiptFingerprint(_ token: HistoryToken) -> String {
    token.scope.uuidString + ":" + token.generation.uuidString + ":" + String(token.sequence)
  }
}

/// Nonisolated protocol bridge; all document and domain work stays on MainActor.
final class WorkHistoryHost: HistoryHost {
  private let adapter: WorkHistoryAdapter

  init(adapter: WorkHistoryAdapter) { self.adapter = adapter }

  func deliver(_ delivery: HistoryDelivery) async -> HistoryHostOutcome {
    await adapter.deliver(delivery)
  }

  func outcome(for token: HistoryToken) async -> HistoryHostOutcome {
    await adapter.outcome(for: token)
  }
}
