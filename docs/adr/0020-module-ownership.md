<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Choose modules for safety, correctness and clarity

Accepted on 2026-12-12 for Folio-Suite applications, Kits, libraries and tools.

When introducing or splitting a module, explain which mistake the interface
prevents, which rule its owner can verify and which decisions callers can
stop making. Test the rule through that interface, including a case where
the operation must refuse invalid input or recover from failure.

For example, ComposerKit owns publication choices. It supplies selected
breaks to [TypographyKit](../../TypographyKit/README.md), which checks that
a break is legal and maps the composition back to the original text.
A caller can rely on that mapping without reproducing text shaping.
[Composition tests](../../TypographyKit/TypographyKitTests/CompositionTests.swift)
exercise both valid input and a refused break.

Give a module a separate compiler target when doing so lets Swift enforce a
dependency or access rule that matters. Check both a permitted use and a
forbidden one. Keep the work with its existing owner if moving it would
make callers coordinate the same mutable state or repeat the same checks.

This builds on [discoverable interfaces](0017-discoverable-swift-interfaces-and-resources.md)
and [Swift-enforced invariants](0018-prefer-swift-enforced-invariants.md).
The [Core frameworks](0016-core-framework-project.md) and
[independently versioned UndoKit](0019-undokit-package-boundary.md) retain
their existing ownership and distribution arrangements. Each project chooses
the target structure that enforces its own rules.
