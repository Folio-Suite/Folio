// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

/// A validated selection for one settled Work and one point in its live history.
/// Dropping the selection cancels it. The selected package must remain accessible
/// and unchanged through admission. Selection does not edit or save either Work.
@MainActor public final class WorkVersionRestoration {
  /// Stable provenance derived from the selected Manuscript and resource membership.
  /// Equivalent authored states share an origin, independent of their file location.
  public var origin: UUID { preview.origin }
  fileprivate let identity: UUID
  fileprivate let source: WorkVersionSource
  fileprivate let preview: WorkPreview
  fileprivate let resources: WorkResourceStore

  fileprivate init(identity: UUID, source: WorkVersionSource, preview: WorkPreview, resources: WorkResourceStore) {
    self.identity = identity
    self.source = source
    self.preview = preview
    self.resources = resources
  }
}

extension WorkHistorySession {
  /// Capture a saved Work or native Document Version in isolation. The host
  /// settles all editors first and supplies its file presenter when applicable.
  /// Throws if the package belongs to another Work, has incomplete evidence,
  /// or the destination changes during validation.
  public func prepareVersionRestoration(
    from url: URL, filePresenter: NSFilePresenter? = nil
  ) async throws -> WorkVersionRestoration {
    try Task.checkCancellation()
    guard canSave, let work, let generation = availability.generation else { throw WorkHistoryError.busy }
    let expected = revision
    let (saved, capture) = try coordinatedVersionRead(at: url, presenter: filePresenter) { input in
      let saved = try Work(contentsOf: input)
      // Keep the disposable session available for asynchronous close on any capture failure.
      return (saved, Result { try WorkVersionSource(input, work: saved) })
    }
    let source: WorkVersionSource
    do {
      guard saved.identifier == work.identifier, saved.manuscriptIdentifier == committed.identifier else {
        throw WorkHistoryError.invalidPackage
      }
      source = try capture.get()
      try await saved.history?.validateVersionSource()
    } catch {
      try? await saved.history?.close()
      throw error
    }
    try await saved.history?.close()
    try Task.checkCancellation()
    guard canSave, revision == expected, availability.generation == generation else { throw WorkHistoryError.busy }
    let state = WorkHistoryState(manuscript: saved.manuscript, resources: saved.resources)
    let preview = WorkPreview(origin: try WorkVersionSource.origin(of: state), revision: expected,
                              generation: generation, result: state)
    return WorkVersionRestoration(identity: registration.workingIdentity, source: source,
                                  preview: preview, resources: saved.resourceStore)
  }

  /// Accept a prepared version as one undoable edit on the live writer.
  /// The caller serializes native commands and publishes the resulting Work
  /// through normal saves. A stale selection must be prepared again.
  public func restoreVersion(
    _ selection: WorkVersionRestoration, filePresenter: NSFilePresenter? = nil
  ) async throws {
    try Task.checkCancellation()
    let preview = selection.preview
    guard let work, selection.identity == registration.workingIdentity, canSave,
      revision == preview.revision, availability.generation == preview.generation
    else { throw WorkHistoryError.busy }
    try coordinatedVersionRead(at: selection.source.url, presenter: filePresenter) { input in
      try selection.source.checkCurrent(at: input)
    }
    try Task.checkCancellation()
    guard preview.result != committedState else { return }
    try work.resourceStore.retainForRestoration(from: selection.resources)
    try await submit(state: preview.result, origin: preview.origin, preview: preview)
  }

  private func coordinatedVersionRead<Value>(
    at url: URL, presenter: NSFilePresenter?, _ read: (URL) throws -> Value
  ) throws -> Value {
    guard url.isFileURL else { throw WorkHistoryError.invalidPackage }
    var result: Result<Value, Error>?
    var error: NSError?
    NSFileCoordinator(filePresenter: presenter).coordinate(
      readingItemAt: url, options: .withoutChanges, error: &error
    ) { input in
      result = Result { try read(input) }
    }
    if let error { throw error }
    guard let result else { throw WorkHistoryError.invalidPackage }
    return try result.get()
  }
}
