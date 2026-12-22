// swift-tools-version: 6.0
// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import PackageDescription

let package = Package(
    name: "UndoKit",
    platforms: [.macOS(.v14)],
    products: [.library(name: "UndoKit", targets: ["UndoKit"])],
    targets: [
        .binaryTarget(
            name: "UndoKit",
            url: "https://github.com/Folio-Suite/UndoKit/releases/download/1.1.0/UndoKit-1.1.0-build8.xcframework.zip",
            checksum: "09597fba23b01d1dfe15d5831f1aee968544b711f4ba5090dc88414a727e438d"
        ),
    ]
)
