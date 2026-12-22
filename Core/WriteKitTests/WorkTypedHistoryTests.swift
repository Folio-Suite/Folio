// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import FolioKit
import Foundation
import UndoKit
@testable import WriteKit
import XCTest

@MainActor final class WorkTypedHistoryTests: XCTestCase {
  private func renamed(_ state: WorkHistoryState, to title: String) throws -> WorkHistoryState {
    let unit = try XCTUnwrap(state.manuscript.units.first)
    let renamed = try TextUnit(identifier: unit.identifier, title: title, paragraphs: unit.paragraphs)
    return WorkHistoryState(
      manuscript: try Manuscript(identifier: state.manuscript.identifier, units: [renamed]), resources: [])
  }

  func testTypedGroupReplaysInDeliveryOrderAndRetriesFromOneReceipt() async throws {
    let work = Work()
    let history = try work.enableHistory()
    let writer = try await history.ready()
    let reader = writer.session.advanced
    let initial = history.committedState
    let next = try renamed(initial, to: "First")
    let end = try renamed(initial, to: "Second")
    let checkpoint = UUID()
    _ = try reader.createCheckpoint(id: checkpoint, name: "Before",
      state: WorkHistoryAdapter.encodeState(initial), resources: [])
    let changes = [
      WorkHistoryCommand(WorkHistoryChange(before: initial, after: next, revision: 0)),
      WorkHistoryCommand(WorkHistoryChange(before: next, after: end, revision: 0)),
    ]
    let commands = try writer.commands()
    let result = await commands.submitGroup(changes)
    guard case .accepted(let receipt) = result else {
      XCTFail("Expected acceptance, got \(result)")
      return
    }
    XCTAssertEqual(work.manuscript, end.manuscript)
    let members = try replay(writer, from: checkpoint, to: receipt.groupID, states: [initial, next, end])
    // Simulate receipt lookup after a lost reply, with newer input waiting in the editor.
    history.committed = initial.manuscript
    work.manuscript = next.manuscript
    guard case .accepted(let effects) = await writer.adapter.outcome(for: receipt.token) else {
      XCTFail("No receipt")
      return
    }
    XCTAssertEqual(effects.map(\.memberID), members)
    XCTAssertEqual(history.committedState, end)
    XCTAssertEqual(work.manuscript, next.manuscript)
    let retry = await writer.adapter.apply(Array(zip(members, changes)), context: .init(token: receipt.token))
    guard case .accepted = retry else {
      XCTFail("Retry lost receipt")
      return
    }
    XCTAssertEqual(work.manuscript, next.manuscript)
    work.manuscript = end.manuscript
    let stale = await commands.submitGroup(changes)
    XCTAssertEqual(stale, .rejected)
    XCTAssertEqual(try WorkStore.readStore(at: history.hostStore).revision, 1)
    _ = await writer.session.undo()
    XCTAssertEqual(work.manuscript, initial.manuscript)
    _ = await writer.session.redo()
    XCTAssertEqual(work.manuscript, end.manuscript)
    try await history.close()
  }

  private func replay(
    _ writer: WorkHistoryWriter, from checkpoint: UUID, to group: UUID, states: [WorkHistoryState]
  ) throws -> [UUID] {
    let reader = writer.session.advanced
    let plan = try reader.beginRecoveryPlan(
      from: .checkpoint(checkpoint), to: .group(group), using: .acceptedEffects)
    defer { reader.releaseRecoveryPlan(plan) }
    var copy = states[0]
    var members: [UUID] = []
    for index in 0..<(states.count - 1) {
      let member = try writer.adapter.recoveryEffect(plan, groupID: group, ordinal: index, from: reader)
      members.append(member.memberID)
      copy = try member.effect.applying(to: copy)
      XCTAssertEqual(copy, states[index + 1])
    }
    return members
  }

  func testConcurrentOpeningSharesOneWriterAndPendingEditsBlockCapture() async throws {
    let work = Work()
    let history = try work.enableHistory()
    async let first = history.ready()
    async let second = history.ready()
    let (one, two) = try await (first, second)
    XCTAssertIdentical(one.session, two.session)
    var checkedPending = false
    history.didChange = { [weak history, weak work] in
      guard let history, let work, history.isPending, !checkedPending else { return }
      checkedPending = true
      XCTAssertFalse(history.canSave)
      do {
        _ = try work.fileWrapper()
        XCTFail("A pending command must block capture")
      } catch { XCTAssertEqual(error as? WorkHistoryError, .busy) }
    }
    try await history.submit(manuscript: renamed(history.committedState, to: "New").manuscript)
    XCTAssertTrue(checkedPending)
    try await history.settleEditing()
    XCTAssertNoThrow(try work.fileWrapper())
    try await history.close()
  }

  func testMalformedMemberCannotCommitAPartialGroup() async throws {
    let work = Work()
    let history = try work.enableHistory()
    let writer = try await history.ready()
    let initial = history.committedState
    let change = try WorkHistoryChange(before: initial, after: renamed(initial, to: "First"), revision: 0)
    let valid = try change.encodedMember()
    let invalid = HistoryPayload(family: valid.family, version: valid.version, data: Data([0xFF]))
    let command = HistoryCommand(fingerprint: Data([1]), members: [
      HistoryMember(payload: valid), HistoryMember(payload: invalid),
    ])
    let result = await writer.session.advanced.submit(command)
    guard case .failed(let failure) = result else {
      XCTFail("Expected codec failure, got \(result)")
      return
    }
    XCTAssertEqual(failure.cause, .compatibility)
    XCTAssertNil(try WorkStore.historyReceipt(at: history.hostStore, commandID: command.id))
    XCTAssertEqual(try WorkStore.readStore(at: history.hostStore).revision, 0)
    XCTAssertEqual(history.committedState, initial)
    XCTAssertEqual(writer.session.status.phase, .ready)
    try await history.close()
  }

  private struct PaddedEffect: Codable {
    let change: WorkHistoryChange
    let padding: Data
  }

  func testEachDirectionRejectsOversizedEncodedEffectsBeforeSaving() async throws {
    for oversizedUndo in [true, false] {
      let work = Work()
      work.manuscript = try renamed(.init(manuscript: work.manuscript, resources: []), to: "0").manuscript
      let history = try work.enableHistory()
      let adapter = WorkHistoryAdapter(session: history)
      let initial = history.committedState
      let next = try renamed(initial, to: "A")
      let end = try renamed(initial, to: "B")
      // Keep the commands small. Only one direction's combined encoded effects
      // exceed the active limit, while each individual member fits.
      let command = HistoryCodec<WorkHistoryCommand>(identifier: "test.command",
        encode: { try PropertyListEncoder().encode($0.change) },
        decode: { try WorkHistoryCommand(PropertyListDecoder().decode(WorkHistoryChange.self, from: $0)) })
      let effect = HistoryCodec<WorkHistoryChange>(identifier: "test.effect", encode: { change in
        guard case .rename(_, let old, let new) = change.edits.first else { throw WorkHistoryError.rejected }
        let padding = Data(count: (old > new) == oversizedUndo ? 2_500 : 0)
        return try PropertyListEncoder().encode(PaddedEffect(change: change, padding: padding))
      }, decode: { try PropertyListDecoder().decode(PaddedEffect.self, from: $0).change })
      let operation = try HistoryOperation(operation: WorkHistorySession.family, commandCodec: command,
        effectCodec: effect, handler: adapter, fingerprint: { try PropertyListEncoder().encode($0) })
      let sessions = HistorySessions()
      let session = await sessions.open(configuration: .init(historyURL: history.historyStore,
        scope: history.registration.scope, workingIdentity: history.registration.workingIdentity,
        mode: .create, limits: HistoryLimits(maxPayloadBytes: 4_096)), lease: adapter, operations: [operation.erased])
      let commands = try session.commands(for: operation)
      let result = await commands.submitGroup([
        WorkHistoryCommand(WorkHistoryChange(before: initial, after: next, revision: 0)),
        WorkHistoryCommand(WorkHistoryChange(before: next, after: end, revision: 0)),
      ])
      XCTAssertEqual(result, .rejected)
      XCTAssertEqual(try WorkStore.readStore(at: history.hostStore).revision, 0)
      XCTAssertEqual(work.manuscript, initial.manuscript)
      XCTAssertFalse(session.snapshot.canUndo)
      XCTAssertEqual(session.status.phase, .ready)
      await session.close()
      try await history.close()
    }
  }
}

// A version-1 member written by the original Work host. Exercise admission
// independently of the new registration and retain the compactness check.
extension WorkHistoryChange {
  @MainActor func encodedMember() throws -> HistoryPayload {
    HistoryPayload(family: WorkHistorySession.family, version: 1,
      data: try WorkHistoryEncoding.encode(PropertyListEncoder().encode(self),
        codec: "app.foliosuite.work.content.change.plist.binary"))
  }
}
