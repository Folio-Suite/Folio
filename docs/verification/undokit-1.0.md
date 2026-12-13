<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Folio with UndoKit 1.0.0 build 5

Local checks on 2026-12-12 used Apple silicon, macOS 27.2.1 and Xcode 27.2
(27B52). The distribution decision is in [ADR 0021](../adr/0021-signed-undokit-binary.md).
The [Work history guide](../architecture/work-history.md) describes the
author workflow and dependencies for subsequent milestones.

## Checks

- The universal workspace and standalone builds passed
  `bash scripts/check-build.sh`. With fresh DerivedData, SwiftPM resolved
  the binary target and the build verified the signed artifact. Public Swift
  consumers compiled for arm64 and x86_64. Resource checks include the
  History V1 and V2 models, privacy manifest and browser scene.
- Signed and unsigned Release archives of the Folio scheme contained three
  apps, three nested XPC services and six shared Kits. Both slices of all
  twelve executables matched their dSYMs. The signed archive passed team,
  Hardened Runtime and library validation checks. Xcode still warned about
  imports in generated Core Data declarations. Unlinking the unused SwiftPM
  libraries eliminated the Defaults linker warning.
- All three signed services answered the diagnostic probe in separate processes
  without installed Kits. The shared and standalone Debug and Release builds
  contained no SwiftPM product frameworks. Each standalone app embedded six Kits.
- All 104 non-UI tests in the Folio plan passed with development signing.
  Tests cover stale previews, cancellation, a checkpoint beyond the first page,
  gaps, reversal of a split, mixed formatting and reordering, atomic
  rejection, exact delivery retry, resources, failure and reopening.
- Four focused UI tests passed. They exercised Write’s **Edit → History** menu,
  native Undo and Redo for typing, deletion and semantic emphasis, the
  Research About panel and the Composer preview.
- All six Ruby test files passed, covering 44 tests. The localization check passed.
- Verification also used Xcode's normal DerivedData location with user script
  sandboxing enabled. The standalone wrapper built unsigned and then signed
  Release apps in the same build directory. Signing and runtime checks passed
  on the finished apps. The wrapper checks a new copy before replacing an
  existing app.
- Signed standalone builds of Write, Research and Composer passed the
  embedding, load path, resource and signing checks.
  `bash scripts/check-history-runtime.sh FRAMEWORK_DIRECTORY` passed with
  the shared Debug products and each signed app's embedded frameworks.
  A separate Swift process used the public API, activated a checkpoint through
  the menu, previewed and applied the change in the sheet, saved, reopened
  and undid the restoration. The process checked that dyld loaded exactly one
  UndoKit from the specified directory.

## Local edit cost

A Debug client created an empty Work and a second Work with 100 additional
Content Units. Each additional unit contained ten paragraphs with 2,000 ASCII
bytes each. The client renamed the first unit from its default title to
“New title”, then undid and reapplied the change. Core Data SQL logging was
enabled. The command size includes the WriteKit envelope. Receipt size is the
encoded evidence field. Times are single observations, unsuitable as thresholds.

| Extra units | Command | Receipt | Rename | Undo | Redo |
| --- | --- | --- | --- | --- | --- |
| 0 | 359 B | 375 B | 10.0 ms | 8.4 ms | 8.2 ms |
| 100 | 359 B | 375 B | 7.5 ms | 7.1 ms | 8.1 ms |

Each direction fetched the target unit by identifier and read the ordered
relationship's unit IDs. No paragraph or run rows were fetched in these
transactions. The host updated the title, revision and receipt. It queried
receipts by command ID. Structural edits and document opening have different
costs. The editor still settles a Manuscript value before deriving operations.

## Limits

Runtime checks used arm64 and local build products. No system-wide installation,
Intel execution, notarization, VoiceOver session or full UI regression run was
performed. The standalone runtime probe uses the embedded Kits from each app.
Only Write currently hosts the checkpoint browser. Full branch navigation and
the typed writer require the upstream capabilities described in the guide.
