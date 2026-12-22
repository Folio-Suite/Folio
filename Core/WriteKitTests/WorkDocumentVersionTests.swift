// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import FolioKit
import Foundation
@testable import WriteKit
import XCTest

@MainActor final class WorkDocumentVersionTests: XCTestCase {
  private func root() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    addTeardownBlock { try FileManager.default.removeItem(at: url) }
    return url
  }

  private func rename(_ history: WorkHistorySession, to title: String) async throws {
    let manuscript = history.committedManuscript
    let first = manuscript.units[0]
    let unit = try TextUnit(identifier: first.identifier, title: title, paragraphs: first.paragraphs)
    try await history.submit(manuscript: Manuscript(identifier: manuscript.identifier, units: [unit]))
  }

  func testRestorationImportsMissingResourcesInOneEditAndKeepsBothSidesAfterReopen() async throws {
    let folder = try root()
    let url = folder.appendingPathComponent("Version.flwrbundle")
    let asset = folder.appendingPathComponent("Photo.bin")
    let earlier = Data("Earlier".utf8)
    let later = Data("Later".utf8)
    let work = Work()
    let source = try Work(fileWrapper: work.fileWrapper())
    let saved = try source.enableHistory()
    try await rename(saved, to: "Earlier")
    try earlier.write(to: asset)
    let oldID = try await saved.importResource(from: asset)
    try source.fileWrapper().write(to: url, options: .atomic, originalContentsURL: nil)
    try await saved.close()

    let history = try work.enableHistory()
    try await rename(history, to: "Later")
    try later.write(to: asset)
    let newID = try await history.importResource(from: asset)
    try FileManager.default.removeItem(at: asset)
    let displaced = work.manuscript
    let position = history.availability
    let revision = history.revision
    let version = try await history.prepareVersionRestoration(from: url)
    XCTAssertEqual(position, history.availability)
    XCTAssertEqual(work.resources.map(\.identifier), [newID])
    XCTAssertEqual(work.manuscript, displaced)
    try await history.restoreVersion(version)
    XCTAssertEqual(history.revision, revision + 1)
    XCTAssertEqual(work.manuscript, source.manuscript)
    XCTAssertEqual(work.resources.map(\.identifier), [oldID])
    XCTAssertEqual(try history.advanced?.historyPage(limit: 10).last?.restorationOrigin, version.origin)
    let reopened = try Work(fileWrapper: work.fileWrapper())
    try await history.close()
    try FileManager.default.removeItem(at: url)
    let restored = try XCTUnwrap(reopened.history)
    try await restored.reconcile()
    XCTAssertEqual(try restored.advanced?.historyPage(limit: 10).last?.restorationOrigin, version.origin)
    try await restored.undo()
    XCTAssertEqual(reopened.manuscript, displaced)
    XCTAssertEqual(reopened.resources.map(\.identifier), [newID])
    try reopened.exportResource(withIdentifier: newID, to: asset)
    XCTAssertEqual(try Data(contentsOf: asset), later)
    try FileManager.default.removeItem(at: asset)
    try await restored.redo()
    XCTAssertEqual(reopened.manuscript, source.manuscript)
    try reopened.exportResource(withIdentifier: oldID, to: asset)
    XCTAssertEqual(try Data(contentsOf: asset), earlier)
    try await restored.close()
  }

  func testRefusesStaleSelectionChangedPackageAndUnrelatedWork() async throws {
    let url = try root().appendingPathComponent("Saved.flwrbundle")
    let work = Work()
    try work.fileWrapper().write(to: url, options: .atomic, originalContentsURL: nil)
    let history = try work.enableHistory()
    try await rename(history, to: "First")
    let stale = try await history.prepareVersionRestoration(from: url)
    try await rename(history, to: "Second")
    let revision = history.revision
    do {
      try await history.restoreVersion(stale)
      XCTFail("The destination changed after selection")
    } catch WorkHistoryError.busy {}
    let current = try await history.prepareVersionRestoration(from: url)
    try FileManager.default.removeItem(at: url)
    try Work().fileWrapper().write(to: url, options: .atomic, originalContentsURL: nil)
    do {
      try await history.restoreVersion(current)
      XCTFail("The selected package was replaced")
    } catch {}
    do {
      _ = try await history.prepareVersionRestoration(from: url)
      XCTFail("A different Work cannot be a version")
    } catch WorkHistoryError.invalidPackage {}
    XCTAssertEqual(history.revision, revision)
    XCTAssertEqual(work.text.title, "Second")
    XCTAssertTrue(history.canSave)
    try await history.close()
  }

  func testHistoryFreeVersionSupportsNoOpCancellationAndRetry() async throws {
    let url = try root().appendingPathComponent("Baseline.flwrbundle")
    let work = Work()
    let original = work.manuscript
    try work.fileWrapper().write(to: url, options: .atomic, originalContentsURL: nil)
    let history = try work.enableHistory()
    try await history.reconcile()
    let identical = try await history.prepareVersionRestoration(from: url)
    try await history.restoreVersion(identical)
    XCTAssertFalse(history.canUndo)
    try await rename(history, to: "Displaced")
    let selected = try await history.prepareVersionRestoration(from: url)
    XCTAssertEqual(selected.origin, identical.origin)
    let attempt = Task { @MainActor in try await history.restoreVersion(selected) }
    attempt.cancel()
    do {
      try await attempt.value
      XCTFail("Cancelled restoration changed history")
    } catch is CancellationError {}
    XCTAssertEqual(work.text.title, "Displaced")
    try await history.restoreVersion(selected)
    XCTAssertEqual(work.manuscript, original)
    try await history.undo()
    XCTAssertEqual(work.text.title, "Displaced")
    try await history.close()
  }

  func testDamagedSelectedResourceCannotBeImportedOrChangeRecoveryEvidence() async throws {
    let folder = try root()
    let url = folder.appendingPathComponent("Source.flwrbundle")
    let asset = folder.appendingPathComponent("Photo.bin")
    try Data("Original".utf8).write(to: asset)
    let work = Work()
    let source = try Work(fileWrapper: work.fileWrapper())
    let identifier = try source.importResource(from: asset)
    try source.fileWrapper().write(to: url, options: .atomic, originalContentsURL: nil)
    let store = WorkRecoveryStore(directory: folder.appendingPathComponent("Copies"))
    let history = try store.track(work, named: nil)
    try await rename(history, to: "Keep me")
    let mark = history.recoverySaveMarker
    let selected = try await history.prepareVersionRestoration(from: url)
    let resource = url.appendingPathComponent("Resources/\(identifier.rawValue)")
    try Data("Incomplete".utf8).write(to: resource, options: .atomic)
    do {
      try await history.restoreVersion(selected)
      XCTFail("A changed resource invalidates the selection")
    } catch WorkHistoryError.busy {}
    do {
      _ = try await history.prepareVersionRestoration(from: url)
      XCTFail("A bad digest must fail validation")
    } catch {}
    XCTAssertEqual(history.recoverySaveMarker, mark)
    XCTAssertTrue(work.resourceStore.retainedResources.isEmpty)
    try await history.close()
    let copy = try XCTUnwrap(store.interruptedWorks().first)
    let recovered = try await store.recover(copy)
    XCTAssertEqual(recovered.text.title, "Keep me")
    XCTAssertTrue(recovered.resources.isEmpty)
    try await recovered.history?.close()
  }

  func testMissingReceiptInSelectedPackageLeavesLiveHistoryAndSourceIntact() async throws {
    let url = try root().appendingPathComponent("Unresolved.flwrbundle")
    let work = Work()
    let history = try work.enableHistory()
    try await rename(history, to: "Saved")
    try work.fileWrapper().write(to: url, options: .atomic, originalContentsURL: nil)
    try await rename(history, to: "Unsaved")
    let host = url.appendingPathComponent("Work.sqlite")
    try WorkStore.stripHistoryReceipts(at: host)
    let original = try Data(contentsOf: host)
    let snapshot = history.availability
    do {
      _ = try await history.prepareVersionRestoration(from: url)
      XCTFail("Source history has an accepted command without a receipt")
    } catch {}
    XCTAssertEqual(try Data(contentsOf: host), original)
    XCTAssertEqual(history.availability, snapshot)
    XCTAssertEqual(work.text.title, "Unsaved")
    try await history.undo()
    XCTAssertEqual(work.text.title, "Saved")
    try await history.close()
  }
}
