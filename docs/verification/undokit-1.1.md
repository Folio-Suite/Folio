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

These checks exclude physical input-method interaction, Intel execution,
installed or signed standalone runtime tests for the typed writer, and
process-interruption discovery under [#124](https://github.com/Folio-Suite/Folio/issues/124).
