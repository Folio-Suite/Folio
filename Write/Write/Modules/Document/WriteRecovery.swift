// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import WriteKit

/// One app-owned discovery directory. A filename is only a display hint.
/// Recovery always creates an edited, untitled document with no original URL.
@MainActor final class WriteRecovery {
    static let shared = WriteRecovery(store: WorkRecoveryStore(directory: recoveryDirectory))
    let store: WorkRecoveryStore
    private var presenting = false

    private static var recoveryDirectory: URL {
        #if DEBUG
        // Never let automated launches display, change or discard an author's copies.
        let environment = ProcessInfo.processInfo.environment
        if let value = environment["FOLIO_TEST_RECOVERY_ID"], let identifier = UUID(uuidString: value) {
            return URL.cachesDirectory.appendingPathComponent("WriteTests/\(identifier.uuidString)")
        }
        if environment["XCTestConfigurationFilePath"] != nil {
            return FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        }
        #endif
        return URL.applicationSupportDirectory.appendingPathComponent("dev.foliosuite.Write/Recovery")
    }

    init(store: WorkRecoveryStore) { self.store = store }

    func review(onLaunch: Bool) async {
        guard !presenting else { return }
        presenting = true
        defer { presenting = false }
        do {
            let copies = try store.interruptedWorks()
            if copies.isEmpty && !onLaunch {
                let alert = NSAlert()
                alert.messageText = NSLocalizedString("recovery.empty", tableName: nil, bundle: .main,
                    value: "No interrupted Works were found.", comment: "Manual recovery found no inactive copies.")
                alert.runModal()
            }
            for copy in copies {
                switch Self.ask(about: copy) {
                case .alertFirstButtonReturn:
                    do {
                        let document = try await recoveredDocument(copy)
                        NSDocumentController.shared.addDocument(document)
                        document.makeWindowControllers()
                        document.showWindows()
                    } catch { Self.reportRecoveryFailure(copy, error: error) }
                case .alertThirdButtonReturn:
                    guard Self.confirmDiscard(copy) else { continue }
                    do { try store.discard(copy) } catch { NSApp.presentError(error) }
                default: continue
                }
            }
        } catch { NSApp.presentError(error) }
    }

    func recoveredDocument(_ copy: InterruptedWork) async throws -> WriteDocument {
        let document = WriteDocument()
        document.fileType = workDocumentType
        document.recoveryStore = store
        let recovered = try await store.recover(copy)
        do {
            try document.adopt(recovered)
            document.updateChangeCount(.changeDone)
            return document
        } catch {
            try? await recovered.history?.close()
            throw error
        }
    }

    private static func description(_ copy: InterruptedWork) -> String {
        let name = copy.name ?? NSLocalizedString("recovery.untitled", tableName: nil, bundle: .main,
            value: "Untitled Work", comment: "Name for an interrupted document that has never been saved.")
        return String.localizedStringWithFormat(
            NSLocalizedString("recovery.details", tableName: nil, bundle: .main,
                value: "%1$@ • Unsaved changes since %2$@ • Copy %3$@",
                comment: "Interrupted document name, date and short copy identifier."),
            name, copy.date.formatted(date: .abbreviated, time: .standard), String(copy.id.uuidString.prefix(8)))
    }

    private static func ask(about copy: InterruptedWork) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("recovery.title", tableName: nil, bundle: .main,
            value: "Recover this Work?", comment: "Offer an interrupted Work on launch.")
        alert.informativeText = description(copy) + "\n\n" + NSLocalizedString(
            "recovery.explanation", tableName: nil, bundle: .main,
            value: "Recover opens a new document. To try later, use File > Recover Interrupted Works.",
            comment: "Explain how recovery affects the saved Work and how to retry.")
        alert.addButton(withTitle: NSLocalizedString("recovery.open", tableName: nil, bundle: .main,
            value: "Recover", comment: "Recover to a new document."))
        alert.addButton(withTitle: NSLocalizedString("recovery.later", tableName: nil, bundle: .main,
            value: "Later", comment: "Keep an interrupted copy for later.")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: NSLocalizedString("recovery.ask-discard", tableName: nil, bundle: .main,
            value: "Discard…", comment: "Ask before discarding a private copy."))
        return alert.runModal()
    }

    private static func reportRecoveryFailure(_ copy: InterruptedWork, error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("recovery.failed", tableName: nil, bundle: .main,
            value: "Write couldn’t recover this Work.", comment: "Recovery failed before opening an editor.")
        alert.informativeText = description(copy) + "\n\n" + error.localizedDescription + "\n\n" + NSLocalizedString(
            "recovery.retry", tableName: nil, bundle: .main,
            value: "Write didn’t discard this copy or change the original. Try File > Recover Interrupted Works again.",
            comment: "Explain that recovery failure leaves the author's data alone and how to retry.")
        alert.runModal()
    }

    private static func confirmDiscard(_ copy: InterruptedWork) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("recovery.confirm", tableName: nil, bundle: .main,
            value: "Permanently discard this recovery copy?", comment: "Confirmation of irreversible discard.")
        alert.informativeText = description(copy) + "\n\n" + NSLocalizedString(
            "recovery.loss", tableName: nil, bundle: .main,
            value: "Unsaved changes, resources and history in this copy will be lost. This can’t be undone.",
            comment: "Consequences of discarding interrupted work.")
        alert.addButton(withTitle: NSLocalizedString("recovery.cancel", tableName: nil, bundle: .main,
            value: "Cancel", comment: "Cancel recovery discard."))
        alert.addButton(withTitle: NSLocalizedString("recovery.discard", tableName: nil, bundle: .main,
            value: "Discard Copy", comment: "Permanently discard interrupted work.")).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
