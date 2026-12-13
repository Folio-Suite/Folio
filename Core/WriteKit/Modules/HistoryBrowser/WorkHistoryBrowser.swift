// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import FolioKit

/// A document sheet. The controller owns only comparison state and a proposed edit.
@MainActor final class WorkHistoryBrowser: NSViewController {
  @IBOutlet weak var sourceLabel: NSTextField!
  @IBOutlet weak var comparisonLabel: NSTextField!
  @IBOutlet weak var source: NSPopUpButton!
  @IBOutlet weak var comparison: NSPopUpButton!
  @IBOutlet weak var sourceScroll: NSScrollView!
  @IBOutlet weak var comparisonScroll: NSScrollView!
  @IBOutlet weak var unit: NSPopUpButton!
  @IBOutlet weak var scope: NSPopUpButton!
  @IBOutlet weak var target: NSPopUpButton!
  @IBOutlet weak var placement: NSPopUpButton!
  @IBOutlet weak var unitLabel: NSTextField!
  @IBOutlet weak var scopeLabel: NSTextField!
  @IBOutlet weak var targetLabel: NSTextField!
  @IBOutlet weak var placementLabel: NSTextField!
  @IBOutlet weak var more: NSButton!
  @IBOutlet weak var compare: NSButton!
  @IBOutlet weak var reviewButton: NSButton!
  @IBOutlet weak var closeButton: NSButton!
  @IBOutlet weak var applyButton: NSButton!
  @IBOutlet weak var status: NSTextField!

  private var history: WorkHistorySession?
  private var apply: ((WorkPreview) throws -> Void)?
  private var selection = DocumentHistorySelection()
  private var original: WorkVersion?
  private var compared: WorkVersion?
  private var preview: WorkPreview?
  private var trace: ParagraphTrace?
  private var sourceTitle = ""
  private var comparisonTitle = ""
  private var loadedRevision: Int64?
  private var replacements: Set<FolioIdentifier> = []
  private var insertion: Int?

  static func make(history: WorkHistorySession, checkpoint: UUID? = nil,
                   apply: @escaping (WorkPreview) throws -> Void) throws -> WorkHistoryBrowser {
    let storyboard = NSStoryboard(name: "Editor", bundle: WorkStore.bundle)
    guard let browser = storyboard.instantiateController(withIdentifier: "HistoryBrowser")
      as? WorkHistoryBrowser else { throw WorkHistoryError.invalidPackage }
    browser.history = history
    browser.apply = apply
    _ = browser.view
    try browser.appendPage()
    if let checkpoint, let index = browser.selection.versions.firstIndex(where: { $0.id == checkpoint }) {
      browser.source.selectItem(at: index)
    }
    browser.compareVersions(nil)
    return browser
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    closeButton.keyEquivalent = "\u{1b}"
    closeButton.keyEquivalentModifierMask = []
    reviewButton.identifier = NSUserInterfaceItemIdentifier("history.preview")
    applyButton.identifier = NSUserInterfaceItemIdentifier("history.restore")
    sourceTitle = sourceLabel.stringValue
    comparisonTitle = comparisonLabel.stringValue
    comparison.addItem(withTitle: HistoryText.current)
    for (picker, label) in [(source, sourceLabel), (comparison, comparisonLabel), (unit, unitLabel),
                            (scope, scopeLabel), (target, targetLabel), (placement, placementLabel),
    ] {
      picker?.setAccessibilityLabel(label?.stringValue)
    }
    for scroll in [sourceScroll, comparisonScroll] {
      guard let text = scroll?.documentView as? NSTextView else { continue }
      text.isEditable = false
      text.allowsUndo = false
      text.textContainerInset = NSSize(width: 14, height: 12)
      text.textContainer?.widthTracksTextView = true
    }
    applyButton.isEnabled = false
  }

  private func appendPage() throws {
    guard let history else { return }
    let page = try history.checkpointPage(after: selection.nextCursor, limit: 100)
    var position = selection.versions.count
    for entry in page.versions {
      position += 1
      let title = "\(position)   \(entry.name)   ·   \(entry.recordedAt.formatted())"
      source.addItem(withTitle: title)
      comparison.addItem(withTitle: title)
    }
    selection.append(page)
    more.isEnabled = page.nextCursor != nil
  }

  @IBAction func loadMore(_ sender: Any?) {
    do { try appendPage() } catch { status.stringValue = error.localizedDescription }
  }

  @IBAction func changeVersion(_ sender: Any?) { compareVersions(sender) }

  @IBAction func compareVersions(_ sender: Any?) {
    resetPreview()
    reviewButton.isEnabled = false
    original = nil
    compared = nil
    trace = nil
    guard let history, selection.versions.indices.contains(source.indexOfSelectedItem) else {
      status.stringValue = HistoryText.empty
      return
    }
    selection.source = selection.versions[source.indexOfSelectedItem].id
    let other = comparison.indexOfSelectedItem - 1
    selection.comparison = selection.versions.indices.contains(other) ? selection.versions[other].id : nil
    do {
      let first = try history.version(selection.source)
      let second = try history.version(selection.comparison)
      original = first
      compared = second
      loadedRevision = history.revision
      trace = try? history.ancestry(from: first, to: second)
      show(first.state, second.state, trace: trace)
      unit.removeAllItems()
      target.removeAllItems()
      populate(unit, from: first.state.manuscript)
      populate(target, from: history.committedManuscript)
      rebuildScope()
      status.stringValue = trace == nil ? HistoryText.gap : HistoryText.choose
    } catch {
      clearPanes()
      status.stringValue = error.localizedDescription
    }
  }

}

// MARK: - Restoration controls

extension WorkHistoryBrowser {
  private func populate(_ picker: NSPopUpButton, from manuscript: Manuscript) {
    for (index, value) in manuscript.units.enumerated() {
      picker.addItem(withTitle: "\(index + 1)   \(value.title)")
    }
  }

  private var selectedUnit: TextUnit? {
    guard let units = original?.state.manuscript.units, units.indices.contains(unit.indexOfSelectedItem)
    else { return nil }
    return units[unit.indexOfSelectedItem]
  }

  private var destination: TextUnit? {
    guard let units = history?.committedManuscript.units, units.indices.contains(target.indexOfSelectedItem)
    else { return nil }
    return units[target.indexOfSelectedItem]
  }

  private var selectedParagraph: TextParagraph? {
    let index = scope.indexOfSelectedItem - 2
    guard let paragraphs = selectedUnit?.paragraphs, paragraphs.indices.contains(index) else { return nil }
    return paragraphs[index]
  }

  private func rebuildScope() {
    guard let selectedUnit, let history else { return }
    scope.removeAllItems()
    scope.addItems(withTitles: [HistoryText.whole, HistoryText.singleUnit])
    for (index, paragraph) in selectedUnit.paragraphs.enumerated() {
      scope.addItem(withTitle: "¶ \(index + 1)   \(paragraph.string.prefix(48))")
    }
    if let index = history.committed.units.firstIndex(where: { $0.identifier == selectedUnit.identifier }) {
      target.selectItem(at: index)
    }
    scope.selectItem(at: 1)
    rebuildPlacement()
  }

  private func rebuildPlacement() {
    replacements = []
    insertion = nil
    placement.removeAllItems()
    target.isEnabled = selectedParagraph != nil
    placement.isEnabled = target.isEnabled
    reviewButton.isEnabled = original != nil && selectedParagraph == nil
    guard let paragraph = selectedParagraph, let destination, let original, let history else { return }
    let lineage = selection.comparison == nil ? trace : try? history.ancestry(from: original, to: history.version(nil))
    placement.addItem(withTitle: HistoryText.pick)
    for (index, value) in destination.paragraphs.enumerated() {
      let related = lineage?.related(paragraph.identifier, value.identifier) == true
      let hint = related ? " · \(HistoryText.related)" : ""
      placement.addItem(withTitle: "\(HistoryText.replace) \(index + 1)\(hint)   \(value.string.prefix(46))")
    }
    placement.menu?.addItem(.separator())
    placement.addItem(withTitle: HistoryText.insert)
    for (index, value) in destination.paragraphs.enumerated() {
      placement.addItem(withTitle: "\(HistoryText.after) \(index + 1)   \(value.string.prefix(46))")
    }
    status.stringValue = lineage == nil ? HistoryText.gap : HistoryText.manual
  }

  private func pickPlacement() {
    guard let paragraphs = destination?.paragraphs else { return }
    let choice = placement.indexOfSelectedItem
    if choice > 0 && choice <= paragraphs.count {
      insertion = nil
      let id = paragraphs[choice - 1].identifier
      if !replacements.insert(id).inserted { replacements.remove(id) }
    } else if choice >= paragraphs.count + 2 {
      replacements = []
      insertion = choice - paragraphs.count - 2
    } else {
      replacements = []
      insertion = nil
    }
    reviewButton.isEnabled = insertion != nil || !replacements.isEmpty
    for (offset, paragraph) in paragraphs.enumerated() {
      guard let item = placement.item(at: offset + 1) else { continue }
      let title = item.title.hasPrefix("✓ ") ? String(item.title.dropFirst(2)) : item.title
      item.title = replacements.contains(paragraph.identifier) ? "✓ " + title : title
    }
    if insertion == nil {
      placement.item(at: 0)?.title = replacements.isEmpty ? HistoryText.pick :
        "\(HistoryText.replaced) (\(replacements.count))"
      placement.selectItem(at: 0)
    }
  }

  @IBAction func changeScope(_ sender: NSPopUpButton) {
    guard loadedRevision == history?.revision else { compareVersions(nil); return }
    if preview != nil, let original, let compared {
      resetPreview()
      show(original.state, compared.state, trace: trace)
    }
    if sender === placement {
      pickPlacement()
      status.stringValue = HistoryText.manual
    } else if sender === unit {
      rebuildScope()
    } else {
      rebuildPlacement()
    }
    if selectedParagraph == nil {
      status.stringValue = trace == nil ? HistoryText.gap : HistoryText.choose
    }
  }

  private func restoration() throws -> WorkRestoration {
    guard let selectedUnit else { throw WorkHistoryError.busy }
    if scope.indexOfSelectedItem == 0 { return .work }
    if scope.indexOfSelectedItem == 1 { return .unit(selectedUnit.identifier) }
    guard let selectedParagraph, let destination, !replacements.isEmpty || insertion != nil else {
      throw WorkHistoryError.rejected
    }
    return .paragraph(selectedParagraph.identifier, into: destination.identifier,
                      replacing: replacements, insertion: insertion ?? 0)
  }

  @IBAction func review(_ sender: Any?) {
    guard let original, let history, loadedRevision == history.revision else {
      compareVersions(nil)
      status.stringValue = HistoryText.invalid
      return
    }
    resetPreview()
    do {
      let change = try history.preview(original, selection: restoration())
      preview = change
      sourceLabel.stringValue = HistoryText.prior
      comparisonLabel.stringValue = HistoryText.proposed
      source.isEnabled = false
      comparison.isEnabled = false
      show(history.committedState, change.result, trace: nil)
      applyButton.isEnabled = change.result != history.committedState
      status.stringValue = applyButton.isEnabled ? HistoryText.check : HistoryText.same
    } catch { status.stringValue = error.localizedDescription }
  }

  private func resetPreview() {
    source.isEnabled = true
    comparison.isEnabled = true
    preview = nil
    applyButton.isEnabled = false
    sourceLabel.stringValue = sourceTitle
    comparisonLabel.stringValue = comparisonTitle
  }

  private func clearPanes() {
    for pane in [sourceScroll, comparisonScroll] { (pane?.documentView as? NSTextView)?.string = "" }
  }

  private func show(_ left: WorkHistoryState, _ right: WorkHistoryState, trace: ParagraphTrace?) {
    for (pane, label, earlier) in [(sourceScroll, sourceLabel, true), (comparisonScroll, comparisonLabel, false)] {
      guard let text = pane?.documentView as? NSTextView else { continue }
      text.setAccessibilityLabel(label?.stringValue)
      text.textStorage?.setAttributedString(WorkComparison.render(
        earlier ? left : right, against: earlier ? right : left, trace: trace, earlier: earlier))
      text.scrollToBeginningOfDocument(nil)
    }
  }

  @IBAction func applySelection(_ sender: Any?) {
    guard let preview, let apply, applyButton.isEnabled else { return }
    guard let history, history.canSave, history.revision == preview.revision,
      history.availability.generation == preview.generation else {
      compareVersions(nil)
      status.stringValue = HistoryText.invalid
      return
    }
    do {
      try apply(preview)
      dismissBrowser(nil)
    } catch { status.stringValue = error.localizedDescription }
  }

  override func cancelOperation(_ sender: Any?) { dismissBrowser(sender) }

  @IBAction func dismissBrowser(_ sender: Any?) {
    guard let window = view.window else { return }
    window.sheetParent?.endSheet(window)
  }
}
