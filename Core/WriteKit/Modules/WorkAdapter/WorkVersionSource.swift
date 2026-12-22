// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import UndoKit

/// Short-lived identity of the files in a validated package. Resource contents
/// are separately verified and captured by WorkResourceStore during the read.
struct WorkVersionSource {
  private struct Stamp: Equatable {
    let file: UInt64
    let size: UInt64
    let modified: Date

    init(_ url: URL) throws {
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      guard let file = attributes[.systemFileNumber] as? NSNumber,
        let size = attributes[.size] as? NSNumber,
        let modified = attributes[.modificationDate] as? Date,
        let type = attributes[.type] as? FileAttributeType, type == .typeDirectory || type == .typeRegular
      else { throw WorkHistoryError.invalidPackage }
      self.file = file.uint64Value
      self.size = size.uint64Value
      self.modified = modified
    }
  }

  let url: URL
  private let files: [String: Stamp]

  @MainActor init(_ url: URL, work: Work) throws {
    self.url = url
    var paths = ["", "Work.sqlite", "Package.json", "Resources"]
    if work.history != nil {
      paths += ["History", "History/Registration.plist", "History/History.sqlite"]
    }
    paths += work.resourceStore.retainedResources.map { "Resources/" + $0.identifier.rawValue }
    files = try Self.stamps(at: url, paths: paths)
  }

  private static func stamps(at url: URL, paths: [String]) throws -> [String: Stamp] {
    var values = [String: Stamp]()
    for path in paths {
      values[path] = try Stamp(path.isEmpty ? url : url.appendingPathComponent(path))
    }
    return values
  }

  func checkCurrent(at current: URL) throws {
    guard try Self.stamps(at: current, paths: Array(files.keys)) == files else { throw WorkHistoryError.busy }
  }

  // Use the selected authored state, including resource digests, for stable
  // provenance. No provider path or machine-local file identifier is saved.
  // Use a custom UUID (version 8) with the version and variant bits reserved.
  static func origin(of state: WorkHistoryState) throws -> UUID {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let bytes = try encoder.encode(WorkHistoryStatePayload(state))
    var hash = Array(SHA256.hash(data: bytes).prefix(16))
    hash[6] = (hash[6] & 0x0F) | 0x80
    hash[8] = (hash[8] & 0x3F) | 0x80
    return hash.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
  }
}

extension WorkHistorySession {
  /// Validate a disposable source without delivering any of its pending work.
  /// Only a coherent, closed version can supply state to a different writer.
  func validateVersionSource() async throws {
    guard case .independentCopy(let original) = openMode else { throw WorkHistoryError.invalidPackage }
    let store = try await HistoryStore.open(
      at: historyStore, workingIdentity: original, mode: .existing, access: .readOnly)
    let scope: HistoryScopeInspection
    do {
      scope = try store.inspectScope(registration.scope)
    } catch {
      try? await store.close()
      throw error
    }
    try await store.close()
    guard !scope.isSuspended, scope.pendingRecoveryCount == 0 else { throw WorkHistoryError.busy }
    // Admission compares the exact accepted token set, including retired edits.
    let verifier = try await WorkHistoryWriter(self, validatingGeneration: scope.generation)
    let usable = !verifier.session.status.isEditingBlocked && !verifier.session.snapshot.hasPending
    try await verifier.close()
    guard usable else { throw WorkHistoryError.busy }
  }
}
