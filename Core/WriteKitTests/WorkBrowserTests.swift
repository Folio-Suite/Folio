// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import FolioKit
import UndoKit
@testable import WriteKit
import XCTest

@MainActor final class WorkBrowserTests: XCTestCase {
  private func paragraph(_ text: String, id: FolioIdentifier = .make()) -> TextParagraph {
    TextParagraph(identifier: id, runs: [TextRun(string: text, emphasis: .none)])
  }

  private func manuscript(_ work: Work, _ paragraphs: [TextParagraph], title: String = "Chapter") throws -> Manuscript {
    try Manuscript(identifier: work.manuscriptIdentifier, units: [
      TextUnit(identifier: work.text.identifier, title: title, paragraphs: paragraphs),
    ])
  }

  func testRenameCostsDoNotScaleWithUnrelatedTextAndStaleValuesAreRefused() async throws {
    let work = Work()
    let text = paragraph("Start", id: work.text.paragraphs[0].identifier)
    let second = try TextUnit(identifier: .make(), title: "Other",
      paragraphs: [paragraph(String(repeating: "unrelated text", count: 40_000))])
    let original = try manuscript(work, [text])
    let renamed = try manuscript(work, [text], title: "New")
    func state(_ value: Manuscript, extra: [TextUnit]) throws -> WorkHistoryState {
      WorkHistoryState(manuscript: try Manuscript(identifier: value.identifier, units: value.units + extra),
                       resources: [])
    }
    let short = try WorkHistoryChange(before: state(original, extra: []), after: state(renamed, extra: []))
    let start = try state(original, extra: [second])
    let end = try state(renamed, extra: [second])
    let change = WorkHistoryChange(before: start, after: end)
    XCTAssertEqual(try WorkHistoryAdapter.encodeChange(short).data.count,
                   try WorkHistoryAdapter.encodeChange(change).data.count)
    XCTAssertEqual(try change.applying(to: start), end)
    XCTAssertEqual(try change.inverse.applying(to: end), start)
    XCTAssertThrowsError(try change.applying(to: end))
    work.manuscript = start.manuscript
    let history = try work.enableHistory()
    try await history.submit(manuscript: end.manuscript)
    let group = try XCTUnwrap(history.engine?.readIdentity().latestGroupID)
    let receipt = try XCTUnwrap(WorkStore.historyReceipt(at: history.hostStore, commandID: group))
    XCTAssertLessThan(receipt.evidence.count, 1_024)
    XCTAssertEqual(try WorkStore.readStore(at: history.hostStore).revision, 1)
    try await history.undo()
    XCTAssertEqual(work.manuscript, start.manuscript)
    try await history.redo()
    XCTAssertEqual(work.manuscript, end.manuscript)
    try await history.close()
  }

  func testSplitComparisonAndSelectiveRecoverySurviveReopening() async throws {
    let work = Work()
    let history = try work.enableHistory()
    let first = paragraph("Door. Home.")
    let neighbor = paragraph("Neighbor.")
    try await history.submit(manuscript: manuscript(work, [first, neighbor]))
    let sourceID = try await history.createCheckpoint(name: "First")
    let split = [paragraph("Door.", id: first.identifier), paragraph("Home."), neighbor]
    let live = try manuscript(work, split, title: "Later title")
    try await history.submit(manuscript: live)
    let splitID = try await history.createCheckpoint(name: "Second")
    let original = try history.version(sourceID)
    let later = try history.version(splitID)
    let position = history.availability
    let trace = try history.ancestry(from: original, to: later)
    XCTAssertTrue(trace.related(first.identifier, split[1].identifier))
    XCTAssertFalse(trace.related(first.identifier, neighbor.identifier))
    let inverse = try history.ancestry(from: later, to: original)
    XCTAssertTrue(inverse.related(split[1].identifier, first.identifier))
    let labels = WorkComparison.render(original.state, against: later.state, trace: trace, earlier: true)
    XCTAssertTrue(labels.string.contains(HistoryText.split + " ↔ ¶ 1, ¶ 2"))
    let selection = WorkRestoration.paragraph(first.identifier, into: work.text.identifier,
      replacing: Set(split.prefix(2).map(\.identifier)), insertion: 0)
    let preview = try history.preview(original, selection: selection)
    XCTAssertEqual(work.manuscript, live)
    XCTAssertEqual(history.availability, position)
    try await history.restore(preview)
    XCTAssertEqual(work.text.paragraphs, [first, neighbor])
    XCTAssertEqual(work.text.title, "Later title")
    let merged = try history.ancestry(from: later, to: history.version(nil))
    XCTAssertTrue(merged.related(split[1].identifier, first.identifier))
    XCTAssertEqual(try history.engine?.historyPage(limit: 20).last?.restorationOrigin, sourceID)
    let opened = try Work(fileWrapper: work.fileWrapper())
    let resumed = try XCTUnwrap(opened.history)
    try await resumed.reconcile()
    try await resumed.undo()
    XCTAssertEqual(opened.manuscript, live)
    try await resumed.redo()
    XCTAssertEqual(opened.text.paragraphs, [first, neighbor])
    try await resumed.close()
    try await history.close()
  }

  func testInsertionAndStalePreviewNeverOverwriteNewerEdits() async throws {
    let work = Work()
    let history = try work.enableHistory()
    let first = paragraph("Original")
    try await history.submit(manuscript: manuscript(work, [first]))
    let id = try await history.createCheckpoint(name: "Start")
    let snapshot = try history.version(id)
    let preview = try history.preview(snapshot, selection: .paragraph(
      first.identifier, into: work.text.identifier, replacing: [], insertion: 1))
    let copy = preview.result.manuscript.units[0].paragraphs[1]
    XCTAssertEqual(first.runs, copy.runs)
    XCTAssertNotEqual(first.identifier, copy.identifier)
    let newer = try manuscript(work, [paragraph("Newer")])
    try await history.submit(manuscript: newer)
    do {
      try await history.restore(preview)
      XCTFail("An outdated preview must not commit")
    } catch WorkHistoryError.busy {}
    XCTAssertEqual(work.manuscript, newer)
    try await history.close()
  }

  func testCheckpointSheetComparesEquivalentLookingMarkupAndGuardsApply() async throws {
    let work = Work()
    let history = try work.enableHistory()
    let id = work.text.paragraphs[0].identifier
    let italic = TextParagraph(identifier: id, runs: [
      TextRun(string: "alone", emphasis: .none, presentation: TextPresentation(italic: true)),
    ])
    let emphasis = TextParagraph(identifier: id, runs: [TextRun(string: "alone", emphasis: .emphasis)])
    try await history.submit(manuscript: manuscript(work, [italic]))
    let first = try await history.createCheckpoint(name: "Version")
    try await history.submit(manuscript: manuscript(work, [emphasis]))
    let second = try await history.createCheckpoint(name: "Version")
    let page = try history.checkpointPage(limit: 1)
    XCTAssertEqual(page.versions.first?.id, first)
    XCTAssertEqual(try history.checkpointPage(after: page.nextCursor).versions.first?.id, second)
    var proposal: WorkPreview?
    let browser = try WorkHistoryBrowser.make(history: history) { proposal = $0 }
    let left = try XCTUnwrap(browser.sourceScroll.documentView as? NSTextView)
    let right = try XCTUnwrap(browser.comparisonScroll.documentView as? NSTextView)
    XCTAssertTrue(left.string.contains(HistoryText.italic))
    XCTAssertTrue(right.string.contains(HistoryText.stress))
    XCTAssertFalse(browser.applyButton.isEnabled)
    browser.scope.selectItem(at: 2)
    browser.changeScope(browser.scope)
    browser.placement.selectItem(at: 1)
    browser.changeScope(browser.placement)
    browser.review(nil)
    XCTAssertTrue(browser.applyButton.isEnabled)
    browser.applySelection(nil)
    XCTAssertEqual(proposal?.result.manuscript.units.first?.paragraphs, [italic])
    XCTAssertEqual(work.text.paragraphs, [emphasis])
    try await history.close()
  }

  func testWordHighlightUsesUTF16AndKeepsSurroundingWords() {
    let before = paragraph("👩🏽‍🚀 walked home alone.")
    let after = paragraph("👩🏽‍🚀 walked home together.")
    let changes = InlineComparison(before, after)
    XCTAssertEqual(changes.left.map { (before.string as NSString).substring(with: $0) }, ["alone"])
    XCTAssertEqual(changes.right.map { (after.string as NSString).substring(with: $0) }, ["together"])
  }
}

extension WorkBrowserTests {
  func testRichTextAndMoveReverseIndependentlyAfterReopening() async throws {
    let work = Work()
    let padding = String(repeating: "Unaffected words ", count: 6_000)
    let first = TextRun(string: "Keep", emphasis: .strongEmphasis, presentation: TextPresentation(bold: true))
    let mixed = TextParagraph(identifier: .make(), runs: [first,
      TextRun(string: " this " + padding, emphasis: .emphasis, presentation: TextPresentation(italic: true)),
    ])
    let bold = TextParagraph(identifier: mixed.identifier, runs: [first,
      TextRun(string: " this ", emphasis: .emphasis, presentation: TextPresentation(bold: true, italic: true)),
      TextRun(string: padding, emphasis: .emphasis, presentation: TextPresentation(italic: true)),
    ])
    let other = TextUnit.makeEmpty()
    func value(_ paragraph: TextParagraph, moved: Bool = false) throws -> Manuscript {
      let unit = try TextUnit(identifier: work.text.identifier, title: "One", paragraphs: [paragraph])
      return try Manuscript(identifier: work.manuscriptIdentifier, units: moved ? [other, unit] : [unit, other])
    }
    let original = try value(mixed)
    let formatted = try value(bold)
    let moved = try value(bold, moved: true)
    work.manuscript = original
    let history = try work.enableHistory()
    try await history.submit(manuscript: formatted)
    let group = try XCTUnwrap(history.engine?.readIdentity().latestGroupID)
    let receipt = try XCTUnwrap(WorkStore.historyReceipt(at: history.hostStore, commandID: group))
    XCTAssertLessThan(receipt.evidence.count, 2_048)
    try await history.submit(manuscript: moved)
    let reopened = try Work(fileWrapper: work.fileWrapper())
    let session = try XCTUnwrap(reopened.history)
    try await session.reconcile()
    XCTAssertEqual(reopened.manuscript, moved)
    try await session.undo()
    XCTAssertEqual(reopened.manuscript, formatted)
    try await session.undo()
    XCTAssertEqual(reopened.manuscript, original)
    try await session.redo()
    try await session.redo()
    XCTAssertEqual(reopened.manuscript, moved)
    try await session.close()
    try await history.close()
  }

  func testBrowserPagesPastOneHundredAndComparesAcrossRecordingGap() async throws {
    let work = Work()
    let history = try work.enableHistory()
    try await history.submit(manuscript: manuscript(work, [paragraph("Earlier")]))
    for index in 1...100 { _ = try await history.createCheckpoint(name: "Draft \(index)") }
    try await history.setRecording(.off)
    try await history.submit(manuscript: manuscript(work, [paragraph("Changed while Off")]))
    try await history.setRecording(.on)
    try await history.submit(manuscript: manuscript(work, [paragraph("Latest")]))
    _ = try await history.createCheckpoint(name: "Later")
    let position = history.availability
    let browser = try WorkHistoryBrowser.make(history: history) { _ in XCTFail("Cancel must not commit") }
    XCTAssertEqual(browser.source.numberOfItems, 100)
    browser.loadMore(nil)
    XCTAssertGreaterThan(browser.source.numberOfItems, 100)
    browser.comparison.selectItem(at: browser.comparison.numberOfItems - 1)
    browser.changeVersion(nil)
    XCTAssertEqual(browser.status.stringValue, HistoryText.gap)
    XCTAssertEqual((browser.sourceScroll.documentView as? NSTextView)?.string.contains("Earlier"), true)
    XCTAssertEqual((browser.comparisonScroll.documentView as? NSTextView)?.string.contains("Latest"), true)
    browser.scope.selectItem(at: 2)
    browser.changeScope(browser.scope)
    XCTAssertFalse(browser.placement.itemTitles.contains { $0.contains(HistoryText.related) })
    browser.placement.selectItem(at: 1)
    browser.changeScope(browser.placement)
    browser.review(nil)
    XCTAssertTrue(browser.applyButton.isEnabled)
    browser.cancelOperation(nil)
    XCTAssertEqual(history.availability, position)
    XCTAssertEqual(work.text.string, "Latest")
    try await history.close()
  }

  func testDivergentRenameRestoresUnitAndPreservesDisplacedTitle() async throws {
    let work = Work()
    let text = work.text.paragraphs
    let history = try work.enableHistory()
    try await history.submit(manuscript: manuscript(work, text, title: "A"))
    let id = try await history.createCheckpoint(name: "First")
    try await history.undo()
    try await history.submit(manuscript: manuscript(work, text, title: "B"))
    let second = try await history.createCheckpoint(name: "Second")
    let left = try history.version(id)
    _ = try history.ancestry(from: left, to: history.version(second))
    let preview = try history.preview(left, selection: .unit(work.text.identifier))
    try await history.restore(preview)
    XCTAssertEqual(work.text.title, "A")
    let reopened = try Work(fileWrapper: work.fileWrapper())
    let session = try XCTUnwrap(reopened.history)
    try await session.reconcile()
    try await session.undo()
    XCTAssertEqual(reopened.text.title, "B")
    try await session.close()
    try await history.close()
  }

  func testRefuseEarlierHistoryWithoutTouchingPackage() async throws {
    let work = Work()
    let history = try work.enableHistory()
    try await history.reconcile()
    let package = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: package) }
    try work.fileWrapper().write(to: package, options: .atomic, originalContentsURL: nil)
    let manifest = package.appendingPathComponent("Package.json")
    let current = try String(contentsOf: manifest, encoding: .utf8)
    XCTAssertTrue(current.contains("durable-history-v2"))
    try current.replacingOccurrences(of: "durable-history-v2", with: "durable-history-v1")
      .write(to: manifest, atomically: true, encoding: .utf8)
    let original = try FileWrapper(url: package, options: .immediate)
    XCTAssertThrowsError(try Work(contentsOf: package)) { error in
      XCTAssertEqual(error as? WorkHistoryError, .unsupportedHistory)
    }
    XCTAssertTrue(original.matchesContents(of: package))
    try await history.close()
  }
}

extension WorkBrowserTests {
  func testBothEffectDirectionsHaveIndependentGroupBudgets() throws {
    func effect(_ undo: Int, _ redo: Int) -> HistoryEffect {
      HistoryEffect(memberID: UUID(),
        undo: HistoryPayload(family: "example", data: Data(count: undo)),
        redo: HistoryPayload(family: "example", data: Data(count: redo)), resources: [])
    }
    let first = effect(5, 6)
    XCTAssertNoThrow(try WorkHistoryAdapter.validateEffects([first, effect(5, 4)], limit: 10))
    XCTAssertThrowsError(try WorkHistoryAdapter.validateEffects([first, effect(6, 4)], limit: 10))
    XCTAssertThrowsError(try WorkHistoryAdapter.validateEffects([first, effect(5, 5)], limit: 10))
  }

  func testWholeGroupIsRefusedBeforeSavingAndExactRetryIsIdempotent() async throws {
    let work = Work()
    let history = try work.enableHistory()
    try await history.reconcile()
    let initial = history.committedState
    let next = WorkHistoryState(manuscript: try manuscript(work, work.text.paragraphs, title: "A"), resources: [])
    let end = WorkHistoryState(manuscript: try manuscript(work, work.text.paragraphs, title: "B"), resources: [])
    let generation = try XCTUnwrap(history.availability.generation)
    let first = try WorkHistoryAdapter.encodeChange(WorkHistoryChange(before: initial, after: next, revision: 0))
    let second = try WorkHistoryAdapter.encodeChange(WorkHistoryChange(before: next, after: end, revision: 0))
    func delivery(_ sequence: Int64) -> HistoryDelivery {
      HistoryDelivery(token: HistoryToken(scope: history.registration.scope, generation: generation,
        sequence: sequence, command: UUID()), kind: .command, members: [
          HistoryMember(payload: first), HistoryMember(payload: second),
        ], restorationOrigin: nil)
    }
    let limited = WorkHistoryAdapter(session: history, payloadLimit: max(first.data.count, second.data.count))
    let rejected = delivery(1)
    guard case .rejected = await limited.deliver(rejected) else {
      XCTFail("Group exceeds limit")
      return
    }
    XCTAssertEqual(try WorkStore.readStore(at: history.hostStore).revision, 0)
    XCTAssertEqual(work.manuscript, initial.manuscript)
    let adapter = WorkHistoryAdapter(session: history)
    let accepted = delivery(2)
    guard case .accepted(let effects) = await adapter.deliver(accepted) else {
      XCTFail("Expected acceptance")
      return
    }
    history.committed = initial.manuscript
    work.manuscript = initial.manuscript
    guard case .accepted(let replay) = await adapter.outcome(for: accepted.token) else {
      XCTFail("No receipt")
      return
    }
    XCTAssertEqual(replay, effects)
    XCTAssertEqual(work.manuscript, end.manuscript)
    guard case .accepted = await adapter.deliver(accepted) else {
      XCTFail("Retry lost receipt")
      return
    }
    guard case .rejected = await adapter.deliver(delivery(3)) else {
      XCTFail("Stale revision")
      return
    }
    XCTAssertEqual(try WorkStore.readStore(at: history.hostStore).revision, 1)
    try await history.close()
  }
}
