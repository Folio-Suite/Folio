// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import FolioKit
import Foundation
import UndoKit

extension WorkHistorySession {
  static func registrationSetup(
    packageURL: URL?, workIdentifier: FolioIdentifier
  ) throws -> (registration: WorkHistoryRegistration, mode: HistoryOpenMode) {
    guard let packageURL else {
      return (
        WorkHistoryRegistration(
          version: 2, work: workIdentifier.rawValue,
          scope: UUID(), workingIdentity: UUID()),
        .create)
    }
    let history = packageURL.appendingPathComponent("History")
    let values = try history.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard values.isDirectory == true, values.isSymbolicLink != true,
      Set(try FileManager.default.contentsOfDirectory(atPath: history.path)) == [
        "Registration.plist", "History.sqlite",
      ]
    else {
      throw WorkHistoryError.invalidPackage
    }
    let registrationURL = history.appendingPathComponent("Registration.plist")
    try WorkResourceStore.checkRegularFile(registrationURL)
    guard
      (try registrationURL.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? Int.max < 65_536
    else {
      throw WorkHistoryError.invalidPackage
    }
    let saved = try PropertyListDecoder().decode(
      WorkHistoryRegistration.self, from: Data(contentsOf: registrationURL))
    guard saved.version == 2, saved.work == workIdentifier.rawValue else {
      throw WorkHistoryError.invalidPackage
    }
    return (
      WorkHistoryRegistration(
        version: 2, work: saved.work, scope: saved.scope, workingIdentity: UUID()),
      .independentCopy(sourceWorkingIdentity: saved.workingIdentity))
  }

  /// Reconcile any delivered command from durable host receipts before enabling Undo/Redo.
  /// Opens the session on demand and refreshes availability without replaying an
  /// already accepted authored edit. Reconciliation may recover accepted state.
  /// - Throws: Opening or recovery errors, or ``WorkHistoryError/busy`` while
  ///   an omission fence or unresolved evidence still prevents progress.
  public func reconcile() async throws {
    guard !omissionPending else { throw WorkHistoryError.busy }
    let session = try await ready().session
    if let result = await session.reconcile() { try finish(result) }
    if isSuspended { throw WorkHistoryError.busy }
    didChange?()
  }

  func ready() async throws -> WorkHistoryWriter {
    guard !closed else { throw WorkHistoryError.closed }
    if let writer { return writer }
    // Publish one registration before resuming any concurrent window waiting for it.
    if let opening { return try await opening.value }
    let task = Task { @MainActor in
      defer { opening = nil }
      let opened = try await WorkHistoryWriter(self)
      writer = opened
      return opened
    }
    opening = task
    return try await task.value
  }

  /// Drain the shared History Session after all windows have settled native input.
  /// Throws if any pending or unresolved edit still prevents a coherent save.
  public func settleEditing() async throws {
    guard !omissionPending else { throw WorkHistoryError.busy }
    let session = try await ready().session
    try finish(await session.settleEditing())
    guard canSave else { throw WorkHistoryError.busy }
  }

  /// Submit a complete settled Manuscript edit. Known no-ops create no transaction.
  /// - Parameter manuscript: Proposed snapshot with the accepted Manuscript identity.
  /// - Throws: Semantic rejection, lifecycle or storage errors, or unresolved delivery.
  ///
  /// Current accepted resource membership is preserved. Await submissions in
  /// intended host order; concurrent independent proposals cannot infer each
  /// other's prior state. On unresolved failure, fence new edits and reconcile
  /// before resuming; a thrown error is not proof that no durable effect occurred.
  public func submit(manuscript: Manuscript) async throws {
    try await submit(manuscript: manuscript, origin: nil)
  }

  func submit(manuscript: Manuscript, origin: UUID?) async throws {
    try await submit(state: WorkHistoryState(manuscript: manuscript, resources: committedResources),
                     origin: origin)
  }

  func submit(state: WorkHistoryState, origin: UUID?, preview: WorkPreview? = nil) async throws {
    guard !omissionPending else { throw WorkHistoryError.busy }
    let writer = try await ready()
    if let preview {
      guard canSave, preview.revision == revision, preview.generation == writer.session.snapshot.generation
      else { throw WorkHistoryError.busy }
    }
    guard state.manuscript.identifier == committed.identifier else { throw WorkHistoryError.rejected }
    guard state != committedState else { return }
    let change = WorkHistoryChange(before: committedState, after: state, revision: revision)
    let commands = try writer.commands()
    try beginRecoverableChange()
    try finish(await commands.submit(WorkHistoryCommand(change, origin: origin)))
  }

  /// Request one durable Undo operation in the current history generation.
  /// Settle and submit native input first; this method does not settle editor state.
  /// - Throws: Unavailable or rejected admission, unresolved delivery, opening errors,
  ///   or ``WorkHistoryError/busy`` during omission publication.
  /// Refresh editor presentation from accepted Work state after successful completion.
  public func undo() async throws {
    guard !omissionPending else { throw WorkHistoryError.busy }
    let session = try await ready().session
    try beginRecoverableChange()
    try finish(await session.undo())
  }
  /// Request one durable Redo operation in the current history generation.
  /// Settle and submit native input first; refresh editor presentation after completion.
  /// - Throws: Unavailable or rejected admission, unresolved delivery, opening errors,
  ///   or ``WorkHistoryError/busy`` during omission publication.
  public func redo() async throws {
    guard !omissionPending else { throw WorkHistoryError.busy }
    let session = try await ready().session
    try beginRecoverableChange()
    try finish(await session.redo())
  }

  /// Select whether new ordinary edits are retained. Re-enabling saves a
  /// coherent Work baseline and cannot reconstruct edits made while Off.
  /// Off preserves Undo in this open session; the first accepted Off edit cuts
  /// continuity to older Undo. Checkpoints remain independently recoverable.
  /// - Parameter mode: Recording policy for future ordinary edits.
  /// - Throws: ``WorkHistoryError/busy`` unless current input is fully accepted,
  ///   or opening, encoding, or history-storage errors.
  public func setRecording(_ mode: HistoryRecordingMode) async throws {
    let advanced = try await ready().session.advanced
    guard canSave else { throw WorkHistoryError.busy }
    try beginRecoverableChange()
    if mode == .on {
      _ = try advanced.setRecording(.on,
        baseline: try WorkHistoryAdapter.encodeState(committedState),
        resources: resourceReferences(committedResources))
    } else {
      try advanced.setRecording(.off)
    }
    didChange?()
  }

  /// Fence edits while the host publishes an omission of this coherent Work.
  /// Call after settling native input and before staging or safe replacement.
  /// The returned token identifies the save attempt and its later completion.
  /// - Returns: Token for cancellation or post-publication completion.
  /// - Throws: ``WorkHistoryError/busy`` unless ``canSave`` is true.
  public func beginOmissionPublication() throws -> UUID {
    guard canSave else { throw WorkHistoryError.busy }
    let token = UUID()
    omissionPublication = token
    omissionManuscript = committed
    omissionPhase = .publishing
    didChange?()
    return token
  }

  /// Release a publication fence after staging or safe replacement failed.
  /// Live Undo and retained history then become available again.
  /// - Parameter token: Token returned by ``beginOmissionPublication()`` for the failed attempt.
  /// - Throws: ``WorkHistoryError/busy`` for a different token or once finalization has begun.
  /// Never cancel after the history-free artifact has been successfully published.
  public func cancelOmissionPublication(_ token: UUID) throws {
    guard omissionPhase == .publishing, omissionPublication == token else {
      throw WorkHistoryError.busy
    }
    omissionPhase = .none
    omissionPublication = nil
    omissionManuscript = nil
    didChange?()
  }

  /// Call only after a staged omission has replaced the saved Document.
  /// A failed publication must leave this session and its retained history intact.
  /// A post-publication failure is reported as such; the published package stays
  /// history-free. Retry this call if generation retirement or host-receipt
  /// cleanup fails; new edits and saves remain blocked until both succeed.
  /// - Parameter token: The successfully published attempt's omission token.
  /// - Throws: A mismatched or unavailable publication state, history-reset
  ///   errors, or receipt-cleanup errors. The token remains available for retry.
  public func completeOmissionAfterSave(_ token: UUID) throws {
    guard let advanced else { throw WorkHistoryError.busy }
    guard omissionPublication == token, omissionManuscript == committed else {
      throw WorkHistoryError.busy
    }
    if omissionPhase == .publishing {
      omissionPhase = .retireGeneration
      didChange?()
    }
    if omissionPhase == .retireGeneration {
      let baseline = try WorkHistoryAdapter.encodeState(committedState)
      _ = try advanced.clearHistory(adopting: baseline, resources: resourceReferences(committedResources))
      omissionPhase = .stripReceipts
      didChange?()
    }
    try WorkStore.stripHistoryReceipts(at: hostStore)
    omissionPhase = .none
    omissionPublication = nil
    omissionManuscript = nil
    didChange?()
  }

  /// Retry host-receipt cleanup after an explicit unresolved reset failed late.
  /// - Throws: ``WorkHistoryError/busy`` outside that reset-cleanup phase, or
  ///   persistence errors. On success new edits and saves are unfenced.
  /// For a published omission, retry ``completeOmissionAfterSave(_:)`` instead.
  public func retryResetReceiptCleanup() throws {
    guard omissionPhase == .stripReceipts, omissionPublication == nil else {
      throw WorkHistoryError.busy
    }
    try WorkStore.stripHistoryReceipts(at: hostStore)
    omissionPhase = .none
    didChange?()
  }

  /// Acknowledge irrecoverable history continuity after the host has verified its
  /// coherent current Manuscript. The failed history store is copied to an absent
  /// quarantine URL before a new generation is installed. A post-reset receipt
  /// cleanup failure blocks saves; retry ``retryResetReceiptCleanup()`` to finish it.
  /// - Parameters:
  ///   - manuscript: Host-verified coherent snapshot matching the private host store.
  ///   - destination: Absent local URL for quarantining failed history evidence.
  /// - Returns: Identity of the newly adopted history generation.
  /// - Throws: Busy or incompatible state, invalid resource evidence, quarantine,
  ///   reset, or cleanup errors. This explicitly retires old Undo continuity.
  @discardableResult public func resetUnresolvedHistory(
    adopting manuscript: Manuscript, quarantineAt destination: URL
  ) throws -> UUID {
    guard !closed, !omissionPending, let advanced, let work,
      manuscript.identifier == committed.identifier,
      try WorkStore.readStore(at: hostStore).manuscript == manuscript else {
      throw WorkHistoryError.busy
    }
    guard let resources = try WorkStore.readStore(at: hostStore).resourceMembership else {
      throw WorkHistoryError.invalidPackage
    }
    try work.resourceStore.validate(resources)
    let baseline = try WorkHistoryAdapter.encodeState(
      WorkHistoryState(manuscript: manuscript, resources: resources))
    let generation = try advanced.resetUnresolvedHistory(
      adopting: baseline, resources: resourceReferences(resources), quarantineAt: destination)
    committed = manuscript
    committedResources = resources
    work.resourceStore.adoptValidated(resources)
    work.manuscript = manuscript
    omissionPhase = .stripReceipts
    didChange?()
    try WorkStore.stripHistoryReceipts(at: hostStore)
    omissionPhase = .none
    didChange?()
    return generation
  }

  func finish(_ result: HistorySubmissionResult) throws {
    didChange?()
    switch result {
    case .accepted, .noChange: break
    case .rejected: throw WorkHistoryError.rejected
    case .unexecuted(let failure), .failed(let failure), .unresolved(let failure): throw failure
    @unknown default: throw WorkHistoryError.busy
    }
  }

  /// Capture a recoverable Manuscript and its current resource membership.
  /// The document host must save successfully before announcing a saved checkpoint.
  /// - Parameter name: User-facing label retained with the checkpoint.
  /// - Returns: Checkpoint identity for later restoration.
  /// - Throws: Busy/unsettled state, or opening, encoding, or history-storage errors.
  /// Capturing a checkpoint does not mark the host document saved.
  public func createCheckpoint(name: String) async throws -> UUID {
    let retention = try await ready().session.advanced
    guard canSave else { throw WorkHistoryError.busy }
    let id = UUID()
    try beginRecoverableChange()
    _ = try retention.createCheckpoint(
      id: id, name: name,
      state: try WorkHistoryAdapter.encodeState(committedState, group: retention.readIdentity().latestGroupID),
      resources: resourceReferences(committedResources))
    didChange?()
    return id
  }

  /// Restore through a new undoable edit; the displaced continuation remains in history.
  /// - Parameter checkpointID: Identity returned by ``createCheckpoint(name:)`` or ``checkpoints(limit:)``.
  /// - Throws: ``WorkHistoryError/invalidPackage`` for an absent checkpoint,
  ///   decoding, resource validation, admission, or transaction errors.
  ///
  /// Settle native input first. Restoring the current accepted state is a no-op.
  /// Refresh native editors after acceptance; the operation does not save the document.
  public func restore(checkpointID: UUID) async throws {
    let history = try await ready().session.advanced
    guard let checkpoint = try history.checkpoint(id: checkpointID) else {
      throw WorkHistoryError.invalidPackage
    }
    try await submit(
      state: try WorkHistoryAdapter.decodeState(checkpoint.state),
      origin: checkpointID)
  }

  /// Fetch at most one bounded page of checkpoint metadata for a host presentation.
  /// - Parameter limit: Maximum row count in `1...100`, the session's current read-page limit.
  /// - Returns: The earliest checkpoints in ascending history sequence, or an
  ///   empty array before the session opens. This interface has no paging cursor.
  /// - Throws: Query-limit or storage errors from an opened history session.
  /// Does not reconstruct historical content or open the session on demand.
  public func checkpoints(limit: Int = 100) throws -> [WorkCheckpoint] {
    guard let advanced else { return [] }
    return try advanced.checkpoints(after: nil, limit: limit).map {
      WorkCheckpoint(id: $0.id, name: $0.name ?? "", recordedAt: $0.recordedAt)
    }
  }

  /// Finish delivered work and release ownership. No further operations are accepted by this session.
  /// Tracked, unpublished changes remain discoverable on ordinary teardown.
  /// The Work’s saved package is untouched. Suspended evidence is always retained.
  /// - Parameter discardingUnsavedChanges: Set only for an authorized native document close.
  ///   Recovered copies still require publication or explicit discard through the recovery store.
  /// - Throws: Opening or session-close errors. On failure the session is not marked closed.
  public func close(discardingUnsavedChanges: Bool = false) async throws {
    guard !closed else { return }
    if let opening { _ = try await opening.value }
    // Closing detaches the engine. Its final snapshot can no longer tell us
    // whether the private copy had unresolved evidence or an in-flight delivery.
    let preserveRecovery = isSuspended || isPending
    try await writer?.close()
    guard !closed else { return }
    closed = true
    if let copy = recoveryCopy {
      let resolved = copy.record.generation == nil || (discardingUnsavedChanges && !copy.needsResolution)
      if !preserveRecovery && resolved { try? copy.lease.remove() }
      recoveryCopy = nil
    } else if !preserveRecovery {
      try? FileManager.default.removeItem(at: directory)
    }
  }

  func stageSave(resources: WorkResourceStore, to destination: URL,
                 omittingHistory: Bool = false) throws -> WorkSaveReport {
    guard isSettled, let work, let writer else { throw WorkHistoryError.busy }

    func stageHost() throws -> WorkSaveReport {
      try WorkStore.stageSave(
        workIdentifier: work.identifier, manuscript: committed,
        resources: resources, from: hostDirectory, to: destination,
        omitHistoryReceipts: omittingHistory)
    }
    if omittingHistory {
      guard omissionPhase == .publishing, omissionManuscript == committed else { throw WorkHistoryError.busy }
      return try stageHost()
    }
    guard !omissionPending else { throw WorkHistoryError.busy }

    // The destination must still be empty when WorkStore validates it. Create the
    // History directory inside the callback and let UndoKit write History.sqlite last.
    let history = destination.appendingPathComponent("History")
    var report: WorkSaveReport?
    try writer.session.advanced.withSynchronousCoordinatedCopy(
      to: history.appendingPathComponent("History.sqlite")
    ) { _ in
      report = try stageHost()
      try FileManager.default.createDirectory(at: history, withIntermediateDirectories: false)
      let encoder = PropertyListEncoder()
      encoder.outputFormat = .xml
      try encoder.encode(registration).write(
        to: history.appendingPathComponent("Registration.plist"), options: .atomic)
      try WorkResourceStore.markHistory(in: destination)
    }
    guard let report else { throw WorkHistoryError.busy }
    return report
  }
}
