// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import WriteKit

extension WriteDocument {
    /// The host owns selection and confirmation. A version is never adopted as
    /// the live document, even if it came from this document's current URL.
    @discardableResult
    func restoreVersion(from url: URL, ofType typeName: String,
                        confirming confirm: (WorkVersionRestoration) async throws -> Bool) async throws -> Bool {
        guard typeName == workDocumentType else { throw WorkHistoryError.invalidPackage }
        try Task.checkCancellation()
        guard !closeInProgress, !documentSaveInProgress, versionSubmission == nil,
              let history = work.history, let router = nativeHistory else { throw WorkHistoryError.busy }
        let destination = fileURL
        try await flushHistory()
        let selection = try await history.prepareVersionRestoration(from: url, filePresenter: self)
        guard try await confirm(selection) else { return false }

        // A confirmation sheet can outlive the original selection or another window's edits.
        try Task.checkCancellation()
        try requireSettledInput()
        guard destination == fileURL, work.history === history, nativeHistory === router,
              !closeInProgress, !documentSaveInProgress, !router.isEditingBlocked, history.canSave,
              let invocation = router.beginExternalOperation() else { throw WorkHistoryError.busy }
        let submission = Task { @MainActor [self] in
            let before = history.committedManuscript
            let resources = work.resources
            defer {
                if before != history.committedManuscript || resources != work.resources {
                    publishRestoration(history)
                }
                versionSubmission = nil
                router.finishInvocation(invocation, snapshot: historySnapshot(history))
            }
            try await history.restoreVersion(selection, filePresenter: self)
        }
        versionSubmission = submission
        try await withTaskCancellationHandler {
            try await submission.value
        } onCancel: {
            submission.cancel()
        }
        return true
    }
}
