# ``WriteKit``

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Write's Work model, native editor, and persistence boundary.

## Overview

WriteKit owns supported Work and Manuscript behavior, private Core Data package persistence, and reusable AppKit editing. The Write application hosts the document lifecycle, saving, and the document's shared undo manager.

## Current support

``Work`` reads and writes the current native Core Data package and owns a FolioKit `Manuscript` value. A Manuscript contains a flat, ordered list of text Content Units. ``ManuscriptViewController`` provides a sidebar and retained per-unit editors. ``EditorViewController`` edits text and formatting on the main actor, and routes native typing and semantic formatting through the host's undo manager.

The editor supports semantic emphasis categories separately from explicit bold, italic, underline, and strikethrough. It provides formatting-conflict warnings, conversion and dismissal actions, and internal copy/paste that preserves supported formatting with independent text identities. External paste imports plain text.

### Embed the Manuscript editor

Create and use the editor on the main actor. The controller retains the Work
and its per-unit editors. The host retains the resulting window controller
and owns the document's undo and save boundaries. Callback closures are retained;
capture a retaining host weakly to avoid reference cycles.

```swift
import AppKit
import FolioKit
import WriteKit

@MainActor
func makeUnsavedWindow() -> NSWindowController {
    let work = Work()
    let undoManager = UndoManager()
    let editor = ManuscriptViewController.make(work: work, undoManager: undoManager)
    return editor.makeWindowController()
}
```

The host must retain the returned controller, add it to its `NSDocument`, and
supply change handling. This example creates a local unsaved editor; durable
hosting also requires the routing and settlement contract below.

Supply one `UndoManager` to all editors in a Work through ``ManuscriptViewController/make(work:undoManager:)``. The editor loads `Editor.storyboard` from WriteKit's bundle; its window factory supplies the reusable window and controls.

For durable hosting, use the Write application’s `WorkNativeHistoryRouter.undoManager` and implement the settlement and accepted-outcome callbacks described below. `workDidChange` reports provisional input; it must not immediately advance the document's authoritative change count. Keep the provisional manager separate from NSDocument's automatic counting. The Write application's `WriteDocument` is the complete native host example.

For native saving, prepare a separate empty package with ``Work/stageSave(from:toEmptyPackageAt:omittingHistory:)`` and let the document host complete safe replacement. The original must be a closed package; preparation never writes into it. Reopen with ``Work/init(contentsOf:)``. ``Work/fileWrapper()`` provides complete in-memory serialization. Durable hosts must finish opening, settle input and finalize pending history before either save path.

To save without retained history, call
``WorkHistorySession/beginOmissionPublication()`` after settling edits, then pass
`omittingHistory: true` while staging. The publication token fences new edits and
Undo until the save outcome is known. The
staged package keeps the current Work and resources, omits `History/` and removes
obsolete host history receipts from `Work.sqlite`. Keep live Undo until the host
confirms successful safe replacement, then call
``WorkHistorySession/completeOmissionAfterSave(_:)`` with the token. On failed
staging or publication, call ``WorkHistorySession/cancelOmissionPublication(_:)`` to restore live
Undo; the original remains intact. If post-publication reset or receipt cleanup
fails, the session stays fenced; retry completion with
``WorkHistorySession/pendingOmissionPublication``. Write's `WriteDocument.saveOmittingHistory` and
`retryPublishedHistoryOmission` show the native save boundary.

The editor and host menus use ``FormattingImages`` for the semantic Emphasis symbols. The images live in WriteKit's asset catalog, so a host should request them through this API when configuring its own menu items.

### Formatting behavior

The italic E and bold E toolbar controls apply semantic Emphasis and Strong Emphasis. Option-click applies explicit Italic or Bold. The Format menu provides the same actions: Command-I/B applies semantic formatting, and Option-Command-I/B applies explicit formatting. Clear Formatting removes semantic and explicit character formatting while preserving paragraph alignment.

The Appearance popover provides independent Bold, Italic, Underline, and Strikethrough controls with on, off, and mixed states. Strikethrough preserves authored text and does not create a Proposed Revision. Formatting presentation survives native saving and internal copy/paste.

Semantic Emphasis is exclusive: None, Emphasis, Strong Emphasis, or Very Strong Emphasis. Explicit presentation survives semantic changes. Conflicting Bold/Italic presentation receives temporary highlighting and an inline warning. Conversion preserves words and decorations; dismissal is stored per Content Unit and can be undone. These diagnostics are editor-only and do not become authored text.

## Public interface and hosting

Swift callers import `WriteKit` and `FolioKit`. The Work's ``Work/manuscript`` and ``Work/text`` properties use native FolioKit values, including stable identifiers, paragraphs, runs, semantic emphasis, and explicit presentation. Apps and Kits ship as a coordinated Suite version; mixed versions are unsupported, and independent binary compatibility is not promised.

### Source map

The public declarations live in `Interface/`:

- `Work.swift` — Work identity, Manuscript access, persistence, resources, and save reports.
- `WorkHistorySession.swift`, `WorkHistorySession+Operations.swift`,
  `WorkHistorySession+Browser.swift` and `WorkHistorySession+Resources.swift` — durable history errors, checkpoints,
  Work operations, and resource commands.
- `WorkHistoryMenuController.swift` — the native checkpoint menu.
- `ManuscriptViewController.swift` — the Manuscript sidebar and editor host.
- `EditorViewController.swift` and its `+Manuscript` and `+Formatting` extensions —
  the single Content Unit editor, native editing delegates, and formatting actions.
- `FormattingImages.swift` — semantic formatting menu images.

Implementation details are grouped in `Modules/Editor/`, `Modules/Manuscript/`,
and `Modules/WorkAdapter/`; resources are collected in `Resources/`.

## Limitations

The Manuscript supports a flat list of text Content Units. Adding, renaming, and reordering are undoable; selection is transient. Nested and unplaced units are unsupported. The host must resolve pending edits and manage undo history before replacing a Work. The current in-process package adapter does not provide shared Work Session recovery or archival folio export. The interface is evolving and has no independent compatibility guarantee.

## Incremental native saving

The staging operation reuses a closed Core Data store and reconciles authored
identities and order. It updates changed values and relationships without
reinserting unaffected paragraphs or Content Units. The returned save report
records changed content and logical bytes cloned or copied. Successful filesystem
cloning avoids copying unchanged file data; a supported copy fallback preserves
correctness on other volumes.

Preparation does not mark an NSDocument clean or acknowledge final replacement.
Use the advanced NSDocument write hook so AppKit retains responsibility for
safe replacement, Auto Save, native Versions and change counts. A failed
preparation leaves the original package and the Work's pending edits available
for retry. Never pass the original itself or a directory inside it as staging.

Readers validate the single current pre-alpha schema and reject unknown
structure rather than dropping it on the next save.

## Opaque resources

Every Work supports opaque resources from creation. Before enabling history,
``Work/importResource(from:)`` and ``Work/removeResource(withIdentifier:)`` edit
its pending collection. With history enabled, settle provisional text and use
``WorkHistorySession/importResource(from:)`` and
``WorkHistorySession/removeResource(withIdentifier:)``. These asynchronous commands
share the Manuscript's durable Undo/Redo ordering. Write's document adapter uses
them and counts resource-only accepted changes, including native Undo/Redo.

``Work/resources`` lists current membership. Export a current resource with
``Work/exportResource(withIdentifier:to:)`` to an absent destination. Import captures
an independent immutable snapshot; changing the original file does not change it.
Resource bytes never enter history payloads. The Work store records membership
and the command receipt in one Core Data save, after securing required bytes in
the private host directory. Failed or unresolved delivery preserves the saved
original; unresolved evidence fences new edits and saves until reconciled.

Checkpoints capture both the Manuscript and resource membership. Restoration is
one new undoable change and retains displaced resources. Ordinary saves retain
all historical resource bytes conservatively, including bytes on displaced
continuations. The manifest inventories retained bytes; SQLite identifies current
membership. The current implementation bounds the retained inventory to 4,096
resources and the manifest to 4 MiB. Action, checkpoint and generation-baseline
references identify dependencies by scope-backed retention-store identity,
resource identifier and SHA-256. Automatic byte reclamation is not implemented;
a future cleanup must combine current membership with UndoKit's stable required
object collection. Omit History writes only current resources to the staged
package, and failed publication preserves live history and bytes.

The current pre-alpha Work model and content codec replace the earlier
Manuscript-only history representation. There is no legacy migration or upgrade
API; incompatible stores are refused without modification.

## Durable Work history

``Work/enableHistory()`` creates a ``WorkHistorySession`` for the current Work.
The session translates complete, settled Manuscript and resource edits into UndoKit commands.
It owns semantic validation and writes a command receipt in the same Core Data
transaction as the authored change. UndoKit owns transaction ordering, history
relationships, and recovery. The implementation files live in `Modules/WorkAdapter/`;
no Folio value types enter UndoKit.

```swift
import FolioKit
import WriteKit

@MainActor
func acceptAndTraverse(work: Work, editedManuscript: Manuscript) async throws {
    let history = try work.enableHistory()
    try await history.reconcile()
    try await history.submit(manuscript: editedManuscript)
    if history.canUndo { try await history.undo() }
    if history.canRedo { try await history.redo() }
}
```

`submit` filters known no-ops. The host must serialize its intended edit order;
concurrent independent submissions cannot infer each other's intended prior state.
The Work's public Manuscript may contain provisional native input. The session's
``WorkHistorySession/committedManuscript`` identifies authoritative accepted state.
Before native Save, settle each editor, await outstanding submissions and call
``WorkHistorySession/settleEditing()``. Synchronous staging requires an idle
session and a matching live Work. Discard any partial staging directory after
a failed capture. After reopening, await
``WorkHistorySession/reconcile()`` before enabling native history commands.
Attachment does not replay edits or mark the document changed.

``WorkHistorySession/setRecording(_:)`` selects On or Off for new ordinary edits.
Off keeps Undo in this open session; the first accepted Off edit creates a gap
to older Undo. Turning On records the accepted current Work state as a new
baseline. For a failed outcome that cannot be reconciled, the host can establish
its coherent current Manuscript and call
``WorkHistorySession/resetUnresolvedHistory(adopting:quarantineAt:)``. The method
quarantines failed evidence before installing a new generation. Native hosts use
``WorkHistorySession/availability`` for exact scope, generation and version, then
explicitly attach the router after a reset.
Recording preference belongs to the host. An omitted saved Work has no History
store to carry that preference, so the host persists its app or per-Work policy
separately and reapplies it when enabling history after reopening. Suite settings
UI and policy storage are separate work.

A checkpoint retains a complete supported Manuscript and resource membership.
The host must save before announcing a saved checkpoint. Use
``WorkHistorySession/checkpointPage(after:limit:)`` for bounded metadata and
``WorkHistoryMenuController/menu(in:)`` with the Document window for comparison
and restoration. The selection can cover one paragraph, one Content Unit or the
Work. A confirmed restoration creates a new edit. Undo returns to the displaced Work.

Commands and receipts store reversible edits, including run formatting, text changes,
structural splices, titles, order and resource membership. Resource bytes remain
in host-owned storage. Pruning schedules and cross-process Work Sessions remain separate.

A history-bearing package requires `durable-history-v2` and includes the history
database and registration in `History/`. Earlier formats are unsupported.

## Restore a saved Work version

For a host-selected local package, settle every editor and call
``WorkHistorySession/prepareVersionRestoration(from:filePresenter:)``.
Pass the document as the file presenter for a coordinated read. Keep access to
the package through acceptance. The selection owns private resource snapshots
and is bound to the live working identity, revision and generation.

The author can cancel by dropping the ``WorkVersionRestoration``. On confirmation,
await ``WorkHistorySession/restoreVersion(_:filePresenter:)`` with the same
presenter. A different authored state creates one undoable change. Its
``WorkVersionRestoration/origin`` identifies the selected Manuscript and resource
membership. Equivalent states share this identifier even across filenames.
An identical state leaves history unchanged.

Recheck the host’s editing and save barriers after any confirmation UI.
Re-prepare stale selections. Follow normal reconciliation for an unresolved
delivery. Save the resulting Work through the existing document. The async
operation does not replace a file or install a different writer.

## Interrupted private copies

Hosts that offer crash recovery create one ``WorkRecoveryStore`` in a dedicated
local Application Support directory. Call ``WorkRecoveryStore/track(_:named:)``
on a new or opened Work before its first reconciliation. Pass only the display
filename, or `nil` for an untitled document. Share the returned session across
all windows. An untracked session uses temporary storage.

After settlement, capture ``WorkHistorySession/recoverySaveMarker``. Pass that
marker to ``WorkHistorySession/didPublishRecoverySave(_:named:)`` when the host
confirms successful publication to its document URL. Skip this step on failed
saves, staging and exports. Newer edits invalidate an older save marker.

Offer the results of ``WorkRecoveryStore/interruptedWorks()`` at launch or on
request. ``WorkRecoveryStore/recover(_:)`` returns a reconciled Work for a new
unsaved document. Recovery uses the existing private databases. On failure,
leave the copy for retry. Closing an unpublished recovery keeps it available.
Call ``WorkRecoveryStore/discard(_:)`` only after the author confirms permanent
discard of that specific inactive copy. Refresh the list after a stale choice.

## Topics

### Work snapshots and native packages

- ``Work``
- ``workDocumentType``
- ``WorkSaveReport``
- ``Work/stageSave(from:toEmptyPackageAt:omittingHistory:)``

### Native editing and presentation

- ``ManuscriptViewController``
- ``EditorViewController``
- ``FormattingImages``

### Durable history and recovery

- ``WorkVersionRestoration``
- ``WorkRecoveryStore``
- ``InterruptedWork``
- ``WorkHistorySession``
- ``WorkHistoryError``
- ``WorkCheckpoint``
- ``WorkHistoryMenuController``

### Opaque resource membership

- ``WorkResource``
- ``Work/resources``
- ``WorkHistorySession/importResource(from:)``
- ``WorkHistorySession/removeResource(withIdentifier:)``
