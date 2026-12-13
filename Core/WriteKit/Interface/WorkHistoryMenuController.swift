// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit

/// Reusable dynamic checkpoint menu for a Work host. Keep this controller alive while its menu is displayed.
/// The host supplies native saving and error presentation; UndoKit never owns those operations.
@MainActor public final class WorkHistoryMenuController: NSObject {
  private weak var presentingWindow: NSWindow?
  private let history: WorkHistorySession
  private let save: @MainActor () async throws -> Void
  private let restored: @MainActor () -> Void
  private let willRestore: @MainActor () throws -> Void
  private let restoreFinished: @MainActor () -> Void
  private let reportError: @MainActor (Error) -> Void

  /// Create a retained native menu target for one history session.
  /// All supplied closures run on the main actor and are retained by this controller.
  /// - Parameters:
  ///   - history: Open session whose checkpoint metadata populates the menu.
  ///   - save: Native document save, awaited after creating a checkpoint.
  ///   - restored: Refresh presentation after successful checkpoint restoration.
  ///   - reportError: Present creation, save, admission, or restoration errors.
  ///   - willRestore: Settle/admit native restoration synchronously; throwing prevents it from being queued.
  ///   - restoreFinished: Release host restoration admission after an admitted attempt, including failure.
  ///
  /// Capture retaining hosts weakly. A checkpoint may exist in live history even if
  /// the subsequent native save fails; the host must not announce it as saved.
  public init(
    history: WorkHistorySession, save: @escaping @MainActor () async throws -> Void,
    restored: @escaping @MainActor () -> Void, reportError: @escaping @MainActor (Error) -> Void,
    // Throw when native restoration admission is busy; no restore is queued.
    willRestore: @escaping @MainActor () throws -> Void = {},
    restoreFinished: @escaping @MainActor () -> Void = {}
  ) {
    self.history = history
    self.save = save
    self.restored = restored
    self.willRestore = willRestore
    self.restoreFinished = restoreFinished
    self.reportError = reportError
  }

  /// Create a snapshot menu of checkpoint metadata without reconstructing historical content.
  /// - Returns: A new menu listing at most the session's default checkpoint query limit.
  /// - Throws: Errors reading checkpoint metadata.
  ///
  /// Item enablement is captured from ``WorkHistorySession/canSave`` at creation;
  /// rebuild the menu when session state changes. Retain this controller while
  /// using its menu because it is the native action target.
  /// - Parameter window: Document window for comparison and selective restoration.
  ///   Without a window the compact menu retains its direct checkpoint actions.
  public func menu(in window: NSWindow? = nil) throws -> NSMenu {
    presentingWindow = window
    let menu = NSMenu(
      title: NSLocalizedString(
        "work-history.menu", tableName: nil, bundle: WorkStore.bundle, value: "History",
        comment: "Title of the Work history menu."))
    let create = NSMenuItem(
      title: NSLocalizedString(
        "work-history.create", tableName: nil, bundle: WorkStore.bundle,
        value: "Create Checkpoint…", comment: "Create a named Work checkpoint."),
      action: #selector(createCheckpoint(_:)), keyEquivalent: "")
    create.target = self
    create.isEnabled = history.canSave
    menu.addItem(create)
    menu.addItem(.separator())
    let checkpoints = try history.checkpoints()
    if window != nil {
      let browser = NSMenuItem(title: HistoryText.browse, action: #selector(browse(_:)), keyEquivalent: "")
      browser.target = self
      browser.isEnabled = history.canSave && !checkpoints.isEmpty
      menu.addItem(browser)
    }
    for checkpoint in checkpoints {
      let title = checkpoint.name.isEmpty ? checkpoint.recordedAt.formatted() : checkpoint.name
      let item = NSMenuItem(
        title: title, action: #selector(restoreCheckpoint(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = checkpoint.id
      item.isEnabled = history.canSave
      menu.addItem(item)
    }
    // AppKit otherwise validates items automatically. This snapshot menu owns
    // its explicit canSave projection; actual async commands still validate admission.
    menu.autoenablesItems = false
    return menu
  }

  @objc private func createCheckpoint(_ sender: NSMenuItem) {
    let alert = NSAlert()
    alert.messageText = NSLocalizedString(
      "work-history.checkpoint-name", tableName: nil, bundle: WorkStore.bundle,
      value: "Name this checkpoint", comment: "Prompt for a Work checkpoint name.")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    field.setAccessibilityLabel(alert.messageText)
    alert.accessoryView = field
    alert.addButton(
      withTitle: NSLocalizedString(
        "work-history.create-button", tableName: nil, bundle: WorkStore.bundle, value: "Create",
        comment: "Button confirming checkpoint creation."))
    alert.addButton(
      withTitle: NSLocalizedString(
        "work-history.cancel", tableName: nil, bundle: WorkStore.bundle, value: "Cancel",
        comment: "Cancel checkpoint creation."))
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let name = field.stringValue
    Task {
      do {
        _ = try await history.createCheckpoint(name: name)
        try await save()
      } catch { reportError(error) }
    }
  }

  @objc private func browse(_ sender: NSMenuItem) {
    guard let window = presentingWindow, window.attachedSheet == nil else { return }
    do {
      let checkpoint = sender.representedObject as? UUID
      let browser = try WorkHistoryBrowser.make(history: history, checkpoint: checkpoint) { [self] preview in
        try willRestore()
        Task { @MainActor in
          defer { restoreFinished() }
          do {
            try await history.restore(preview)
            restored()
          } catch { reportError(error) }
        }
      }
      let sheet = NSWindow(contentViewController: browser)
      sheet.title = HistoryText.browse
      sheet.styleMask = [.titled]
      sheet.isReleasedWhenClosed = false
      window.beginSheet(sheet)
    } catch { reportError(error) }
  }

  @objc private func restoreCheckpoint(_ sender: NSMenuItem) {
    if presentingWindow != nil { browse(sender); return }
    guard let id = sender.representedObject as? UUID else { return }
    do { try willRestore() } catch { reportError(error); return }
    // The menu action admits restoration before scheduling async work. Once
    // admitted, release the host's fence on every exit, including history failure.
    Task {
      defer { restoreFinished() }
      do {
        try await history.restore(checkpointID: id)
        restored()
      } catch { reportError(error) }
    }
  }

}
