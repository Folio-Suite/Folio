<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Work history on UndoKit 1.1

## Compare and recover

In Write, save the Work and choose **Edit → History → Create Checkpoint**.
Open **Browse Checkpoints** or choose a checkpoint by name. The right side
starts with the current Work. Select another checkpoint to compare saved drafts.
**Load More** reads up to 100 more entries. Two identical names remain distinct.

Select a Content Unit and choose the whole Work, that unit or a paragraph.
For a paragraph, choose a destination unit. Toggle the current paragraphs to
replace, or choose an insertion position to keep every current paragraph.
A replacement keeps the selected destination identity when possible. Insertion
makes a separate copy. A unit restoration leaves other units and current
resources alone. Whole Work restoration also restores resource membership.

**Preview Restoration** compares the live Work with the proposed result, even
when both compared checkpoints are historical. **Compare** returns to the
original comparison. Closing discards the proposal. **Restore** submits one
new edit with the checkpoint as its origin. Undo recovers the displaced Work.
A newer accepted edit or generation invalidates the preview. Native input must
settle before the history menu opens and before the host admits restoration.

## Storage and recovery

FolioKit supplies shared document selection and paging. WriteKit owns the
comparison, restoration, Core Data records, resource dependencies and receipts.
All windows on a Work share one `WorkHistorySession`. Its
[writer](../../Core/WriteKit/Modules/WorkAdapter/WorkHistoryWriter.swift)
opens one UndoKit `HistorySession` for the private working copy. Concurrent
callers await the same opening task. Commands reacquire a handle for the
current generation, including after an explicit history reset.

Write owns native command routing, editing barriers and document saves.
The first window starts reconciliation. Save and Close await that task
when it is still running. Further windows attach to the document’s router.
Starting an independent reconciliation during settlement would fail
admission even when the Work has no unresolved receipt.

The editor settles an immutable Manuscript. WriteKit derives reversible edits
for title, ordering, warning dismissal, rich text, paragraph structure, Content
Unit insertion and removal, and resource membership. Text splices preserve UTF-8
bytes, run boundaries, emphasis, presentation and alignment. Structural splices
include the affected paragraphs or units. Whole snapshots are reserved for
checkpoints and explicit baselines. Large edits remain subject to UndoKit limits.

The host checks the delivery token and validates the group against the accepted
revision and affected values. Its main-actor handler passes the ordered effects
to `prepareEffects` so UndoKit checks the actual encoded Undo and Redo groups
and resource references before any semantic write. WriteKit saves the affected
records, new revision and token-bound receipt in one Core Data transaction,
then returns the prepared outcome. A retry reads that receipt. An uncertain
save stays unresolved. Receipt lookup preserves newer provisional input.

Before native Save, Write checks every window for marked text, settles the
editors and waits for queued edits and the shared session to settle. It
rechecks input when AppKit requests bytes. During ordinary package staging,
`withSynchronousCoordinatedCopy` protects the host snapshot, receipts,
resources, manifest and registration while the callback prepares them.
UndoKit writes the closed History store last. A failed attempt cannot be
published. Retry in a fresh empty directory. Explicit history omission keeps
its separate publication fence.
The package requires `durable-history-v2` and registration version 2. Earlier
history formats are refused in place. There is no legacy migration.

Both selected checkpoints are decoded independently. For lineage, the browser
follows a temporary recovery plan from the earlier snapshot to the later group's
accepted effects, in pages of 32. The registered handler decodes each member
using `recoveryEffect`. Replay uses the live edit interpreter on an
isolated value. The result must match the later snapshot. Split and merge
relationships follow paragraph identities through structural changes. Reversing
the comparison transposes the relationships. If the chain is missing, Write can
still compare complete snapshots and lets the author choose a destination.
No chronological checkpoint ordering is interpreted as branch topology.

See the [1.1 verification record](../verification/undokit-1.1.md) for current
coverage. The [1.0 baseline](../verification/undokit-1.0.md) includes measured
rename costs.

## Follow-up work

[Typed sessions](https://github.com/Folio-Suite/Folio/issues/123) use
[UndoKit 1.1.0](https://github.com/Folio-Suite/UndoKit/releases/tag/1.1.0)
with the existing Work format and checkpoint browser.

- [Interrupted copies](https://github.com/Folio-Suite/Folio/issues/124) and
  [native Versions](https://github.com/Folio-Suite/Folio/issues/125) remain
  Write responsibilities under [#97](https://github.com/Folio-Suite/Folio/issues/97).
- [Branch browsing](https://github.com/Folio-Suite/Folio/issues/126) can use
  UndoKit’s paged graph to distinguish retained continuations from the active
  path. WriteKit decides which content it can reconstruct.
- [Editor bindings](https://github.com/Folio-Suite/Folio/issues/127) are a
  prototype decision. Write still owns live editing and native command routing.

[Lifecycle qualification](https://github.com/Folio-Suite/Folio/issues/128)
covers these workflows together after integration.
