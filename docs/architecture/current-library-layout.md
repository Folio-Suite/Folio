<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Current library layout

`Core/Core.xcodeproj` owns four separate framework targets: FolioKit, WriteKit, ResearchKit, and ComposerKit. Their source folders are `Core/FolioKit`, `Core/WriteKit`, `Core/ResearchKit`, and `Core/ComposerKit`; corresponding unit tests live in `Core/FolioKitTests`, `Core/WriteKitTests`, `Core/ResearchKitTests`, and `Core/ComposerKitTests`. The frameworks remain distinct public modules with separate domain responsibilities even though one project builds them. TypographyKit is Folio's fifth owned framework. UndoKit is the sixth framework, independently released as a signed XCFramework.

The Write, Research, and Composer projects retain their applications, services, and app/UI tests. Each app uses all six frameworks. Xcode resolves UndoKit through the local SwiftPM manifest. This makes common capabilities available across the Suite while keeping application workflows above the Kits. Write owns Work behavior, Research owns Source Library behavior, Composer owns Arrangement behavior, and FolioKit supplies shared foundations. The first implementation wave builds common capabilities across the apps; deeper professional tools follow later. This organization does not change semantic ownership.

| Public framework | Current responsibility and implementation state |
| --- | --- |
| FolioKit | Shared identity, immutable text foundations, and package utilities |
| WriteKit | Work model, private Core Data package adapter, reusable editor behavior, and semantic edit history, comparisons and selective recovery |
| ResearchKit | Source Library package support and reusable library window |
| ComposerKit | Bounded publication preview adapter, AppKit canvas, and reusable preview window; Arrangement/Edition persistence remains unimplemented |
| UndoKit | Independently versioned framework for generic durable history transactions, outcomes, checkpoints, and native Undo routing; WriteKit supplies the Work operations |
| TypographyKit | Independent Swift Core Text realization of supplied Latin LTR breaks, with geometry, mappings and diagnostics |

The four Core Kits share an Xcode project, not a public module or domain model. Each framework keeps its deliberate public interface. Implementation declarations remain owned by their framework, and callers use public interfaces. Internal implementation groupings can be extracted into separate libraries only when actual reuse or a measured build/testing benefit supports that boundary.

## Framework links

Each app links the four Core Kits. Write and WriteKit also link the same
[UndoKit framework](../adr/0021-signed-undokit-binary.md). Research and Composer
receive it through WriteKit. WriteKit and ResearchKit use FolioKit.
ComposerKit links TypographyKit. The three diagnostic XPC services use
Foundation and have no Kit dependencies.

## Finding interfaces and resources

Follow [ADR 0017](../adr/0017-discoverable-swift-interfaces-and-resources.md)
when navigating or extending the source tree:

- Each app starts at its root `AppDelegate.swift`, annotated with `@main`.
  Write and Research keep their document implementations in `Modules/Document/`.
- Each Kit collects its public declaration files in `Interface/`.
  Their DocC overviews map capabilities to those files and implementation folders.
- Capability implementations live beneath top-level `Modules/`. Small
  implementations may remain beside their public declarations where that keeps
  the code easier to follow.
- App resources remain at their source roots. Framework storyboards and models
  live under the owning framework's top-level `Resources/`; localization catalogs
  may also live at the framework root. UndoKit's Xcode and SwiftPM builds use the
  same `Resources/History.xcdatamodeld` model.

Resource lookup remains tied to the owning framework. UndoKit's Xcode project
and Swift Package product share the source repository and resource ownership.
The Suite and standalone app layouts retain their six-framework topology.

## Application integration

Write's application owns NSDocument; WriteKit owns the editor window and reusable content controllers. Research also uses NSDocument for package handling, with its library window, empty catalog store, and package validation in ResearchKit. ComposerKit owns its preview window and content. Each app retains its main-menu storyboard; Kit window factories load their storyboard from the owning framework bundle. Application identifiers use `dev.foliosuite`; document-type identifiers use `app.foliosuite`. Write and Research native formats are directory packages. Composer's `.flcpbundle` and `.flcp` types remain reserved; Arrangement/Edition package persistence is not implemented. See [document file types](../document-file-types.md). The approved [document lifecycle](document-lifecycle-contract.md) retains native bundle boundaries and per-app archives while adding a shared Project `.folio`, efficient Core Data working storage, and shared on-demand domain hosts. Write stages incremental native saves with opaque resources and durable semantic edits; see [native Work storage](native-work-v1.md) and [Work history](work-history.md). Shared domain hosting and archival exchange remain unimplemented by the current registrations and embedded service scaffolds. The Suite configuration uses shared frameworks; standalone builds embed the required frameworks in each sandboxed application. These layouts share the same Kit APIs and resources. See [build configuration guidance](../../CONTRIBUTING.md) and the [cleanup verification record](../verification/swift-cleanup.md). Issue #14 was accepted at pre-alpha scope on 2026-09-26; its broader lifecycle, failure-preservation, and semantic-specialization requirements were retired from that milestone, not verified.

[ADR 0016](../adr/0016-core-framework-project.md) describes the Core project. [ADR 0021](../adr/0021-signed-undokit-binary.md) records the independent UndoKit release and verification boundary. FolioKit supplies reusable history selection and paging. WriteKit owns [Work edits, receipts and recovery](work-history.md). TypographyKit provides bounded Latin LTR composition and ComposerKit hosts a preview.

Use Xcode's shared Core scheme for framework tests and the shared app schemes to run each application and its app/UI tests. The earlier editor/document tests exercised retained behavior; durable history adds a separate persistence and native interaction verification boundary. Broader cross-app Work Session and archival behavior remain future work. Build the Folio scheme for coordinated Suite integration. `scripts/check-build.sh` checks the Suite build and published Kit interfaces; successful builds do not establish installed runtime behavior or the unimplemented capabilities described above. See [ADR 0009](../adr/0009-continue-cocoa-suite-with-domain-kits.md) for preference ownership, host configuration, and coordinated-version policy.

## Bundled service scaffolding

Write, Research, and Composer each embed their own NSXPC service target. Each
contains a listener, a transport diagnostic ping, and an adapter reserved for
operations through the owning Kit's public interface. No service currently exposes
a domain operation or has an application client.

The completed WriteKit connection experiment demonstrated a per-app request/reply
path. Its diagnostic API, Research menu action, and duplicate Write helper in
Research have been removed. These service shells do not connect the applications
to a shared Work Session. Shared hosting follows a real cross-application editing
workflow in the [proposed migration and Suite roadmap](../plans/swift-migration-and-suite-roadmap.md).
The [professional workflow contract](professional-workflow-contract.md) supplies
embedded editing, capture, and handoff requirements; these are not implemented by
the service scaffolds. Installation and runtime resolution remain separate proof.
