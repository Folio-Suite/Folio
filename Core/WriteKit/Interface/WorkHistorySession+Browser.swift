// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import FolioKit
import Foundation
import UndoKit

extension WorkHistorySession {
  /// Read a bounded page from this Work. Use the returned cursor for the next page.
  /// Throws if the session is closed, the limit is invalid or history cannot be read.
  public func checkpointPage(after cursor: Int64? = nil, limit: Int = 50) throws -> DocumentHistoryPage {
    guard !closed, let advanced, (1...100).contains(limit) else { throw WorkHistoryError.busy }
    let entries = try advanced.checkpoints(after: cursor, limit: limit)
    return DocumentHistoryPage(versions: entries.map {
      .init(id: $0.id, name: $0.name ?? "", recordedAt: $0.recordedAt)
    }, nextCursor: entries.count == limit ? entries.last?.sequence : nil)
  }

  func version(_ checkpointID: UUID?) throws -> WorkVersion {
    guard canSave, let advanced, let work else { throw WorkHistoryError.busy }
    guard let checkpointID else {
      return WorkVersion(checkpoint: nil, sequence: .max,
                         group: try advanced.readIdentity().latestGroupID, state: committedState)
    }
    guard let checkpoint = try advanced.checkpoint(id: checkpointID) else { throw WorkHistoryError.invalidPackage }
    let snapshot = try WorkHistoryAdapter.snapshot(checkpoint.state)
    let state = try snapshot.state()
    guard state.manuscript.identifier == committed.identifier else { throw WorkHistoryError.invalidPackage }
    try WorkStore.checkIdentifiers(workIdentifier: work.identifier, manuscript: state.manuscript)
    try work.resourceStore.validate(state.resources)
    return WorkVersion(checkpoint: checkpointID, sequence: checkpoint.info.sequence,
                       group: snapshot.group, state: state)
  }

  func preview(_ source: WorkVersion, selection: WorkRestoration) throws -> WorkPreview {
    guard canSave, let origin = source.checkpoint, let work else { throw WorkHistoryError.busy }
    let result = try selection.applying(source: source.state, to: committedState)
    try WorkStore.checkIdentifiers(workIdentifier: work.identifier, manuscript: result.manuscript)
    return WorkPreview(origin: origin, revision: revision, generation: availability.generation, result: result)
  }

  func restore(_ preview: WorkPreview) async throws {
    guard canSave, revision == preview.revision, availability.generation == preview.generation,
      let advanced, try advanced.checkpoint(id: preview.origin) != nil else { throw WorkHistoryError.busy }
    try await submit(state: preview.result, origin: preview.origin, preview: preview)
  }

  /// Only use ancestry proved by retained operations. A gap never prevents
  /// comparing complete snapshots, and never authorizes a replacement.
  func ancestry(from left: WorkVersion, to right: WorkVersion) throws -> ParagraphTrace {
    // Checkpoints are forward-only baselines. A checkpoint target would
    // read just that snapshot, skipping the structural edits in between.
    let reversed = left.sequence > right.sequence
    let (source, destination) = reversed ? (right, left) : (left, right)
    if source.group == destination.group && source.state == destination.state { return ParagraphTrace() }
    guard let writer, let checkpoint = source.checkpoint, let group = destination.group else {
      throw WorkHistoryError.invalidPackage
    }
    let advanced = writer.session.advanced
    let plan = try advanced.beginRecoveryPlan(from: .checkpoint(checkpoint), to: .group(group), using: .acceptedEffects)
    defer { advanced.releaseRecoveryPlan(plan) }
    var trace = ParagraphTrace()
    var copy = source.state
    var cursor: Int64?
    repeat {
      let page = try advanced.recoveryPage(plan, after: cursor, limit: 32)
      for step in page.steps {
        for offset in 0..<step.memberCount {
          let ordinal = plan.direction == .forward ? offset : step.memberCount - offset - 1
          let change = try writer.adapter.recoveryEffect(
            plan, groupID: step.groupID, ordinal: ordinal, from: advanced).effect
          copy = try change.applying(to: copy)
          for edit in change.edits { trace.accept(edit) }
        }
      }
      cursor = page.nextCursor
    } while cursor != nil
    guard copy == destination.state else { throw WorkHistoryError.invalidPackage }
    trace.finish(reversed: reversed)
    return trace
  }
}
