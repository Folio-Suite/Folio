// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import FolioKit
import WriteKit
import XCTest
@testable import Write

@MainActor final class WriteRecoveryTests: XCTestCase {
    private func save(_ document: WriteDocument, to url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            document.save(to: url, ofType: workDocumentType, for: .saveAsOperation) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func testRecoveredDocumentIsUntitledAndOriginalSurvivesFailureAndRetry() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("Saved.flwrbundle")
        let initial = Work()
        try initial.fileWrapper().write(to: original, options: .atomic, originalContentsURL: nil)
        let database = original.appendingPathComponent("Work.sqlite")
        let originalBytes = try Data(contentsOf: database)
        let store = WorkRecoveryStore(directory: folder.appendingPathComponent("Recovery"))
        let work = try Work(contentsOf: original)
        let history = try store.track(work, named: original.lastPathComponent)
        let renamed = try TextUnit(identifier: work.text.identifier, title: "Recovered",
                                   paragraphs: work.text.paragraphs)
        try await history.submit(manuscript: Manuscript(identifier: work.manuscriptIdentifier, units: [renamed]))
        try await history.close()

        let recovery = WriteRecovery(store: store)
        let copy = try XCTUnwrap(store.interruptedWorks().first)
        XCTAssertEqual(copy.name, "Saved.flwrbundle")
        let document = try await recovery.recoveredDocument(copy)
        document.historyErrorHandler = { XCTFail("Unexpected recovery error: \($0)") }
        XCTAssertNil(document.fileURL)
        XCTAssertTrue(document.isDocumentEdited)
        document.makeWindowControllers()
        document.makeWindowControllers()
        try await document.flushHistory()
        XCTAssertEqual(document.work.text.title, "Recovered")
        XCTAssertEqual(document.work.history?.canUndo, true)
        let invalid = database.appendingPathComponent("Invalid.flwrbundle")
        do {
            try await save(document, to: invalid)
            XCTFail("Save under a regular file should have failed")
        } catch {}
        XCTAssertTrue(document.isDocumentEdited)
        XCTAssertNil(document.fileURL)
        XCTAssertEqual(try Data(contentsOf: database), originalBytes)
        // Simulate another interruption before a successful publication.
        try await document.work.history?.close()
        document.close()
        let retry = try XCTUnwrap(store.interruptedWorks().first)
        let second = try await recovery.recoveredDocument(retry)
        defer { second.close() }
        let destination = folder.appendingPathComponent("Recovered.flwrbundle")
        try await save(second, to: destination)
        try await second.work.history?.close()
        XCTAssertTrue(try store.interruptedWorks().isEmpty)
        let saved = try Work(contentsOf: destination)
        XCTAssertEqual(saved.text.title, "Recovered")
        try await saved.history?.undo()
        XCTAssertEqual(saved.text.title, initial.text.title)
        try await saved.history?.close()
        XCTAssertEqual(try Data(contentsOf: database), originalBytes)
    }
}
