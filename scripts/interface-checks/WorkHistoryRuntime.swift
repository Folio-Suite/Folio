// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import FolioKit
import Foundation
import MachO
import UndoKit
import WriteKit

// Exercise the same public types from a host and its Kit. A Suite installed in
// /Library/Frameworks must not mask a missing or duplicated standalone runtime.
@main enum WorkHistoryRuntime {
    @MainActor static func main() async {
        do { try await check() } catch {
            print("Work history failed: \(error)")
            exit(1)
        }
    }

    private static func require(_ condition: Bool, _ reason: String) throws {
        if !condition { throw NSError(domain: "RuntimeCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: reason]) }
    }

    @MainActor private static func checkBrowser(_ history: WorkHistorySession, checkpoint: UUID) async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 720),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var error: Error?
        var finished = false
        let controller = WorkHistoryMenuController(history: history, save: {}, restored: {},
            reportError: { error = $0 }, restoreFinished: { finished = true })
        let menu = try controller.menu(in: window)
        guard let index = menu.items.firstIndex(where: { ($0.representedObject as? UUID) == checkpoint }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let position = history.availability
        menu.performActionForItem(at: index)
        if let error { throw error }
        let buttons = window.attachedSheet?.contentView?.subviews.compactMap { $0 as? NSButton } ?? []
        guard let review = buttons.first(where: { $0.identifier?.rawValue == "history.preview" }),
              let restore = buttons.first(where: { $0.identifier?.rawValue == "history.restore" }) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        try require(review.isEnabled && !restore.isEnabled, "Unreviewed restoration was available")
        review.performClick(nil)
        try require(restore.isEnabled && position == history.availability, "Preview changed live history")
        restore.performClick(nil)
        for _ in 0..<200 where !finished { try await Task.sleep(for: .milliseconds(10)) }
        if let error { throw error }
        try require(finished, "Restoration did not complete")
    }

    @MainActor static func check() async throws {
        let expected = URL(fileURLWithPath: CommandLine.arguments[1])
            .appendingPathComponent("UndoKit.framework/UndoKit").resolvingSymlinksInPath()
        let work = Work()
        let history = try work.enableHistory()
        try await history.reconcile()
        let initial: HistorySnapshot = history.availability
        let unit = work.text
        try require(!initial.canUndo, "Unexpected initial Undo")
        try await history.undo()
        try await history.redo()
        try require(!history.canUndo && !history.canRedo && work.text == unit && history.canSave,
                    "Unavailable inverse changed the Work")
        let chapter = try TextUnit(identifier: unit.identifier, title: "Last chapter", paragraphs: unit.paragraphs)
        let edited = try Manuscript(identifier: work.manuscript.identifier, units: [chapter])
        try await history.submit(manuscript: edited)
        let checkpoint = try await history.createCheckpoint(name: "Ending")
        let package = try work.fileWrapper()
        try await history.close()
        let opened = try Work(fileWrapper: package)
        guard let resumed = opened.history else { throw CocoaError(.fileReadCorruptFile) }
        try await resumed.reconcile()
        let page = try resumed.checkpointPage()
        try require(page.versions.first?.id == checkpoint, "Lost checkpoint")
        try await resumed.undo()
        try require(opened.text == unit, "Undo failed")
        try await resumed.redo()
        try require(opened.text == chapter, "Redo failed")
        try await resumed.undo()
        try await checkBrowser(resumed, checkpoint: checkpoint)
        try require(opened.text == chapter, "Sheet did not restore the checkpoint")
        let saved = try opened.fileWrapper()
        try await resumed.close()
        let restored = try Work(fileWrapper: saved)
        guard let session = restored.history else { throw CocoaError(.fileReadCorruptFile) }
        try await session.reconcile()
        try await session.undo()
        try require(restored.text == unit, "Restoration did not preserve the displaced Work")
        try await session.close()
        let images = (0..<_dyld_image_count()).compactMap { index -> URL? in
            guard let path = _dyld_get_image_name(index) else { return nil }
            let url = URL(fileURLWithPath: String(cString: path))
            return url.lastPathComponent == "UndoKit" ? url.resolvingSymlinksInPath() : nil
        }
        try require(images == [expected], "Unexpected UndoKit images \(images)")
        print("Work history passed with one runtime at \(expected.path)")
    }
}
