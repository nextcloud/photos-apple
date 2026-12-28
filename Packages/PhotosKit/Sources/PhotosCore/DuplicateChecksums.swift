// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import PhotosBackup
import PhotosModel
import PhotosNetworking

/// The checksums the server keeps for files that look like duplicates (SPEC §7.15). Asked for once per version of a file
/// while the app runs: Clean up and the Duplicates screen show the same answer.
public actor DuplicateChecksums {
    /// More files than this are not asked for; the rest are only "probably" duplicates.
    static let most = 2000
    static let batch = 50

    private struct Key: Hashable {
        var fileId: FileID
        var etag: String
    }

    private let fetch: @Sendable ([FileID]) async throws -> [FileID: [String: String]]
    private var known: [Key: [String: String]] = [:]

    public init(api: PhotosAPI) {
        self.init { ids in try await Self.fetch(ids, api: api) }
    }

    init(fetch: @escaping @Sendable ([FileID]) async throws -> [FileID: [String: String]]) {
        self.fetch = fetch
    }

    /// The checksums of `items` by algorithm. A file is missing when the server has none for it, or did not answer.
    public func checksums(of items: [MediaItem]) async -> [FileID: [String: String]] {
        let open = items.filter { known[Key(fileId: $0.fileId, etag: $0.etag)] == nil }.prefix(Self.most)
        for start in stride(from: open.startIndex, to: open.endIndex, by: Self.batch) {
            let batch = open[start..<min(start + Self.batch, open.endIndex)]
            // Offline or a slow server: the list appears all the same, with what is known.
            guard !Task.isCancelled, let found = try? await fetch(batch.map(\.fileId)) else { break }
            for item in batch { known[Key(fileId: item.fileId, etag: item.etag)] = found[item.fileId] ?? [:] }
        }
        var result: [FileID: [String: String]] = [:]
        for item in items {
            if let digests = known[Key(fileId: item.fileId, etag: item.etag)], !digests.isEmpty { result[item.fileId] = digests }
        }
        return result
    }

    static func fetch(_ ids: [FileID], api: PhotosAPI) async throws -> [FileID: [String: String]] {
        let property = QName(XMLNamespace.oc, "checksums")
        let search = DAVSearch(
            select: [DAVProp.fileId, property], scopes: [DAVSearch.Scope(href: api.connection.filesHref("/"))],
            condition: .or(ids.map { .eq(DAVProp.fileId, String($0)) }))
        var result: [FileID: [String: String]] = [:]
        for resource in try await api.dav.search(search, timeout: 15) {
            guard let id = resource.int64(DAVProp.fileId), let node = resource.node(property) else { continue }
            let values = node.children(QName(XMLNamespace.oc, "checksum")).map(\.value) + [node.value]
            let digests = ServerFileInfo.parseChecksums(values)
            result[id] = Dictionary(uniqueKeysWithValues: digests.map { ($0.key.rawValue, $0.value) })
        }
        return result
    }
}
