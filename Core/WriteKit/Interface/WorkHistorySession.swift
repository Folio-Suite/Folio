// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import FolioKit
import Foundation
import UndoKit

/// A host validation or lifecycle failure. Existing content and history remain available for recovery.
public enum WorkHistoryError: Error, LocalizedError {
  /// Lifecycle and validation failures: `busy` requires settlement or recovery;
  /// `rejected` refuses semantic application; `resourceHistoryRequired` routes
  /// direct resource edits through a session; `invalidPackage` rejects history
  /// evidence or structure; `closed` refuses a previously closed session.
  case busy, rejected, resourceHistoryRequired, invalidPackage, closed
  /// Opening would require migration of an earlier Work history format.
  case unsupportedHistory

  /// Localized explanation suitable for host error presentation, resolved from WriteKit's bundle.
  public var errorDescription: String? {
    switch self {
    case .busy:
      return NSLocalizedString(
        "work-history.busy", tableName: nil, bundle: WorkStore.bundle,
        value: "Wait for the current edit or history recovery to finish, then try again.",
        comment: "Work save or history operation cannot run while edits are unsettled.")
    case .rejected:
      return NSLocalizedString(
        "work-history.rejected", tableName: nil, bundle: WorkStore.bundle,
        value: "This history operation could not be applied to the current Work.",
        comment: "A history operation failed semantic validation without changing the Work.")
    case .resourceHistoryRequired:
      return NSLocalizedString(
        "work-history.resources-unsupported", tableName: nil, bundle: WorkStore.bundle,
        value: "Use the Work’s history session to import or remove resources.",
        comment: "Direct synchronous resource edits must use the asynchronous history session.")
    case .unsupportedHistory:
      return NSLocalizedString(
        "work-history.unsupported-format", tableName: nil, bundle: WorkStore.bundle,
        value: "This Work uses an earlier history format that Write cannot open. The original Work is unchanged.",
        comment: "This version of Write does not migrate earlier history formats.")
    case .invalidPackage:
      return NSLocalizedString(
        "work-history.invalid-package", tableName: nil, bundle: WorkStore.bundle,
        value: "This Work’s history is missing, damaged, or unsupported.",
        comment: "History package validation failed; existing bytes are preserved.")
    case .closed:
      return NSLocalizedString(
        "work-history.closed", tableName: nil, bundle: WorkStore.bundle,
        value: "This Work’s history session has closed.",
        comment: "Operation attempted after explicitly closing history.")
    }
  }
}

/// A bounded presentation row; obtaining rows does not reconstruct historical Manuscripts.
public struct WorkCheckpoint: Identifiable, Sendable {
  /// History checkpoint identity used for restoration; distinct from a Content Unit identity.
  public let id: UUID
  /// Host-supplied checkpoint name, or an empty string when no name was stored.
  public let name: String
  /// Time the history engine recorded the checkpoint, not the later document-save time.
  public let recordedAt: Date
}

struct WorkHistoryRegistration: Codable {
  let version: Int
  let work: String
  let scope: UUID
  let workingIdentity: UUID
}

/// Work's adapter for durable Manuscript and resource edits. Settle provisional editing before submission.
/// Resource bytes are retained separately from current membership for Undo and checkpoint restoration.
/// Calls and callbacks are main-actor isolated. A failed submission may require ``reconcile()`` before editing resumes.
///
/// Obtain a session through ``Work/enableHistory()`` or ``Work/history``. Keep
/// the Work alive: it retains the session, but the session references it weakly.
/// Serialize host submissions to preserve intended edit order. Before saving,
/// settle native input, await outstanding commands, and check ``canSave``.
@MainActor public final class WorkHistorySession {
  static let family = "app.foliosuite.work.edits"
  weak var work: Work?
  var directory: URL
  var recoveryCopy: WorkRecoveryCopy?
  #if DEBUG
  enum InterruptionPoint: String { case beforeHostSave, afterHostSave }
  var interruptionProbe: ((InterruptionPoint) -> Void)?
  #endif
  let registration: WorkHistoryRegistration
  let openMode: HistoryOpenMode
  var revision: Int64 = 0
  var committed: Manuscript
  var committedResources: [WorkResource]
  var committedState: WorkHistoryState {
    WorkHistoryState(manuscript: committed, resources: committedResources)
  }
  var writer: WorkHistoryWriter?
  var opening: Task<WorkHistoryWriter, Error>?
  var advanced: HistorySessionAdvanced? { writer?.session.advanced }
  var closed = false
  enum OmissionFinalizationPhase { case none, publishing, retireGeneration, stripReceipts }
  var omissionPhase: OmissionFinalizationPhase = .none
  var omissionPending: Bool { omissionPhase != .none }
  var omissionPublication: UUID?
  var omissionManuscript: Manuscript?
  private var projectedAvailability: HistorySnapshot?
  private var projectedSessionVersion: Int64?

  /// Called after coherent availability changes. Refresh views without creating another edit.
  /// The session retains this main-actor closure; capture a retaining host weakly.
  /// Notifications can occur during an operation and do not by themselves prove acceptance.
  public var didChange: (() -> Void)?
  /// The last host-accepted state, distinct from provisional native input.
  public var committedManuscript: Manuscript { committed }
  /// Token to retry finalization after a successfully published omission.
  /// Cancel it only while publication has not succeeded.
  public var pendingOmissionPublication: UUID? { omissionPublication }
  /// Whether the projected session snapshot currently offers Undo.
  /// This is presentation state, not a reservation; admission may change before a command runs.
  public var canUndo: Bool { availability.canUndo }
  /// Whether the projected session snapshot currently offers Redo.
  /// An omission publication fence suppresses both Undo and Redo.
  public var canRedo: Bool { availability.canRedo }
  /// The projected scope, generation, version, and eligibility used by native presentation.
  /// Includes session-level omission fences in addition to session availability.
  /// Before opening, commands are unavailable; the version advances when the
  /// projection or underlying session version changes.
  public var availability: HistorySnapshot {
    let source = writer?.session.snapshot
    let prior = projectedAvailability
    let candidate = HistorySnapshot(
      canUndo: !omissionPending && writer?.session.status.canUndo == true,
      canRedo: !omissionPending && writer?.session.status.canRedo == true,
      isSuspended: isSuspended,
      hasPending: isPending, scope: source?.scope, generation: source?.generation,
      version: prior?.version ?? 0)
    if let prior, projectedSessionVersion == source?.version, candidate == prior { return prior }
    let projection = HistorySnapshot(
      canUndo: candidate.canUndo, canRedo: candidate.canRedo,
      isSuspended: candidate.isSuspended, hasPending: candidate.hasPending,
      scope: candidate.scope, generation: candidate.generation,
      version: (prior?.version ?? -1) + 1)
    projectedAvailability = projection
    projectedSessionVersion = source?.version
    return projection
  }
  /// Whether asynchronous opening or a history command is pending.
  /// Provisional Work input alone is detected by ``canSave``, not this property.
  public var isPending: Bool {
    opening != nil || writer?.session.status.phase == .busy || writer?.session.snapshot.hasPending == true
  }
  /// Whether unresolved session evidence or an omission fence suspends history use.
  /// A suspended session requires reconciliation or completion of the publication boundary.
  public var isSuspended: Bool {
    let status = writer?.session.status
    return omissionPending || status?.phase == .suspended || status?.phase == .blocked ||
      status?.requiresDraftDecision == true
  }
  /// Whether the opened session is live, has no pending or suspended operation,
  /// and the Work's Manuscript and resources exactly match accepted state.
  /// Hosts must await opening and settle provisional input before ordinary saving.
  public var canSave: Bool { !omissionPending && isSettled }

  // Omission has its own publication fence, but requires the same coherent host pair.
  var isSettled: Bool {
    !closed && writer?.session.status.isEditingBlocked == false && !isPending &&
      work?.manuscript == committed && work?.resources == committedResources
  }

  var hostDirectory: URL { directory.appendingPathComponent("Host") }
  var hostStore: URL { hostDirectory.appendingPathComponent("Work.sqlite") }
  var historyStore: URL { directory.appendingPathComponent("History.sqlite") }

  init(work: Work, recovering copy: WorkRecoveryCopy, revision: Int64) {
    self.work = work
    self.revision = revision
    committed = work.manuscript
    committedResources = work.resources
    directory = copy.lease.data
    registration = copy.record.registration
    recoveryCopy = copy
    openMode = .existing
  }

  init(work: Work, packageURL: URL?, baseline: URL? = nil) throws {
    self.work = work
    committed = work.manuscript
    committedResources = work.resources
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "FolioHistory-" + UUID().uuidString)
    let setup = try Self.registrationSetup(packageURL: packageURL, workIdentifier: work.identifier)
    registration = setup.registration
    openMode = setup.mode
    try FileManager.default.createDirectory(at: hostDirectory, withIntermediateDirectories: true)
    do {
      if let packageURL {
        _ = try WorkStore.cloneOrCopy(
          packageURL.appendingPathComponent("Work.sqlite"), to: hostStore)
        _ = try work.resourceStore.write(to: hostDirectory)
        let source = packageURL.appendingPathComponent("History/History.sqlite")
        try WorkResourceStore.checkRegularFile(source)
        _ = try WorkStore.cloneOrCopy(source, to: historyStore)
      } else if let baseline {
        _ = try WorkStore.stageSave(
          workIdentifier: work.identifier, manuscript: committed,
          resources: work.resourceStore, from: baseline, to: hostDirectory)
      } else {
        _ = try WorkStore.stageSave(
          workIdentifier: work.identifier, manuscript: committed,
          resources: work.resourceStore, from: nil, to: hostDirectory)
      }
      revision = try WorkStore.readStore(at: hostStore).revision
    } catch {
      try? FileManager.default.removeItem(at: directory)
      throw error
    }
  }

}
