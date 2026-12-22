// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// The registration and both stores live under one private working identity.
/// A nil generation denotes a clean copy, before the first possible delivery.
struct WorkRecoveryRecord: Codable {
  let registration: WorkHistoryRegistration
  enum State: Codable { case clean, pending(UUID) }
  var state: State = .clean
  var generation: UUID? {
    if case .pending(let generation) = state { return generation }
    return nil
  }
  var name: String?
  var date = Date()
  var attempt = UUID()
}

/// Hold the directory itself across inspection, recovery and cleanup. A process
/// exit releases the lock even when neither AppKit nor UndoKit could close.
final class WorkRecoveryLease {
  let directory: URL
  private let descriptor: Int32
  var data: URL { directory.appendingPathComponent("Data", isDirectory: true) }
  private var manifest: URL { directory.appendingPathComponent("Copy.plist") }

  init?(_ directory: URL) throws {
    let handle = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard handle >= 0 else {
      if errno == ENOENT { return nil }
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    guard flock(handle, LOCK_EX | LOCK_NB) == 0 else {
      let error = errno
      close(handle)
      if error == EWOULDBLOCK { return nil }
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(error))
    }
    var info = stat()
    guard fstat(handle, &info) == 0, info.st_nlink > 0 else {
      close(handle)
      return nil
    }
    self.descriptor = handle
    self.directory = directory
  }

  deinit { close(descriptor) }

  func read() throws -> WorkRecoveryRecord {
    try WorkResourceStore.checkRegularFile(manifest)
    let size = try manifest.resourceValues(forKeys: [.fileSizeKey]).fileSize
    guard let size, size < 65_536 else { throw WorkHistoryError.invalidPackage }
    let record = try PropertyListDecoder().decode(WorkRecoveryRecord.self, from: Data(contentsOf: manifest))
    guard record.registration.version == 2,
      record.registration.workingIdentity.uuidString == directory.lastPathComponent
    else { throw WorkHistoryError.invalidPackage }
    return record
  }

  func write(_ record: WorkRecoveryRecord) throws {
    let bytes = try PropertyListEncoder().encode(record)
    guard bytes.count < 65_536 else { throw WorkHistoryError.invalidPackage }
    try bytes.write(to: manifest, options: .atomic)
  }

  func remove() throws {
    // Retire the entire pair from discovery before recursive deletion.
    let retired = directory.deletingLastPathComponent().appendingPathComponent(".removed-" + UUID().uuidString)
    try FileManager.default.moveItem(at: directory, to: retired)
    try FileManager.default.removeItem(at: retired)
  }
}

@MainActor final class WorkRecoveryCopy {
  let lease: WorkRecoveryLease
  private(set) var record: WorkRecoveryRecord
  private(set) var saveMarker = UUID()
  private(set) var needsResolution: Bool

  init(lease: WorkRecoveryLease, record: WorkRecoveryRecord, recovering: Bool) {
    self.lease = lease
    self.record = record
    needsResolution = recovering
  }

  /// Persist intent before admitting the first mutation, never after acceptance.
  func beginChange(generation: UUID?) throws {
    guard let generation else { throw WorkHistoryError.busy }
    saveMarker = UUID()
    guard record.generation != generation else { return }
    var changed = record
    changed.state = .pending(generation)
    changed.date = Date()
    changed.attempt = UUID()
    try lease.write(changed)
    record = changed
  }

  func renew() throws {
    var changed = record
    changed.attempt = UUID()
    try lease.write(changed)
    record = changed
  }

  func published(_ marker: UUID, name: String?) throws {
    guard marker == saveMarker else { return }
    var clean = record
    clean.state = .clean
    clean.name = name
    try lease.write(clean)
    record = clean
    needsResolution = false
  }
}
