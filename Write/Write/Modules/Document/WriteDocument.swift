// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import FolioKit
import UndoKit
import WriteKit

/// The application-owned bridge between AppKit’s document lifecycle and a WriteKit Work.
///
/// `Info.plist` registers this class as `NSDocumentClass`. AppKit’s shared document
/// controller instantiates it for New/Open, then calls the document overrides below.
/// WriteKit owns the content and editor; this host coordinates windows, native save
/// completion, editing barriers, and document change counts.
@MainActor final class WriteDocument: NSDocument {
    // This initial Work supplies content for a new document. Opening an existing
    // package replaces it in adopt(_:), before the document’s editor is presented.
    private(set) var work = Work()

    // Folio owns rich-text routing; UndoKit owns durable history transactions.
    var nativeHistory: WorkNativeHistoryRouter?
    private var historyMenu: WorkHistoryMenuController?
    var submittedManuscript: Manuscript?
    var countedManuscript: Manuscript?
    var countedResources: [WorkResource]?
    var submissionTail: Task<Void, Never>?
    var submissionsPending = 0
    var submissionError: Error?
    private(set) var initialHistoryOpen: Task<Void, Error>?
    private var initialHistoryInvocation: UUID?
    private var restorationInvocation: UUID?
    private var refreshingFromHistory = false
    var closeInProgress = false
    var autosaveIdleTask: Task<Void, Never>?
    var autosaveGeneration = 0
    var omittingHistoryForCurrentSave = false
    var documentSaveInProgress = false
    var recoveryStore = WriteRecovery.shared.store
    var historyErrorHandler: ((Error) -> Void)?

    func reportHistoryError(_ error: Error) {
        if let historyErrorHandler { historyErrorHandler(error) } else { presentError(error) }
    }

    override init() {
        super.init()
        // Provisional NSTextView groups cannot drive NSDocument's automatic counts:
        // the Work host counts only authoritative accepted outcomes.
        hasUndoManager = false
    }

    // AppKit uses in-place autosaving for named documents. It still calls our save
    // override, which waits for authoritative history before publishing package bytes.
    override static var autosavesInPlace: Bool { true }

    // Native change counts describe accepted edits. Pending asynchronous submissions
    // must also keep the document dirty so AppKit cannot treat them as already saved.
    override var isDocumentEdited: Bool {
        super.isDocumentEdited || submissionsPending > 0 ||
            (work.history.map { work.manuscript != $0.committedManuscript } ?? false)
    }

    override var hasUnautosavedChanges: Bool {
        super.hasUnautosavedChanges || submissionsPending > 0 ||
            (work.history.map { work.manuscript != $0.committedManuscript } ?? false)
    }

    // Called by NSDocumentController’s open/create flow. The app’s Main storyboard
    // contains the menus; the editor window is instantiated separately by WriteKit.
    // addWindowController makes AppKit aware of the document/window relationship.
    override func makeWindowControllers() {
        let history: WorkHistorySession
        do {
            history = try recoveryStore.track(work, named: fileURL?.lastPathComponent)
        } catch { reportHistoryError(error); return }
        let router = nativeHistory ?? WorkNativeHistoryRouter()
        if nativeHistory == nil {
            nativeHistory = router
            configure(router: router, history: history)
            beginInitialHistoryOpen(history, router: router)
        }
        if submittedManuscript == nil { submittedManuscript = history.committedManuscript }
        if countedManuscript == nil { countedManuscript = history.committedManuscript }
        if countedResources == nil { countedResources = work.resources }
        let editor = ManuscriptViewController.make(work: work, undoManager: router.undoManager)
        editor.workDidChange = { [weak self] in
            self?.nativeHistory?.noteProvisionalEdit()
            self?.scheduleAutosavingAfterNativeIdle()
        }
        editor.nativeEditingDidSettle = { [weak self] in self?.settleProvisionalEdit() }
        editor.transientNativeEdit = { [weak self] in self?.nativeHistory?.noteTransientRegistration() }
        editor.historyRequested = { [weak self] in self?.showHistory(nil) }
        let controller = editor.makeWindowController()
        controller.window?.center()
        addWindowController(controller)
        editor.setSemanticEditingBlocked(router.isEditingBlocked)
    }
}

// MARK: - Native history coordination

extension WriteDocument {
    // The first window and an immediate Save must await the same reconciliation.
    // A second recovery request during session settlement would fail admission.
    private func beginInitialHistoryOpen(_ history: WorkHistorySession, router: WorkNativeHistoryRouter) {
        initialHistoryInvocation = router.beginExternalOperation()
        initialHistoryOpen = Task { @MainActor [weak self] in
            defer {
                self?.initialHistoryOpen = nil
                self?.finishInitialHistoryOpen(history, router: router)
            }
            do {
                try await history.reconcile()
            } catch {
                self?.reportHistoryError(error)
                throw error
            }
        }
    }

    // The native UndoManager synchronously invokes router callbacks, while durable
    // history may suspend. The router’s invocation/barrier state spans that gap.
    private func configure(router: WorkNativeHistoryRouter, history: WorkHistorySession) {
        history.didChange = { [weak self] in self?.publishHistoryAvailability() }
        router.settleEditing = { [weak self] in self?.settleNativeEditing() ?? false }
        router.undoRequested = { [weak self] in self?.performHistoryUndo(redo: false) }
        router.redoRequested = { [weak self] in self?.performHistoryUndo(redo: true) }
        router.barrierChanged = { [weak self] blocked in
            guard let self else { return }
            for controller in self.windowControllers {
                (controller.contentViewController as? ManuscriptViewController)?
                    .setSemanticEditingBlocked(blocked || self.closeInProgress)
            }
        }
        router.nativeGroupDidClose = { [weak self] _, count in
            guard let self, count > 0, self.nativeHistory?.hasRegistrationMismatch == true else { return }
            self.presentError(WorkHistoryError.busy)
        }
        publishHistoryAvailability()
    }

    private func finishInitialHistoryOpen(_ history: WorkHistorySession, router: WorkNativeHistoryRouter) {
        guard let invocation = initialHistoryInvocation else { return }
        let snapshot = historySnapshot(history)
        guard snapshot.scope != nil, snapshot.generation != nil else { return }
        initialHistoryInvocation = nil
        router.finishInvocation(invocation, snapshot: snapshot)
    }

    func historySnapshot(_ history: WorkHistorySession) -> HistorySnapshot {
        history.availability
    }

    private func publishHistoryAvailability() {
        guard let history = work.history, let nativeHistory else { return }
        nativeHistory.update(snapshot: historySnapshot(history))
    }

    // NSTextView can have uncommitted input-method composition (marked text).
    // Ask each editor to settle first; saving an intermediate composition would
    // turn a provisional user gesture into an authoritative history change.
    private var hasMarkedText: Bool {
        windowControllers.contains {
            ($0.contentViewController as? ManuscriptViewController)?.hasMarkedText == true
        }
    }

    private func settleNativeEditing() -> Bool {
        guard !hasMarkedText else { return false }
        for controller in windowControllers {
            (controller.contentViewController as? ManuscriptViewController)?.settleNativeEditing()
        }
        settleProvisionalEdit()
        return true
    }

    private func settleProvisionalEdit() {
        guard !refreshingFromHistory else { return }
        guard let history = work.history, let nativeHistory else { return }
        guard !hasMarkedText else { return }
        let manuscript = work.manuscript
        guard manuscript != submittedManuscript else {
            nativeHistory.didSettleProvisionalEdit()
            return
        }
        submittedManuscript = manuscript
        nativeHistory.didQueueProvisionalEdit()
        submissionsPending += 1
        // Each task waits for the preceding submission even though actors can be
        // reentered at await points. This preserves the editor’s submission order.
        let previous = submissionTail
        submissionTail = Task { @MainActor [weak self] in
            if let previous { await previous.value }
            guard let self else { return }
            if self.submissionError == nil {
                do {
                    try await history.submit(manuscript: manuscript)
                } catch {
                    self.submissionError = error
                    self.reportHistoryError(error)
                }
            }
            self.accountCommittedChange(.changeDone)
            self.submissionsPending -= 1
            nativeHistory.didFinishQueuedEdit()
            self.publishHistoryAvailability()
        }
    }

    // NSDocument does not observe our Work value automatically. Explicitly update
    // its change count only when the authoritative committed snapshot has changed.
    private func accountCommittedChange(_ kind: NSDocument.ChangeType) {
        guard let history = work.history else { return }
        let committed = history.committedManuscript
        guard countedManuscript != committed || countedResources != work.resources else { return }
        countedManuscript = committed
        countedResources = work.resources
        updateChangeCount(kind)
    }

    private func performHistoryUndo(redo: Bool) {
        guard let history = work.history, let nativeHistory else { return }
        guard let invocation = nativeHistory.pendingInvocationID else { return }
        let tail = submissionTail
        let origin = windowControllers.first(where: { $0.window === NSApp.keyWindow })?
            .contentViewController as? ManuscriptViewController
        let navigationRevision = origin?.navigationRevision
        let originWindow = origin?.view.window
        let originTextHadFocus = origin?.view.window?.firstResponder === origin?.activeEditor?.textView
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let tail { await tail.value }
            let before = history.committedManuscript
            if let submissionError = self.submissionError {
                self.reportHistoryError(submissionError)
            } else {
                do {
                    if redo { try await history.redo() } else { try await history.undo() }
                } catch { self.reportHistoryError(error) }
            }
            self.accountCommittedChange(redo ? .changeRedone : .changeUndone)
            self.submittedManuscript = history.committedManuscript
            let reveal = origin?.navigationRevision == navigationRevision && originWindow === NSApp.keyWindow
                ? self.singleChangedContentUnit(from: before, to: history.committedManuscript) : nil
            let restoreFocus = originTextHadFocus && originWindow?.firstResponder === origin?.activeEditor?.textView
            self.refreshCommittedEditors(reveal: reveal, in: origin, focus: restoreFocus)
            nativeHistory.finishInvocation(invocation, snapshot: self.historySnapshot(history),
                undoName: "", redoName: "")
        }
    }

    private func singleChangedContentUnit(from before: Manuscript, to after: Manuscript) -> FolioIdentifier? {
        let previous = Dictionary(uniqueKeysWithValues: before.units.map { ($0.identifier, $0) })
        let current = Dictionary(uniqueKeysWithValues: after.units.map { ($0.identifier, $0) })
        let changed = Set(previous.keys).union(current.keys).filter { previous[$0] != current[$0] }
        guard changed.count == 1, let identifier = changed.first, current[identifier] != nil else { return nil }
        return identifier
    }

    private func refreshCommittedEditors(reveal: FolioIdentifier? = nil,
                                         in origin: ManuscriptViewController? = nil, focus: Bool = false) {
        refreshingFromHistory = true
        defer { refreshingFromHistory = false }
        for controller in windowControllers {
            guard let manuscript = controller.contentViewController as? ManuscriptViewController else { continue }
            manuscript.refreshFromWork()
            if manuscript === origin, let reveal { manuscript.selectUnit(withIdentifier: reveal, focus: focus) }
        }
    }

    // @IBAction exposes an Objective-C action selector to Cocoa. The toolbar/editor
    // callback reaches this host, which owns the menu and restoration coordination.
    @IBAction func showHistory(_ sender: Any?) {
        guard let history = work.history,
              let window = windowControllers.first(where: { $0.window?.isKeyWindow == true })?.window
                ?? windowControllers.first?.window,
              let contentView = window.contentView else { return }
        Task { @MainActor [self] in
            do {
                try await flushHistory()
                let menuController = WorkHistoryMenuController(history: history, save: { [weak self] in
                    guard let self, let url = self.fileURL else { throw WorkHistoryError.busy }
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        self.save(to: url, ofType: workDocumentType, for: .saveOperation) { error in
                            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                        }
                    }
                }, restored: { [weak self] in
                    self?.accountCommittedChange(.changeDone)
                    self?.submittedManuscript = history.committedManuscript
                    self?.refreshCommittedEditors()
                }, reportError: { [weak self] error in self?.reportHistoryError(error) },
                willRestore: { [weak self] in
                    guard let self, let invocation = self.nativeHistory?.beginExternalOperation() else {
                        throw WorkHistoryError.busy
                    }
                    self.restorationInvocation = invocation
                },
                restoreFinished: { [weak self] in
                    guard let self, let nativeHistory = self.nativeHistory else { return }
                    self.accountCommittedChange(.changeDone)
                    self.submittedManuscript = history.committedManuscript
                    self.refreshCommittedEditors()
                    if let invocation = self.restorationInvocation {
                        nativeHistory.finishInvocation(invocation, snapshot: self.historySnapshot(history),
                            undoName: "", redoName: "")
                        self.restorationInvocation = nil
                    }
                })
                historyMenu = menuController
                let menu = try menuController.menu(in: window)
                menu.popUp(positioning: nil, at: NSPoint(x: 20, y: contentView.bounds.height - 40), in: contentView)
            } catch { presentError(error) }
        }
    }

    /// Resource commands share native ordering, editing barriers and accepted change counts.
    func performResourceChange<Result>(
        _ operation: (WorkHistorySession) async throws -> Result
    ) async throws -> Result {
        guard !documentSaveInProgress, !closeInProgress else { throw WorkHistoryError.busy }
        let history = try recoveryStore.track(work, named: fileURL?.lastPathComponent)
        if countedManuscript == nil { countedManuscript = history.committedManuscript }
        if countedResources == nil { countedResources = work.resources }
        try await flushHistory()
        let invocation = nativeHistory?.beginExternalOperation()
        if nativeHistory != nil && invocation == nil { throw WorkHistoryError.busy }
        defer {
            accountCommittedChange(.changeDone)
            if let invocation {
                nativeHistory?.finishInvocation(invocation, snapshot: historySnapshot(history))
            }
        }
        return try await operation(history)
    }

    /// Settle native text coalescing and wait for every earlier group before saving.
    func flushHistory(waitForNativeIdle: Bool = false) async throws {
        if waitForNativeIdle { await awaitNativeIdle() }
        guard let history = work.history else { return }
        if let submissionTail { await submissionTail.value }
        if let initialHistoryOpen {
            try await initialHistoryOpen.value
        } else {
            try await history.reconcile()
        }
        if waitForNativeIdle { await awaitNativeIdle() }
        if let nativeHistory { finishInitialHistoryOpen(history, router: nativeHistory) }
        retryRejectedSubmission(history)
        guard settleNativeEditing() else { throw WorkHistoryError.busy }
        if let submissionTail { await submissionTail.value }
        if let submissionError { throw submissionError }
        try await history.settleEditing()
        // Other windows can receive input while either await is suspended.
        try requireSettledInput()
    }

    // Recheck at the synchronous hook. AppKit can ask for bytes after the async flush.
    func requireSettledInput() throws {
        if let submissionError { throw submissionError }
        guard !hasMarkedText, submissionsPending == 0 else { throw WorkHistoryError.busy }
    }

    private func retryRejectedSubmission(_ history: WorkHistorySession) {
        if submissionError != nil && !history.isSuspended {
            // An admission refusal or authoritative no-effect rejection leaves the
            // provisional editor content intact. Retry its current, possibly reduced,
            // value after reconciling the earlier request.
            accountCommittedChange(.changeDone)
            submissionError = nil
            submittedManuscript = history.committedManuscript
            if work.manuscript != history.committedManuscript { nativeHistory?.noteProvisionalEdit() }
        }
    }

}

extension WriteDocument {
    // Reading supplies a replacement Work through this single host boundary. Once
    // a live history session exists, replacement is refused rather than mixing its
    // native undo registrations with a different Work.
    func adopt(_ opened: Work, named name: String? = nil) throws {
        guard work.history == nil else { throw WorkHistoryError.busy }
        if opened.history != nil { try recoveryStore.track(opened, named: name) }
        nativeHistory?.undoManager.removeAllActions()
        nativeHistory = nil
        submittedManuscript = nil
        countedManuscript = nil
        countedResources = nil
        submissionTail = nil
        submissionsPending = 0
        submissionError = nil
        work = opened
        for controller in windowControllers {
            (controller.contentViewController as? ManuscriptViewController)?.work = opened
        }
    }
}
