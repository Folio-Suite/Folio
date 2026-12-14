<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Working on Folio

Clone Folio normally. The four domain frameworks and their unit tests live under `Core/`. TypographyKit is the fifth Suite-owned framework. Xcode resolves the signed UndoKit 1.0.0 build 5 XCFramework through [UndoKit](Packages/UndoKit/Package.swift) on the first build.

Open **Folio.xcworkspace**. Use the shared **Write**, **Research**, or **Composer** scheme to run an application, **Core** for the four domain frameworks, and **Folio** for the entire Suite. Each app uses all six frameworks. See [ADR 0021](docs/adr/0021-signed-undokit-binary.md) for the shared and standalone layouts.

Folio requires **macOS 14 Sonoma or newer** and builds with Xcode 27. `SDKROOT = macosx` selects the installed macOS SDK; using SDK 27 does not raise the deployment minimum. The Suite configuration, component `Project.xcconfig` fallbacks, and targets use `$(RECOMMENDED_MACOSX_DEPLOYMENT_TARGET)`, which resolves to 14.0 with Xcode 27. Recheck this value and compatibility when upgrading Xcode; it follows Apple’s recommendation rather than pinning an OS version. Signing uses the existing project team settings. Contributors may select their own team locally; keep personal signing changes out of shared commits.

Storyboards inherit the project deployment target. Upgrade their serialization
with the current Xcode/Interface Builder tools; keep their object identifiers and
localization keys stable. Resource schema numbers (for example, storyboard `3.0`,
“Xcode 8 format,” Core Data `documentVersion=1.0`, and asset catalog `version=1`)
are file-format identifiers, not OS requirements. Keep the versions emitted by
Apple's tools; Core Data's `minimumToolsVersion=Automatic` uses the current tools.

Framework targets follow Xcode's recommendation to leave `CODE_SIGN_IDENTITY`
empty. Before running or testing the Suite, the shared schemes run
`scripts/prepare-development-frameworks.sh` after compilation. It signs the
completed shared frameworks with the certificate of the scheme's signed host or
test bundle. This keeps team signatures available for the hardened apps without
signing partially built products or disabling library validation.

Retain the preparation action when changing schemes. Unsigned build checks skip
it; framework-only builds prepare signatures when their host is built, and
standalone builds sign their final embedded copies through the standalone
wrapper. `scripts/check-ci-signing.rb` verifies the prepared products' common
Team ID, Hardened Runtime, and library validation before CI executes tests.


## Community participation

Use GitHub Issues for bug reports and feature proposals, and discuss substantial
behavior or architecture changes before beginning implementation. The issue
forms ask for the context maintainers need; use fictional examples and remove
private or sensitive data from screenshots and logs. Report suspected security
vulnerabilities privately using the process in [SECURITY.md](SECURITY.md), not
through a public issue.

Follow the [Code of Conduct](CODE_OF_CONDUCT.md) in all project spaces. For pull
requests, explain the user need, summarize the change, link related issues, and
list the checks you ran. Follow the relevant contracts and validation guidance
in this document and the [development documentation](docs/README.md). Review
[AI-assisted development](docs/ai-skills.md) when using AI tools; contributors
remain responsible for reviewing, validating, and licensing submitted work.

## AI-assisted development

Our [AI skill usage and attribution](docs/ai-skills.md) describes the globally installed engineering, discovery, and accessibility skills, the project-local Cocoa adaptations, and their upstream authors. Global skills are contributor-managed tooling; cloning Folio supplies only its local skills and project conventions. The same architecture, review, and validation requirements apply to AI-assisted changes.

## Validation

Debug uses unoptimized Swift compilation for predictable debugging. Release
uses optimized Swift compilation and dead-code stripping, and
`Config/Suite.xcconfig` disables coverage instrumentation for Release. Keep fast
math disabled for predictable numeric behavior. Consider incremental link-time
optimization only after comparing representative workloads and build times;
there is no measured Folio performance benefit yet. See Apple’s
[build settings reference](https://developer.apple.com/documentation/xcode/build-settings-reference)
for these controls.

Build the shared **Folio** scheme in Xcode, or run `xcodebuild -workspace Folio.xcworkspace -scheme Folio -configuration Debug -destination 'platform=macOS' build` from the parent checkout. `scripts/check-build.sh` performs a clean unsigned Suite build and checks application and framework products. It does not validate signing, installed framework resolution, runtime loading, or distribution packaging. Composer includes a bounded, read-only composition preview. Each app embeds its own XPC service skeleton; the build check verifies all three products exist.

To build a sandboxed app with its own dependencies, run `scripts/build-standalone.sh Write --derived-data /tmp/folio-write-standalone` (or `Research`, `Composer`, or `Folio` for all three). Add `--configuration Release` when needed. Use a **different DerivedData path** from Suite builds; Xcode can remove old Suite products when switching build layouts within one DerivedData directory. The wrapper passes `Config/Standalone.xcconfig`, sets `FOLIO_DISTRIBUTION=standalone`, and writes to `Debug-standalone` or `Release-standalone` within that dedicated path. Each app embeds all six Kit frameworks and its XPC service. The Kits retain their compiled storyboards, models, and assets. After Xcode finishes building, the wrapper copies the six Kits, removes absolute developer and Suite search paths, signs the frameworks and app, and verifies dependencies and resources on both architectures. Passing the configuration alone leaves assembly unfinished. It leaves shared framework build products alone when using the required separate path. Xcode's configured signing identity is used by default; set `FOLIO_SIGNING_IDENTITY` or pass `--identity SIGNER` to select the identity for both Xcode and normalization. `--unsigned` skips signing checks for CI and verifies the configured App Sandbox settings without claiming runtime entitlements. Standalone builds are separate from the Suite installer.

Use the shared **Core** scheme to build or test the four domain framework targets. Use the shared **Write**, **Research**, and **Composer** schemes for their application and UI tests; start native UI runners through Xcode, or prepare signed test products with build-for-testing before using the CLI test runner. The **Folio** scheme checks coordinated Suite integration. Passing current tests does not prove cross-application Work Session or archival behavior.

Full GitHub development CI builds the Folio scheme and runs the Core and three shared app
schemes in parallel on separate Macs. Drafts get repository checks; identical
recently validated source trees can reuse full evidence.
See [Development CI](docs/development-ci.md) for triggers, local reproduction,
and the boundary between CI evidence and release validation.

## Release identity

Suite apps, its five owned frameworks, and bundled services inherit the version
and build from the shared Suite configuration, currently **0.1.0 (1)**. UndoKit
has its own release identity.
Builds and archives leave the Suite configuration unchanged. Use the Ruby workflow in
[Suite version and build numbering](docs/release-numbering.md) to record and verify
the resulting shipping bundles. See [Suite installer](docs/installer.md) for the
PKG staging command and clean-install proof procedure.

## Names and ownership

Application, framework, test, and pasteboard identifiers use `dev.foliosuite`; document-type identifiers use `app.foliosuite`. Write declares `app.foliosuite.Write.Doc` (`.flwrbundle`); Research declares `app.foliosuite.Research.Doc` (`.flrsbundle`). Composer reserves `app.foliosuite.Composer.Doc` (`.flcpbundle`); its old SQLite document scaffold is no longer registered, and package persistence remains to be implemented. The paired bundle/ZIP declarations and reserved Composer bundle are listed in [document file types](docs/document-file-types.md). ZIP handling is not yet implemented. Public Swift types use domain names; `@objc` runtime names remain only where Cocoa storyboards or document registration require them.

Write's first editor uses `.flwrbundle` packages containing a Core Data store, with NSDocument hosting in-process persistence behind WriteKit. Research uses `.flrsbundle` packages containing a closed `Library.sqlite` snapshot and preserves additional package members. Its source catalog remains an empty shell. The early Write package schema is documented in `docs/architecture/native-work-v1.md`; neither application implements complete archival folio exchange. The approved [document lifecycle](docs/architecture/document-lifecycle-contract.md) selects efficient Core Data working storage, shared on-demand domain hosts, and a Suite-wide `.folio` archive. These require explicit implementation slices; current registrations and snapshot stores do not implement them. Issue #13 remains retired as superseded.

## Coordinated changes

Use one branch for coordinated changes across Core framework targets, Write, Research, and Composer. Commit source, project references, shared schemes, and documentation together so each revision describes a coherent Suite. Keep issue tracking and cross-Suite architecture in this repository, and symbol documentation alongside its owning code.

## Interface design

Keep application and reusable Kit interfaces in storyboards so designers can inspect and edit their layout in Interface Builder. Controllers own behavior and model integration; runtime construction is reserved for genuinely dynamic content.

Write's menus live in `Write/Write/Base.lproj/Main.storyboard`. Its document window, native toolbar, Manuscript sidebar, reusable text editor, inline warning marker and popover, and help content live in `Core/WriteKit/Resources/Base.lproj/Editor.storyboard`, bundled with WriteKit. The native toolbar is attached to the Editor Window scene. Its semantic E icons live in `Core/WriteKit/Resources/Formatting.xcassets`. Edit those scenes to change layout, labels, symbols, and spacing. The editor loads that framework resource explicitly, independent of the host application's main storyboard.

## Localization

Keep user-facing strings in the owning bundle’s catalogs, with stable semantic keys and English defaults. See [Localization](docs/localization.md) for Interface Builder keys, translator context, and the catalog extraction check.

## Data modeling

Use Xcode’s versioned Core Data model editor for persistent schemas. WriteKit’s authoritative model is `Core/WriteKit/Resources/Work.xcdatamodeld`; edit entities, attributes, inverses, ordered relationships, validation, and deletion rules there. The private store adapter loads the compiled model from WriteKit rather than reconstructing the schema in code. Managed objects stay inside that adapter; application callers use the Kit’s public model interface.

Work and History models use Swift as their source language and **Category/Extension** code generation. Maintain small internal `NSManagedObject` class declarations; let Xcode generate the properties from the model during the build. Do not copy or edit generated property files. Use typed properties, fetches, and compiler-checked key paths in the adapters. Prefer generated Swift scalar types for required values; retain nullable representations where absence is meaningful. Managed-object classes stay inside their owning Kit. Follow [ADR 0018](docs/adr/0018-prefer-swift-enforced-invariants.md) for Swift-enforced invariants and the remaining runtime validation obligations.

The current pre-alpha model replaces the experimental code-defined format without a migration requirement. Model versions remain explicit so compatibility can be governed as the project matures.

## Public Kit interfaces

Follow [ADR 0017](docs/adr/0017-discoverable-swift-interfaces-and-resources.md):
collect public declarations in `Interface/`, grouped by capability as useful,
with DocC beside the declarations and an entry-point guide in the module's
README or DocC overview. Keep `AppDelegate.swift` at each app's source root.
Group implementation areas under top-level `Modules/`, alongside `Interface/`
and `Resources/`; module folders do not automatically become separate targets.
Collect bundled resources at the owning app or framework's root or in its
top-level `Resources/` directory. Future internal libraries remain components
of that enclosing product, with resource ownership retained by the product.

Prefer protocols and classes where they naturally express contracts or identity;
use structs and enums naturally for values and alternatives. Swift-required or
naturally colocated declaration code may remain in `Interface/`; do not add
forwarding types or protocols solely to satisfy the layout. Source organization
serves comprehension independently of later interface narrowing or behavioral
refactoring. Keep access control intentional; folder placement does not require
making an app-internal declaration public.

The six frameworks publish Swift modules.
Callers, including each owning application, use `import KitName` and public Swift declarations. Keep implementation types
internal or private, and keep production callers free of `@testable import`.
Update DocC together with public declarations. Framework source files compile
into their owning target; callers do not add repository source or header paths.

Swift 6 language mode uses explicit isolation: UI owners are `@MainActor`, while
immutable values and pure composition remain nonisolated. Core Data managed
objects stay inside their store adapter. Preserve Objective-C runtime names only
where Cocoa storyboards, document registration, or XPC require interoperability.
The Kits publish Swift modules without authored module maps, umbrella headers,
or generated Objective-C headers. Framework identity and version remain in each
bundle's Info.plist.

UndoKit owns generic history, coordination and storage safeguards. WriteKit owns
Work semantics, effects, receipts, resources and [checkpoint recovery](docs/architecture/work-history.md).
Update the binary target and publisher checks together as described in
[Suite version and build identity](docs/release-numbering.md).
Run `bash scripts/check-build.sh` for both architectures. Run
`bash scripts/check-history-runtime.sh FRAMEWORK_DIRECTORY` on signed products
with the Suite products directory or an app's `Contents/Frameworks` directory.
If you override Xcode's cloned packages directory, set `FOLIO_SOURCE_PACKAGES_DIR`
to the same absolute path. Framework development and scale probes live in
[UndoKit](https://github.com/Folio-Suite/UndoKit).

### Packages and lint

Each project uses Up to Next Major Version requirements with minimum versions
Defaults 9.0.9, swift-collections 1.7.1, swift-algorithms 1.2.1,
and SwiftLintPlugins 0.65.1. All native targets run the SwiftLint build plugin.
Keep the three libraries available in Xcode and commit resolved package files
with deliberate upgrades. Link a product only to a target that imports it.
Use Defaults for preferences, Collections for suitable data structures, and
Algorithms for suitable sequence operations as those needs arise.
When adding the first use, check both distribution layouts and update the
runtime inventory checks if Xcode needs to embed a library.

`.swiftlint.yml` adapts the maintainer's KitchenMemory configuration for AppKit
and the Folio source layout. Each project directory has a small `.swiftlint.yml`
that inherits the root configuration because Xcode's build plugin searches only
within that project directory. Keep shared rules in the root configuration so
command-line and Xcode lint use the same policy. Fix lint errors before review; warnings guide focused
cleanup. The repository build scripts pass `-skipPackagePluginValidation` to run
the resolved SwiftLint plugin in unattended builds. Xcode may ask local
contributors to trust this package plugin when first opening the workspace.

## Kit documentation

FolioKit, WriteKit, ResearchKit, ComposerKit, TypographyKit, UndoKit, and future Kits use DocC at a standard suitable for a public API. UndoKit's package owns its catalog; the five Folio-owned frameworks keep theirs with their source. Each catalog states the product's ownership and boundary, current supported behavior, public import and hosting rules, and material limitations where applicable. Keep claims aligned with public Swift declarations and implemented behavior. Describe planned capabilities as plans, not current APIs. Add examples only for implemented public APIs and verify that they match current callers; scaffold catalogs must not invent examples for unavailable behavior. Document caller-facing contracts beside declarations, and validate generated documentation when interfaces change. See [ADR 0008](docs/adr/0008-public-api-quality-kit-documentation.md) for scope and expectations.

## Licensing

Shared `IDETemplateMacros.plist` files in the workspace and each project configure
Xcode's `FILEHEADER` macro for new Objective-C and Swift source files. They insert
the creation year, `the Folio Project` attribution, and the MIT SPDX identifier.
These templates affect new files; they do not rewrite existing headers or update
copyright years on every build. Authored files with other comment syntax follow the
conventions below.

Folio and its components use the MIT License. Use `the Folio Project` as the copyright holder in project notices and Xcode organization metadata. Add `SPDX-FileCopyrightText: 2026 the Folio Project` (using the appropriate creation year) and `SPDX-License-Identifier: MIT` in the file format’s comment syntax to new project-authored files. Keep shebangs, XML declarations, Xcode encoding markers, and Markdown front matter in their required positions. Do not create license sidecars. Project-owned assets and formats without comments, such as JSON, are covered by the repository’s MIT license. Preserve upstream authorship and license terms for imported `.agents/skills` and the Contributor Covenant in `CODE_OF_CONDUCT.md`.

Environment-generated files do not require copyright or SPDX notices, and must
not receive license sidecars. This includes Xcode-generated or maintained Core
Data model XML (such as `HistoryV1.xcdatamodel/contents`), storyboards, project
files, shared schemes, and generated source. Accept the development environment’s
serialization changes without restoring notices it removes. This exemption does
not remove attribution or license obligations for imported third-party material.
