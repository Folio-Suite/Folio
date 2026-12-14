// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import FolioKit
import Foundation

enum HistoryText {
  static let browse = NSLocalizedString(
    "history.browser.browse", tableName: nil, bundle: WorkStore.bundle, value: "Browse Checkpoints…",
    comment: "Write checkpoint comparison and restoration. browse label or guidance.")
  static let current = NSLocalizedString(
    "history.browser.current", tableName: nil, bundle: WorkStore.bundle, value: "Current Work",
    comment: "Write checkpoint comparison and restoration. current label or guidance.")
  static let prior = NSLocalizedString(
    "history.browser.prior", tableName: nil, bundle: WorkStore.bundle, value: "Before restoration",
    comment: "Write checkpoint comparison and restoration. prior label or guidance.")
  static let proposed = NSLocalizedString(
    "history.browser.proposed", tableName: nil, bundle: WorkStore.bundle, value: "After restoration",
    comment: "Write checkpoint comparison and restoration. proposed label or guidance.")
  static let insert = NSLocalizedString(
    "history.browser.insert", tableName: nil, bundle: WorkStore.bundle, value: "Insert at beginning",
    comment: "Write checkpoint comparison and restoration. insert label or guidance.")
  static let after = NSLocalizedString(
    "history.browser.after", tableName: nil, bundle: WorkStore.bundle, value: "Insert after ¶",
    comment: "Write checkpoint comparison and restoration. after label or guidance.")
  static let replace = NSLocalizedString(
    "history.browser.replace", tableName: nil, bundle: WorkStore.bundle, value: "Replace ¶",
    comment: "Write checkpoint comparison and restoration. replace label or guidance.")
  static let selected = NSLocalizedString(
    "history.browser.selected", tableName: nil, bundle: WorkStore.bundle, value: "Selected paragraphs",
    comment: "Write checkpoint comparison and restoration. selected label or guidance.")
  static let whole = NSLocalizedString(
    "history.browser.whole", tableName: nil, bundle: WorkStore.bundle, value: "Entire Work",
    comment: "Write checkpoint comparison and restoration. whole label or guidance.")
  static let singleUnit = NSLocalizedString(
    "history.browser.singleUnit", tableName: nil, bundle: WorkStore.bundle, value: "Content Unit",
    comment: "Write checkpoint comparison and restoration. singleUnit label or guidance.")
  static let related = NSLocalizedString(
    "history.browser.related", tableName: nil, bundle: WorkStore.bundle, value: "Related",
    comment: "Write checkpoint comparison and restoration. related label or guidance.")
  static let added = NSLocalizedString(
    "history.browser.added", tableName: nil, bundle: WorkStore.bundle, value: "Added",
    comment: "Paragraph only present on the right side of the comparison.")
  static let removed = NSLocalizedString(
    "history.browser.removed", tableName: nil, bundle: WorkStore.bundle, value: "Removed",
    comment: "Paragraph only present on the left side of the comparison.")
  static let changed = NSLocalizedString(
    "history.browser.changed", tableName: nil, bundle: WorkStore.bundle, value: "Changed",
    comment: "Text or formatting changed in this paragraph.")
  static let split = NSLocalizedString(
    "history.browser.split", tableName: nil, bundle: WorkStore.bundle, value: "Split",
    comment: "Write checkpoint comparison and restoration. split label or guidance.")
  static let merge = NSLocalizedString(
    "history.browser.merge", tableName: nil, bundle: WorkStore.bundle, value: "Merged",
    comment: "Write checkpoint comparison and restoration. merge label or guidance.")
  static let bold = NSLocalizedString(
    "history.browser.bold", tableName: nil, bundle: WorkStore.bundle, value: "Bold",
    comment: "Write checkpoint comparison and restoration. bold label or guidance.")
  static let italic = NSLocalizedString(
    "history.browser.italic", tableName: nil, bundle: WorkStore.bundle, value: "Italic",
    comment: "Write checkpoint comparison and restoration. italic label or guidance.")
  static let underline = NSLocalizedString(
    "history.browser.underline", tableName: nil, bundle: WorkStore.bundle, value: "Underline",
    comment: "Write checkpoint comparison and restoration. underline label or guidance.")
  static let strike = NSLocalizedString(
    "history.browser.strike", tableName: nil, bundle: WorkStore.bundle, value: "Strikethrough",
    comment: "Write checkpoint comparison and restoration. strike label or guidance.")
  static let normal = NSLocalizedString(
    "history.browser.normal", tableName: nil, bundle: WorkStore.bundle, value: "No emphasis",
    comment: "Write checkpoint comparison and restoration. normal label or guidance.")
  static let stress = NSLocalizedString(
    "history.browser.stress", tableName: nil, bundle: WorkStore.bundle, value: "Emphasis",
    comment: "Write checkpoint comparison and restoration. stress label or guidance.")
  static let strong = NSLocalizedString(
    "history.browser.strong", tableName: nil, bundle: WorkStore.bundle, value: "Strong Emphasis",
    comment: "Write checkpoint comparison and restoration. strong label or guidance.")
  static let veryStrong = NSLocalizedString(
    "history.browser.veryStrong", tableName: nil, bundle: WorkStore.bundle, value: "Very Strong Emphasis",
    comment: "Write checkpoint comparison and restoration. veryStrong label or guidance.")
  static let natural = NSLocalizedString(
    "history.browser.natural", tableName: nil, bundle: WorkStore.bundle, value: "Natural alignment",
    comment: "Write checkpoint comparison and restoration. natural label or guidance.")
  static let left = NSLocalizedString(
    "history.browser.left", tableName: nil, bundle: WorkStore.bundle, value: "Left aligned",
    comment: "Write checkpoint comparison and restoration. left label or guidance.")
  static let right = NSLocalizedString(
    "history.browser.right", tableName: nil, bundle: WorkStore.bundle, value: "Right aligned",
    comment: "Write checkpoint comparison and restoration. right label or guidance.")
  static let center = NSLocalizedString(
    "history.browser.center", tableName: nil, bundle: WorkStore.bundle, value: "Centered",
    comment: "Write checkpoint comparison and restoration. center label or guidance.")
  static let justified = NSLocalizedString(
    "history.browser.justified", tableName: nil, bundle: WorkStore.bundle, value: "Justified",
    comment: "Write checkpoint comparison and restoration. justified label or guidance.")
  static let choose = NSLocalizedString(
    "history.browser.choose", tableName: nil, bundle: WorkStore.bundle,
    value: "Select a paragraph to recover, a Content Unit, or the entire Work.",
    comment: "Write checkpoint comparison and restoration. choose label or guidance.")
  static let gap = NSLocalizedString(
    "history.browser.gap", tableName: nil, bundle: WorkStore.bundle,
    value: "Paragraph ancestry is unavailable. Compare the snapshots and choose a destination manually.",
    comment: "Write checkpoint comparison and restoration. gap label or guidance.")
  static let manual = NSLocalizedString(
    "history.browser.manual", tableName: nil, bundle: WorkStore.bundle,
    value: "Choose one or more paragraphs to replace, or insert a separate copy.",
    comment: "Write checkpoint comparison and restoration. manual label or guidance.")
  static let check = NSLocalizedString(
    "history.browser.check", tableName: nil, bundle: WorkStore.bundle,
    value: "Review changes to the current Work. Restore applies them as one undoable edit.",
    comment: "Write checkpoint comparison and restoration. check label or guidance.")
  static let same = NSLocalizedString(
    "history.browser.same", tableName: nil, bundle: WorkStore.bundle,
    value: "The proposed restoration would leave the current Work unchanged.",
    comment: "Write checkpoint comparison and restoration. same label or guidance.")
  static let empty = NSLocalizedString(
    "history.browser.empty", tableName: nil, bundle: WorkStore.bundle,
    value: "Create a checkpoint to start comparing versions.",
    comment: "Write checkpoint comparison and restoration. empty label or guidance.")
  static let invalid = NSLocalizedString(
    "history.browser.invalid", tableName: nil, bundle: WorkStore.bundle,
    value: "This preview is out of date. Compare the versions again.",
    comment: "Write checkpoint comparison and restoration. invalid label or guidance.")
  static let pick = NSLocalizedString(
    "history.browser.pick", tableName: nil, bundle: WorkStore.bundle, value: "Choose destination…",
    comment: "Write checkpoint comparison and restoration. pick label or guidance.")
  static let replaced = NSLocalizedString(
    "history.browser.replaced", tableName: nil, bundle: WorkStore.bundle, value: "Replace selected paragraphs",
    comment: "Write checkpoint comparison and restoration. replaced label or guidance.")
  static func alignment(_ value: ParagraphAlignment) -> String {
    switch value {
    case .natural: natural
    case .left: left
    case .right: right
    case .center: center
    case .justified: justified
    }
  }

  static func emphasis(_ value: TextEmphasis) -> String {
    switch value {
    case .none: normal
    case .emphasis: stress
    case .strongEmphasis: strong
    case .veryStrongEmphasis: veryStrong
    }
  }
}
