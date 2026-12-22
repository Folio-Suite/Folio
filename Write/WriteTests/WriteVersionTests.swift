// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import FolioKit
import WriteKit
import XCTest
@testable import Write

@MainActor final class WriteVersionTests: XCTestCase {
    private func save(_ document: WriteDocument, to url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            document.save(to: url, ofType: workDocumentType, for: .saveAsOperation) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func editors(_ document: WriteDocument) throws -> [NSTextView] {
        try document.windowControllers.map {
            let controller = try XCTUnwrap($0.contentViewController as? ManuscriptViewController)
            return try XCTUnwrap(controller.activeEditor.textView)
        }
    }

    private func waitForHistory(_ ready: () -> Bool) async throws {
        for _ in 0..<500 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Native history did not finish")
    }

    func testCancellationAcceptedRestorationFailedSaveAndReopenAcrossWindows() async throws {
        let root = try folder()
        let saved = root.appendingPathComponent("Original.flwrbundle")
        let database = saved.appendingPathComponent("Work.sqlite")
        let document = WriteDocument()
        document.historyErrorHandler = { XCTFail("Unexpected document error: \($0)") }
        document.makeWindowControllers()
        defer { document.close() }
        try await document.flushHistory()
        let first = try XCTUnwrap(editors(document).first)
        first.insertText("Saved", replacementRange: NSRange(location: 0, length: 0))
        try await save(document, to: saved)
        let original = try Data(contentsOf: database)
        document.makeWindowControllers()
        let second = try XCTUnwrap(editors(document).last)
        let history = try XCTUnwrap(document.work.history)
        let manager = try XCTUnwrap(second.undoManager)
        let asset = root.appendingPathComponent("Later.bin")
        try Data("Later".utf8).write(to: asset)
        let identifier = try await document.importResource(from: asset)
        second.insertText("Later", replacementRange: NSRange(location: 0, length: 5))

        let cancelled = try await document.restoreVersion(from: saved, ofType: workDocumentType) { _ in
            XCTAssertEqual(history.committedManuscript.units[0].string, "Later")
            return false
        }
        XCTAssertFalse(cancelled)
        XCTAssertEqual(document.work.text.string, "Later")
        XCTAssertEqual(document.work.resources.map(\.identifier), [identifier])
        let accepted = try await document.restoreVersion(from: saved, ofType: workDocumentType) { _ in true }
        XCTAssertTrue(accepted)
        XCTAssertIdentical(document.work.history, history)
        XCTAssertIdentical(second.undoManager, manager)
        XCTAssertEqual(try editors(document).map(\.string), ["Saved", "Saved"])
        XCTAssertTrue(document.work.resources.isEmpty)
        XCTAssertTrue(document.isDocumentEdited)
        XCTAssertTrue(manager.canUndo)
        manager.undo()
        try await waitForHistory { manager.canRedo && document.work.text.string == "Later" }
        XCTAssertEqual(try editors(document).map(\.string), ["Later", "Later"])
        XCTAssertEqual(document.work.resources.map(\.identifier), [identifier])
        manager.redo()
        try await waitForHistory { manager.canUndo && document.work.text.string == "Saved" }
        XCTAssertTrue(document.work.resources.isEmpty)
        try await checkFailedSaveAndRetry(document, in: root, database: database, original: original, asset: identifier)
    }

    private func checkFailedSaveAndRetry(_ document: WriteDocument, in root: URL, database: URL,
                                         original: Data, asset: FolioIdentifier) async throws {
        let history = try XCTUnwrap(document.work.history)
        let marker = try XCTUnwrap(history.recoverySaveMarker)
        do {
            try await save(document, to: database.appendingPathComponent("Impossible.flwrbundle"))
            XCTFail("A regular file cannot contain a new package")
        } catch {}
        XCTAssertEqual(history.recoverySaveMarker, marker)
        XCTAssertTrue(document.isDocumentEdited)
        XCTAssertEqual(try Data(contentsOf: database), original)
        let destination = root.appendingPathComponent("Restored.flwrbundle")
        try await save(document, to: destination)
        let reopened = try Work(contentsOf: destination)
        XCTAssertEqual(reopened.text.string, "Saved")
        let resumed = try XCTUnwrap(reopened.history)
        try await resumed.undo()
        XCTAssertEqual(reopened.text.string, "Later")
        XCTAssertEqual(reopened.resources.map(\.identifier), [asset])
        try await resumed.close()
        XCTAssertEqual(try Data(contentsOf: database), original)
    }

    func testInterruptedRetryAfterFailedSaveRecoversRestorationAndDisplacedText() async throws {
        let root = try folder()
        let store = WorkRecoveryStore(directory: root.appendingPathComponent("Recovery"))
        let url = root.appendingPathComponent("Saved.flwrbundle")
        let document = WriteDocument()
        document.recoveryStore = store
        document.historyErrorHandler = { XCTFail("Unexpected document error: \($0)") }
        document.makeWindowControllers()
        defer { document.close() }
        try await save(document, to: url)
        let database = url.appendingPathComponent("Work.sqlite")
        let original = try Data(contentsOf: database)
        let editor = try XCTUnwrap(editors(document).first)
        editor.insertText("Displaced", replacementRange: NSRange(location: 0, length: 0))
        try await document.restoreVersion(from: url, ofType: workDocumentType) { _ in true }
        do {
            try await save(document, to: database.appendingPathComponent("Impossible.flwrbundle"))
            XCTFail("Save should have failed")
        } catch {}
        try await document.work.history?.close()
        let copy = try XCTUnwrap(store.interruptedWorks().first)
        let recovered = try await store.recover(copy)
        XCTAssertEqual(recovered.text.string, "")
        let history = try XCTUnwrap(recovered.history)
        try await history.undo()
        XCTAssertEqual(recovered.text.string, "Displaced")
        try await history.redo()
        XCTAssertEqual(recovered.text.string, "")
        try await history.close()
        XCTAssertEqual(try Data(contentsOf: database), original)
    }

    func testStaleConfirmationAndMarkedTextInOtherWindowCannotReplaceNewerInput() async throws {
        let root = try folder()
        let saved = root.appendingPathComponent("Selection.flwrbundle")
        let document = WriteDocument()
        document.historyErrorHandler = { XCTFail("Unexpected document error: \($0)") }
        document.makeWindowControllers()
        defer { document.close() }
        try await save(document, to: saved)
        document.makeWindowControllers()
        let editor = try XCTUnwrap(editors(document).last)
        let history = try XCTUnwrap(document.work.history)
        editor.setMarkedText("draft", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        do {
            try await document.restoreVersion(from: saved, ofType: workDocumentType) { _ in
                XCTFail("Unsettled text must block selection")
                return true
            }
            XCTFail("Marked text must block restoration")
        } catch WorkHistoryError.busy {}
        editor.insertText("input", replacementRange: editor.markedRange())
        try await document.flushHistory()
        do {
            try await document.restoreVersion(from: saved, ofType: workDocumentType) { _ in
                editor.insertText("newer", replacementRange: NSRange(location: 0, length: 5))
                try await document.flushHistory()
                return true
            }
            XCTFail("The destination changed during confirmation")
        } catch WorkHistoryError.busy {}
        XCTAssertIdentical(document.work.history, history)
        XCTAssertEqual(document.work.text.string, "newer")
        XCTAssertEqual(editor.string, "newer")
        XCTAssertTrue(history.canSave)
        XCTAssertFalse(try XCTUnwrap(document.nativeHistory).isEditingBlocked)
    }
}
