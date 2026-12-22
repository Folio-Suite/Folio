<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Consume UndoKit as a signed SwiftPM binary target

Accepted for the UndoKit 1.0 refresh. This supersedes the checkout, native
project and distribution decisions in [ADR 0019](0019-undokit-package-boundary.md).
UndoKit keeps its source, releases and history contracts in its own repository.

## Decision

Folio pins [UndoKit 1.1.0 build 8](https://github.com/Folio-Suite/UndoKit/releases/tag/1.1.0)
in [a local Swift package](../../Packages/UndoKit/Package.swift).
SwiftPM resolves and checks the published ZIP on a normal workspace build.
The Core project references the package for resolution. WriteKit stages its
universal Mac framework and matching dSYM before linking. Existing framework
references provide the single link and embed path. Linking a package product
as well would let Xcode embed an extra copy in the shared Suite.

The [build verifier](../../scripts/undokit.rb) removes AppleDouble
sidecars from a private copy of the resolved artifact in WriteKit's target
temporary directory. The sandboxed script moves complete verified bundles to
its two declared outputs and leaves the package cache untouched.
It requires a valid sealed XCFramework, the approved Apple
Distribution identity, team, leaf certificate fingerprint, code directory hash
and secure timestamp. A mismatch stops the build. Subsequent local signing and
standalone load path normalization apply only to the staged products.

The installed Suite shares one framework in `/Library/Frameworks`. During a
Suite archive, WriteKit copies the verified framework beside the five owned Kits.
The development signing step signs those final copies in Xcode's staging directory.
The [standalone wrapper](../../scripts/build-standalone.sh) embeds one copy in
each app's `Contents/Frameworks` after Xcode builds the Kits. Both layouts keep the models and privacy
manifest inside UndoKit. Verify both architectures and exercise [runtime
identity](../../scripts/check-history-runtime.sh) when changing the pin.
See [release numbering](../release-numbering.md) for archived candidate rules.
