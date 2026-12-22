// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import FolioKit
import Foundation
@testable import WriteKit
import XCTest

@MainActor final class WorkRecoveryTests: XCTestCase {
  private func root() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    addTeardownBlock { try FileManager.default.removeItem(at: url) }
    return url
  }

  private func rename(_ history: WorkHistorySession, to title: String) async throws {
    let original = history.committedManuscript
    let first = original.units[0]
    let renamed = try TextUnit(identifier: first.identifier, title: title, paragraphs: first.paragraphs)
    try await history.submit(manuscript: Manuscript(identifier: original.identifier, units: [renamed]))
  }

  func testDuplicatePackagesHaveIndependentClaimsAndStaleChoicesCannotDiscard() async throws {
    let store = WorkRecoveryStore(directory: try root())
    let original = Work()
    let writer = try original.enableHistory()
    try await rename(writer, to: "Saved")
    let package = try original.fileWrapper()
    try await writer.close()

    for title in ["One", "Two"] {
      let work = try Work(fileWrapper: package)
      let history = try store.track(work, named: "Same.flwrbundle")
      try await rename(history, to: title)
      XCTAssertIdentical(try store.track(work, named: nil), history)
      try await history.close()
    }
    let items = try store.interruptedWorks()
    XCTAssertEqual(items.count, 2)
    XCTAssertEqual(Set(items.map(\.id)).count, 2)
    var titles = Set<String>()
    for item in items {
      let work = try await store.recover(item)
      titles.insert(work.text.title)
      XCTAssertEqual(work.identifier, original.identifier)
      XCTAssertThrowsError(try store.discard(item))
      XCTAssertFalse(try store.interruptedWorks().contains { $0.id == item.id })
      try await work.history?.undo()
      XCTAssertEqual(work.text.title, "Saved")
      try await work.history?.close()
      XCTAssertThrowsError(try store.discard(item))
    }
    XCTAssertEqual(titles, ["One", "Two"])
    for copy in try store.interruptedWorks() { try store.discard(copy) }
    XCTAssertTrue(try store.interruptedWorks().isEmpty)
  }

  func testCancelledAttemptAndStaleSaveLeaveNewerEditsAvailable() async throws {
    let store = WorkRecoveryStore(directory: try root())
    let work = Work()
    let history = try store.track(work, named: nil)
    try await rename(history, to: "First")
    let mark = history.recoverySaveMarker
    _ = try work.fileWrapper()
    try await rename(history, to: "Later")
    try history.didPublishRecoverySave(mark, named: "Old.flwrbundle")
    try await history.close()
    let item = try XCTUnwrap(store.interruptedWorks().first)
    XCTAssertNil(item.name)
    let attempt = Task { @MainActor in try await store.recover(item) }
    attempt.cancel()
    do {
      _ = try await attempt.value
      XCTFail("Cancelled recovery exposed an editor")
    } catch is CancellationError {}
    let recovered = try await store.recover(item)
    XCTAssertEqual(recovered.text.title, "Later")
    try await recovered.history?.close()
    XCTAssertEqual(try store.interruptedWorks().count, 1)
  }

  func testMissingFinalizedReceiptsCannotBeReplacedByEmptyHistory() async throws {
    let store = WorkRecoveryStore(directory: try root())
    let work = Work()
    let history = try store.track(work, named: nil)
    try await rename(history, to: "Keep")
    let url = history.hostStore
    try await history.close()
    let copy = try XCTUnwrap(store.interruptedWorks().first)
    try WorkStore.stripHistoryReceipts(at: url)
    await assertRefused(copy, in: store)
    XCTAssertEqual(try WorkStore.readStore(at: url).manuscript.units[0].title, "Keep")
    try store.discard(copy)
  }

  func testMissingOrDamagedResourceDoesNotConsumeRecoveryOrBypassValidation() async throws {
    let directory = try root()
    let store = WorkRecoveryStore(directory: directory)
    let asset = directory.appendingPathComponent("File.dat")
    let bytes = Data("Keep even when only Undo references me".utf8)
    try bytes.write(to: asset)
    let work = Work()
    let history = try store.track(work, named: nil)
    let identifier = try await history.importResource(from: asset)
    try await history.removeResource(withIdentifier: identifier)
    let retained = history.hostDirectory.appendingPathComponent("Resources/\(identifier.rawValue)")
    try await history.close()
    let copy = try XCTUnwrap(store.interruptedWorks().first)
    try Data("Damaged".utf8).write(to: retained)
    await assertRefused(copy, in: store)
    try FileManager.default.removeItem(at: retained)
    await assertRefused(copy, in: store)
    try bytes.write(to: retained)
    let recovered = try await store.recover(copy)
    XCTAssertTrue(recovered.resources.isEmpty)
    try await recovered.history?.undo()
    XCTAssertEqual(recovered.resources.map(\.identifier), [identifier])
    try await recovered.history?.close()
  }

  func testInterruptedImportLeavesEarlierEditsAndDoesNotAdoptUnlistedBytes() async throws {
    let store = WorkRecoveryStore(directory: try root())
    let work = Work()
    let originalTitle = work.text.title
    let writer = try store.track(work, named: nil)
    try await rename(writer, to: "Earlier edit")
    let host = writer.hostDirectory
    try await writer.close()
    let extra = host.appendingPathComponent("Resources/\(FolioIdentifier.make().rawValue)")
    let bytes = Data("Unfinished import".utf8)
    try bytes.write(to: extra)
    XCTAssertThrowsError(try WorkStore.openPackage(at: host))
    try Data().write(to: host.appendingPathComponent("Work.sqlite-journal"))
    let copy = try XCTUnwrap(store.interruptedWorks().first)
    let recovered = try await store.recover(copy)
    XCTAssertEqual(recovered.text.title, "Earlier edit")
    XCTAssertTrue(recovered.resources.isEmpty)
    XCTAssertEqual(try Data(contentsOf: extra), bytes)
    try await recovered.history?.undo()
    XCTAssertEqual(recovered.text.title, originalTitle)
    try await recovered.history?.close()
  }

  func testSymlinkedSidecarDoesNotEscapePrivateCopy() async throws {
    let folder = try root()
    let store = WorkRecoveryStore(directory: folder)
    let work = Work()
    let history = try store.track(work, named: nil)
    try await rename(history, to: "Keep")
    try await history.close()
    let copy = try XCTUnwrap(store.interruptedWorks().first)
    let target = folder.appendingPathComponent("Unrelated")
    let bytes = Data("Original".utf8)
    try bytes.write(to: target)
    let link = history.directory.appendingPathComponent("History.sqlite-journal")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    await assertRefused(copy, in: store)
    try store.discard(copy)
    XCTAssertEqual(try Data(contentsOf: target), bytes)
  }

  func testMissingHistoryFailsClosedAndCleanCopiesAreNotOffered() async throws {
    let store = WorkRecoveryStore(directory: try root())
    let work = Work()
    let writer = try store.track(work, named: nil)
    try await writer.reconcile()
    try await writer.close()
    XCTAssertTrue(try store.interruptedWorks().isEmpty)
    let dirty = Work()
    let history = try store.track(dirty, named: nil)
    try await rename(history, to: "Only copy")
    try await history.close()
    let copy = try XCTUnwrap(store.interruptedWorks().first)
    try FileManager.default.removeItem(at: history.historyStore)
    await assertRefused(copy, in: store)
    XCTAssertFalse(FileManager.default.fileExists(atPath: history.historyStore.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: history.hostStore.path))
  }

  private func assertRefused(_ copy: InterruptedWork, in store: WorkRecoveryStore) async {
    do {
      _ = try await store.recover(copy)
      XCTFail("Unresolved evidence must not admit a Work")
    } catch {}
    XCTAssertEqual(try store.interruptedWorks().map(\.id), [copy.id])
  }
}
