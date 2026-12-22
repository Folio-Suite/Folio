<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Folio with UndoKit 1.1.0 build 8

Local verification for [#122](https://github.com/Folio-Suite/Folio/issues/122)
on 2026-12-21 used Apple silicon, macOS 27.2.1 (26B131) and Xcode 27.3
(27C47). The Suite remains at 0.1.0 (1). The dependency upgrade in [#129](https://github.com/Folio-Suite/Folio/pull/129)
kept the HistoryEngine writer and existing Work format.

## Artifact and builds

- The archive and SHA256SUMS matched the [published hashes](https://github.com/Folio-Suite/UndoKit/releases/tag/1.1.0).
  Strict signature verification passed. The build checked the publisher,
  certificate fingerprint, timestamp and code directory hash. The updated
  verifier rejected the previous SwiftPM manifest.
- `bash scripts/check-build.sh` passed for the universal Debug Suite and
  unsigned standalone apps. Checks covered both Mac architectures, UndoKit
  dSYM UUIDs, public interfaces, runtime identities and packaged resources.
  Xcode still warned about unused imports in generated Core Data declarations.
- `bash scripts/build-standalone.sh Folio --derived-data PATH` passed with
  development signing in separate DerivedData for all three apps.
- All 44 Ruby tests in `scripts/tests` passed with 294 assertions.

## Write history on open

Both [the first run](https://github.com/Folio-Suite/Folio/actions/runs/50938431099/job/157248241348)
and [the retry](https://github.com/Folio-Suite/Folio/actions/runs/50938431099/job/157265018355)
of `9ff306c` timed out during the resource-only Undo/Redo test. Neither log
captured a stack trace. A separate arm64 probe reproduced a race when an
immediate Undo followed two overlapping reconciliation calls. The opening
task reported `busy` in 7 of 500 trials. Waiting for one shared task passed
500 trials and 200 separate resource import, save, reopen and Undo/Redo cycles.

Write now waits for that task before flushing or closing the document.
The test reports unexpected history errors to XCTest on both documents.
After the change, the signed Write test passed 20 consecutive iterations
and all 104 non-UI tests passed on the same Mac. To repeat the focused run,
use the Folio scheme with `-test-iterations 20` and
`-only-testing:WriteTests/WriteHistoryTests/testResourceOnlyNativeUndoRedoAfterReopenCountsAcceptedChanges`.

## Execution on arm64

The Folio scheme passed 83 framework tests and 21 application tests in the
non-UI targets. This includes 66 WriteKit and 18 Write tests.

Run `bash scripts/check-history-runtime.sh FRAMEWORK_DIRECTORY` against the
signed Debug products with DYLD_FRAMEWORK_PATH set to that directory, then
against each standalone app’s Contents/Frameworks with the override removed.
Each probe loaded exactly one UndoKit from the expected location and passed
checkpoint preview, restoration, reopening and Undo of the restoration.

Intel execution, UI automation, installation into /Library/Frameworks,
Release archives and distribution signing were outside this run.

## Typed Work writer

Local checks for [#123](https://github.com/Folio-Suite/Folio/issues/123)
used the same Mac and toolchain on 2026-12-21.

- Before switching writers, the typed handler passed grouped replay, receipt
  retry, malformed member and oversized effect tests against the signed binary.
  The size test makes two individually small members exceed the combined
  budget in one direction at a time.
- A window opening while Save settled the session could start a second
  reconciliation and report a spurious busy error. A repeat run also aborted
  inside XCTest. Both the resource autosave and second-window tests caught
  the busy error directly when configured to fail on unexpected document
  errors. After sharing the initial reconciliation task, both passed three
  consecutive iterations with those checks enabled.
- A fresh `bash scripts/check-build.sh` passed for both Mac architectures,
  including public interface checks and all three unsigned standalone apps.
- After moving the shared opening task into `2872464`, the typed writer
  passed 20 consecutive iterations of the resource-only Undo/Redo test
  with the error checks above. All 108 non-UI tests passed on arm64
  in a fresh signed Folio run.
  Coverage includes refusal during pending delivery, failure inside the
  capture callback, retry in a fresh directory, repeated close with unresolved
  evidence and programmatically marked text in a second window.
- The shared Debug runtime probe passed. A separate local consumer wrote two
  chapter renames and checkpoints using the #122 products. The typed writer
  reopened that package, exercised Undo, Redo, checkpoint restoration and
  Undo of restoration, then saved another package. The #122 products reopened
  the latter and repeated the same operations. This checks the existing
  Work representation on synthetic data.

The typed writer checks above exclude physical input-method interaction,
Intel execution, installed or signed standalone runtime tests for the typed
writer, and the separate interruption tests below.

## Interrupted Work recovery

Local [#124](https://github.com/Folio-Suite/Folio/issues/124) verification
used the same Mac and toolchain. After building the Debug test products,
run `bash scripts/check-work-recovery.sh "$DERIVED_DATA/Build/Products/Debug"`.
The probe uses a disposable directory, launches independent processes and
checks that each interrupted writer exits by SIGKILL.

| Interruption or fault | Observed after restart |
| --- | --- |
| Immediately before the host transaction | No receipt. Recovery refused editing, kept revision zero and left the copy for explicit discard. |
| After Core Data saved the edit and receipt, before returning to UndoKit | One import at revision one. Undo removed it and Redo restored the same bytes. |
| After History finalized an untitled Work | The same single import and Undo depth survived restart. |
| Damaged finalized receipt with the original token and fingerprint | Recovery refused the copy and preserved the accepted import at revision one. |

All four cases passed. The probe removes the source asset before recovery,
checks that an active copy is invisible to a second process and reopens a
separately saved result. The damaged-receipt case initially admitted the
Work when only the fingerprint was checked. The reader now decodes the
accepted outcome and validates its generation, sequence and member identities.

WriteKit tests exercise duplicate packages, stale choices, cancellation,
an older save completing after a new edit, missing receipts and History,
damaged retained resources, a symbolic link and an interrupted import.
The latter leaves an unlisted file and an empty rollback journal. Ordinary
saved packages still reject extra files. The native document test fails a
Save As, checks the original database byte-for-byte, then saves a recovered
copy separately and reopens it with Undo.

The Write UI test relaunches after a settled paragraph edit, chooses **Later**,
cancels discard, reopens recovery from the File menu and checks Undo and Redo.
Debug test launches use isolated recovery directories.

The signed Folio run on arm64 passed all 116 non-UI tests and the recovery
UI test. Other UI suites were excluded. The CI signing check, 44 Ruby tests
(294 assertions), localization check and Core DocC build also passed locally.
The unsigned universal build checked both architectures, public Kit interfaces
and the three standalone apps. Intel runtime behavior remains untested.

These tests cover process interruption at the specified boundaries. They do
not simulate power loss, a torn SQLite write, unsubmitted typing or live
input-method composition.

## Asynchronous version restoration

Local [#125](https://github.com/Folio-Suite/Folio/issues/125) checks used
macOS 27.2.1 (26B131), Xcode 27.3 (27C47) and the signed arm64 Folio test
products. Run `WriteKitTests/WorkDocumentVersionTests` and
`WriteTests/WriteVersionTests` in the Folio test plan for focused coverage.

- Five WriteKit tests covered independent source validation, missing receipts,
  damaged resources, changed files, a stale destination, a different Work,
  task cancellation and packages saved without History. Restoring an
  identical state added no Undo step. A different state advanced the revision
  exactly once. The origin survived saving and reopening. Both resource
  snapshots remained exportable after the source package was removed.
- Three hosted Write tests exercised two editors, programmatically marked
  text, cancellation, an intervening edit during confirmation, native Undo
  and Redo, failed Save As and a successful retry. Closing the private writer
  after a failed save and recovering it through the discovery store preserved
  the restoration and its inverse. The original database stayed byte-identical.
- All 124 non-UI tests passed, including these eight. The four recovery restart
  cases, signing checks, Core DocC, localization and 44 Ruby tests also passed.
  `bash scripts/check-build.sh --analyze` passed for the unsigned universal
  Suite, public Kit interfaces and all three standalone apps.

The tests supplied local package URLs to the async document operation.
They did not select a revision in the system Versions browser, invoke the
Revert menu, simulate a live input method or run on Intel. The system callback
and interactive checks remain open under #125.
