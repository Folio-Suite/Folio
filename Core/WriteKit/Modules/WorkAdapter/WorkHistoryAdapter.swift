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

/// UndoKit retains the handler. The Work owns its private store and semantic state.
@MainActor final class WorkHistoryAdapter: MainActorHistoryOperationHandler {
  typealias Command = WorkHistoryCommand
  typealias Effect = WorkHistoryChange
  typealias Outcome = HistoryTypedOutcome<Effect>

  weak var session: WorkHistorySession?

  init(session: WorkHistorySession) {
    self.session = session
  }

  private static let stateCodec = "app.foliosuite.work.content.state.plist.binary"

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

  func apply(_ commands: [(UUID, Command)], context: HistoryOperationContext) async -> Outcome {
    execute(commands.map { ($0.0, $0.1.change) }, context: context)
  }

  func undo(_ effects: [(UUID, Effect)], context: HistoryOperationContext) async -> Outcome {
    execute(effects, context: context)
  }

  func redo(_ effects: [(UUID, Effect)], context: HistoryOperationContext) async -> Outcome {
    execute(effects, context: context)
  }

  // Recovery queries the durable receipt instead of repeating a possibly
  // accepted edit. Absence or unreadable evidence is unresolved, never no-effect.
  func outcome(for token: HistoryToken) async -> Outcome {
    guard let session else { return .unresolved }
    do {
      guard let receipt = try WorkStore.historyReceipt(
        at: session.hostStore, commandID: token.command) else { return .unresolved }
      return try outcome(receipt, token: token, session: session)
    } catch { return .unresolved }
  }

  // MARK: Atomic host evidence

  private func execute(_ members: [(UUID, WorkHistoryChange)], context: HistoryOperationContext) -> Outcome {
    let token = context.token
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
      let proposal: HistoryPreparedEffects<Effect>
      do {
        prepared = try prepare(members, session: session, work: work)
        proposal = try prepareEffects(prepared.effects, context: context)
      } catch { return try reject(token, session: session, work: work) }
      let edits = members.flatMap { $0.1.edits }
      if edits.contains(where: { !$0.resources.isEmpty }), !stageResources(work, session: session) {
        return try reject(token, session: session, work: work)
      }
      let evidence = WorkHistoryEvidence(
        generation: token.generation, sequence: token.sequence,
        effects: prepared.effects.map { WorkHistoryStoredEffect(member: $0.memberID, change: $0.redo) })
      #if DEBUG
      session.interruptionProbe?(.beforeHostSave)
      #endif
      try WorkStore.commitHistory(
        at: session.hostStore, workIdentifier: work.identifier,
        change: .init(revision: session.revision, edits: edits, resources: prepared.state.resources),
        receipt: WorkStore.HistoryReceipt(
          commandID: token.command, fingerprint: Self.receiptFingerprint(token),
          accepted: true, evidence: try PropertyListEncoder().encode(evidence)))
      #if DEBUG
      session.interruptionProbe?(.afterHostSave)
      #endif
      session.revision += 1
      adoptAcceptedState(prepared.state, session: session, work: work)
      return proposal.outcome
    } catch {
      // A save error cannot establish no effect; reconciliation reads the atomic receipt.
      return .unresolved
    }
  }

  private struct PreparedGroup {
    var state: WorkHistoryState
    var effects: [HistoryTypedEffect<Effect>] = []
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
      group.effects.append(Self.effect(member: memberID, change: change.effect, session: session))
      group.state = next
    }
    return group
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
    -> Outcome {
    try WorkStore.commitHistory(
      at: session.hostStore, workIdentifier: work.identifier,
      change: .init(revision: session.revision, edits: [], resources: session.committedResources),
      receipt: WorkStore.HistoryReceipt(
        commandID: token.command, fingerprint: Self.receiptFingerprint(token),
        accepted: false, evidence: Data()))
    return .rejected
  }

  private func outcome(_ receipt: WorkStore.HistoryReceipt, token: HistoryToken,
                       session: WorkHistorySession) throws -> Outcome {
    guard receipt.fingerprint == Self.receiptFingerprint(token) else { return .unresolved }
    guard receipt.accepted else { return .rejected }
    let evidence = try PropertyListDecoder().decode(WorkHistoryEvidence.self, from: receipt.evidence)
    guard evidence.generation == token.generation, evidence.sequence == token.sequence else {
      return .unresolved
    }
    let effects = evidence.effects.map {
      Self.effect(member: $0.member, change: $0.change, session: session)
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
                             session: WorkHistorySession) -> HistoryTypedEffect<Effect> {
    HistoryTypedEffect(memberID: member, undo: change.inverse, redo: change,
      resources: session.resourceReferences(for: change))
  }

  // An accepted row must still contain a readable outcome, even after
  // finalization. Recover the sequence from the evidence and check the same
  // fingerprint used at delivery rather than parsing it as a second authority.
  nonisolated static func acceptedToken(command: UUID, scope: UUID, generation: UUID,
                                        fingerprint: String, data: Data) throws -> HistoryToken {
    let evidence = try PropertyListDecoder().decode(WorkHistoryEvidence.self, from: data)
    let token = HistoryToken(scope: scope, generation: generation, sequence: evidence.sequence, command: command)
    guard evidence.generation == generation, fingerprint == receiptFingerprint(token),
      !evidence.effects.isEmpty, Set(evidence.effects.map(\.member)).count == evidence.effects.count
    else { throw WorkHistoryError.invalidPackage }
    return token
  }

  private nonisolated static func receiptFingerprint(_ token: HistoryToken) -> String {
    token.scope.uuidString + ":" + token.generation.uuidString + ":" + String(token.sequence)
  }
}
