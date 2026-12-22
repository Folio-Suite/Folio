// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

/// One interrupted private copy. The identity belongs to this copy, even when
/// several copies share a Work identifier or the same original filename.
public struct InterruptedWork: Identifiable, Sendable {
  /// Unique working identity. This is never the original document URL.
  public let id: UUID
  /// The last saved filename, if known. Untitled Works have no filename.
  public let name: String?
  /// When this interval of unsaved changes began.
  public let date: Date
  fileprivate let attempt: UUID
}

/// Discovery and exclusive recovery of WriteKit's private host and History pairs.
/// Use a single app-owned, persistent local directory, outside all document packages.
/// Recovered Works belong in new, unsaved documents. Never infer a save URL from a display name.
@MainActor public struct WorkRecoveryStore {
  private let directory: URL

  /// Select a dedicated directory for this host. Tests should use an isolated directory.
  public init(directory: URL) {
    self.directory = directory.standardizedFileURL
  }

  private func prepareDirectory() throws {
    guard directory.isFileURL else { throw WorkHistoryError.invalidPackage }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try Self.checkDirectory(directory)
  }

  private static func checkDirectory(_ url: URL) throws {
    let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard values.isDirectory == true, values.isSymbolicLink != true else { throw WorkHistoryError.invalidPackage }
  }

  /// Enroll a new or opened Work before its first reconciliation. Additional
  /// windows reuse the existing lease. Failure must prevent editing.
  @discardableResult public func track(_ work: Work, named name: String?) throws -> WorkHistorySession {
    let history = try work.enableHistory()
    guard !history.closed else { throw WorkHistoryError.closed }
    if let copy = history.recoveryCopy {
      guard copy.lease.directory.deletingLastPathComponent().standardizedFileURL.path == directory.path
      else { throw WorkHistoryError.busy }
      return history
    }
    guard history.writer == nil, history.opening == nil else { throw WorkHistoryError.busy }
    try prepareDirectory()
    let registration = history.registration
    let url = directory.appendingPathComponent(registration.workingIdentity.uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    guard let lease = try WorkRecoveryLease(url) else { throw WorkHistoryError.busy }
    let record = WorkRecoveryRecord(registration: registration, name: name)
    do {
      try lease.write(record)
      try FileManager.default.moveItem(at: history.directory, to: lease.data)
    } catch {
      try? lease.remove()
      throw error
    }
    history.directory = lease.data
    history.recoveryCopy = WorkRecoveryCopy(lease: lease, record: record, recovering: false)
    return history
  }

  /// List interrupted copies without opening their databases. Active writers
  /// are excluded. Leaving a choice for later does not consume it.
  public func interruptedWorks() throws -> [InterruptedWork] {
    try prepareDirectory()
    let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    var copies: [InterruptedWork] = []
    for url in urls {
      guard let id = UUID(uuidString: url.lastPathComponent), id.uuidString == url.lastPathComponent,
        (try? Self.checkDirectory(url)) != nil, let lease = try WorkRecoveryLease(url) else { continue }
      // A malformed record must neither hide other Works nor authorize deletion.
      guard let record = try? lease.read() else { continue }
      if record.generation == nil {
        try lease.remove()
        continue
      }
      copies.append(InterruptedWork(id: id, name: record.name, date: record.date, attempt: record.attempt))
    }
    return copies.sorted { $0.date > $1.date }
  }

  private func acquire(_ copy: InterruptedWork) throws -> WorkRecoveryCopy {
    try Self.checkDirectory(directory)
    let url = directory.appendingPathComponent(copy.id.uuidString, isDirectory: true)
    guard let lease = try WorkRecoveryLease(url) else { throw WorkHistoryError.busy }
    let record = try lease.read()
    guard record.generation != nil, record.attempt == copy.attempt else { throw WorkHistoryError.busy }
    return WorkRecoveryCopy(lease: lease, record: record, recovering: true)
  }

  /// Reopen the same working identity. No Work escapes until pending delivery
  /// has been reconciled and all host evidence and resource bytes validated.
  /// Failed recovery retains the pair and releases the claim for retry.
  public func recover(_ copy: InterruptedWork) async throws -> Work {
    try Task.checkCancellation()
    let recovery = try acquire(copy)
    let data = recovery.lease.data
    try Self.checkDirectory(data)
    let names = try FileManager.default.contentsOfDirectory(atPath: data.path)
    guard names.contains("History.sqlite") else { throw WorkHistoryError.invalidPackage }
    for name in names where name.hasPrefix("History.sqlite") {
      try WorkResourceStore.checkRegularFile(data.appendingPathComponent(name))
    }
    let host = data.appendingPathComponent("Host", isDirectory: true)
    let opened = try WorkStore.openPackage(at: host, recovering: true)
    guard opened.snapshot.identifier.rawValue == recovery.record.registration.work else {
      throw WorkHistoryError.invalidPackage
    }
    let work = Work(recovering: recovery, snapshot: opened.snapshot, resources: opened.resources)
    guard let history = work.history else { throw WorkHistoryError.invalidPackage }
    do {
      try await history.reconcile()
      try await history.settleEditing()
      try Task.checkCancellation()
      try recovery.renew()
      return work
    } catch {
      try? await history.close()
      throw error
    }
  }

  /// Permanently discard only the exact, inactive copy the author confirmed.
  /// A stale choice cannot discard a copy another process has since recovered.
  public func discard(_ copy: InterruptedWork) throws {
    let recovery = try acquire(copy)
    try recovery.lease.remove()
  }
}

extension WorkHistorySession {
  /// Capture after settling edits and before asking the document host to save.
  /// A later mutation invalidates this marker even during an asynchronous save.
  public var recoverySaveMarker: UUID? { recoveryCopy?.saveMarker }

  /// Call only after successful native publication, never after staging or Save a Copy.
  /// A failed update leaves the private copy discoverable.
  public func didPublishRecoverySave(_ marker: UUID?, named name: String?) throws {
    guard let marker, canSave else { return }
    try recoveryCopy?.published(marker, name: name)
  }

  func beginRecoverableChange() throws {
    try recoveryCopy?.beginChange(generation: writer?.session.snapshot.generation)
  }
}
