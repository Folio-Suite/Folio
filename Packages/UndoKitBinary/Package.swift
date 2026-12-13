// swift-tools-version: 6.0
// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import PackageDescription

let package = Package(
    name: "UndoKitBinary",
    platforms: [.macOS(.v14)],
    products: [.library(name: "UndoKit", targets: ["UndoKit"])],
    targets: [
        .binaryTarget(
            name: "UndoKit",
            url: "https://github.com/Folio-Suite/UndoKit/releases/download/1.0.0/UndoKit-1.0.0-build5.xcframework.zip",
            checksum: "2cab934cb8a280391064415abaa5a4d1b9697a5b37501182024a0c4c00b12e7c"
        ),
    ]
)
