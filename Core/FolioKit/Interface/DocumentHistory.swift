// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

/// A page of recoverable versions from one Document. The owning Kit resolves
/// the selected versions on demand and supplies its own comparison and recovery.
public struct DocumentHistoryPage: Sendable {
    /// A named checkpoint. Its identity is independent of its display name.
    public struct Version: Identifiable, Hashable, Sendable {
        /// Identifier scoped to the Document.
        public let id: UUID
        /// User-supplied name, which may be empty or repeated.
        public let name: String
        /// Time of capture.
        public let recordedAt: Date

        /// Creates one entry without loading its content.
        public init(id: UUID, name: String, recordedAt: Date) {
            self.id = id
            self.name = name
            self.recordedAt = recordedAt
        }
    }

    /// Chronological metadata, independent of the active Undo position.
    public let versions: [Version]
    /// Pass back unchanged for more results. A nil cursor ends paging.
    public let nextCursor: Int64?

    /// Creates a page with a continuation from its history provider.
    public init(versions: [Version], nextCursor: Int64?) {
        self.versions = versions
        self.nextCursor = nextCursor
    }
}

/// Selection shared by history browsers. Choosing versions never edits the Document.
public struct DocumentHistorySelection: Sendable {
    /// Checkpoint from which to recover material.
    public var source: UUID?
    /// A second checkpoint, or nil for the current Document.
    public var comparison: UUID?
    /// Loaded versions, in provider order.
    public private(set) var versions: [DocumentHistoryPage.Version] = []
    /// Continuation for the next request.
    public private(set) var nextCursor: Int64?

    /// Starts with the current Document as the comparison destination.
    public init() {}

    /// Appends metadata without changing an existing selection.
    public mutating func append(_ page: DocumentHistoryPage) {
        versions.append(contentsOf: page.versions)
        nextCursor = page.nextCursor
        if source == nil { source = versions.first?.id }
    }
}
