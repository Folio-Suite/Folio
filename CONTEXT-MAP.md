<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Domain context map

Read the entry for each context touched by the task. For integration work, read both the framework and consumer entries. Shared architecture decisions live in [docs/adr/](docs/adr/); read those relevant to the change, including [ADR 0015](docs/adr/0015-swift-suite-and-independent-frameworks.md) and its extraction refinement, [ADR 0019](docs/adr/0019-undokit-package-boundary.md).

For module design across all contexts, apply [ADR 0020](docs/adr/0020-module-ownership.md).

## Folio Suite

Covers the Write, Research, and Composer applications and the FolioKit, WriteKit, ResearchKit, and ComposerKit frameworks under `Core/`.

- [CONTEXT.md](CONTEXT.md): Suite vocabulary, document ownership, authored content, research, and publication concepts.
- [docs/adr/](docs/adr/): Suite and shared architecture decisions.

The Suite owns publication meaning and application policy. Its integration contracts define how host concepts use the independent frameworks.

## TypographyKit

Covers reusable text composition above Core Text in `TypographyKit/`.

- [TypographyKit/README.md](TypographyKit/README.md): framework boundary, supported composition inputs and results, limitations, and validation.
- Read symbol documentation alongside the public interfaces being changed.

TypographyKit accepts neutral composition inputs and returns geometry, source mappings, and diagnostics. ComposerKit owns publication meaning. Read the Folio Suite context when changing that integration.

Use the existing framework documentation until vocabulary is agreed for a local `TypographyKit/CONTEXT.md`. Add context-specific ADRs under `TypographyKit/docs/adr/` when decisions require them.

## UndoKit

[UndoKit](https://github.com/Folio-Suite/UndoKit) owns generic durable history and storage safeguards. Folio consumes its [signed release](docs/adr/0021-signed-undokit-binary.md). See [Work history](docs/architecture/work-history.md) for WriteKit's host implementation.

- [UndoKit/CONTEXT.md](https://github.com/Folio-Suite/UndoKit/blob/1.1.0/CONTEXT.md): history vocabulary and host/framework ownership.
- [Durable acceptance contract](https://github.com/Folio-Suite/UndoKit/blob/1.1.0/docs/durable-acceptance-contract.md): accepted transaction and recovery boundary.
- [History retention contract](https://github.com/Folio-Suite/UndoKit/blob/1.1.0/docs/history-retention-contract.md): accepted restoration, Undo depth, checkpoint, hold and pruning behavior.
- [Typed interface contract](https://github.com/Folio-Suite/UndoKit/blob/1.1.0/docs/typed-interface-contract.md): accepted host adapters, codecs, asynchronous submission, bounded queries and interface proof.
- [Native routing contract](https://github.com/Folio-Suite/UndoKit/blob/1.1.0/docs/native-routing-contract.md): accepted native bridge behavior, host integration obligations and AppKit proof requirements.
- [Store lifecycle contract](https://github.com/Folio-Suite/UndoKit/blob/1.1.0/docs/store-lifecycle-contract.md): accepted storage registration, lifecycle, capacity and failure-preservation contract.
- [Acceptance measurement plan](https://github.com/Folio-Suite/UndoKit/blob/1.1.0/docs/production-scale.md): accepted workloads, candidate limits, runner safeguards and four-proof evidence matrix.
- [UndoKit README](https://github.com/Folio-Suite/UndoKit/blob/1.1.0/README.md): framework and package usage guidance.
- For imported design or research, start with [the design index](https://github.com/Folio-Suite/UndoKit/blob/1.1.0/docs/imported-design/README.md) and [provenance](https://github.com/Folio-Suite/UndoKit/blob/1.1.0/UPSTREAM.md). The provenance record links historical source and research by immutable revision.

UndoKit owns generic history structure and storage safeguards. Hosts own semantic meaning, validation, compensation, accepted outcomes, recovery evidence, and policy. Read the Folio Suite context when changing Folio's use of UndoKit. Context-specific decisions belong in UndoKit's `docs/adr/` directory.
