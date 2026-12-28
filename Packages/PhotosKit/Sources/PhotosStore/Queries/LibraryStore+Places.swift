// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import PhotosDomain
import PhotosModel

/// The server's places in the view the user chose. The server counts every photo it knows; "My Photos" counts its own.
extension LibraryStore {
    /// `places` as this view has them: with its number of photos and its newest one as cover, without the places it has no
    /// photo of; most photographed first. "All Photos" is what the server says.
    public func places(_ places: [Place]) async throws -> [Place] {
        guard scope.scope != .all else { return places }
        let sql = """
            SELECT media.place, count(*), media.fileId, max(\(Self.timestamp)) FROM media
            WHERE media.place IS NOT NULL AND \(visible) GROUP BY media.place
            """
        let own = try await database.writer.read { db -> [String: (count: Int, cover: FileID)] in
            var own: [String: (count: Int, cover: FileID)] = [:]
            // SQLite takes the columns next to max() from the row that has it.
            for row in try Row.fetchAll(db, sql: sql) { own[row[0]] = (row[1], row[2]) }
            return own
        }
        return places.compactMap { place -> Place? in
            guard let mine = own[place.name] else { return nil }
            var place = place
            place.itemCount = mine.count
            place.coverFileId = mine.cover
            return place
        }
        .sorted { $0.itemCount > $1.itemCount }
    }

    /// The photos among `fileIds` that are in this view. "All Photos" keeps also what the index does not have.
    public func inView(_ fileIds: [FileID]) async throws -> Set<FileID> {
        guard scope.scope != .all else { return Set(fileIds) }
        let visible = visible
        return try await database.writer.read { db in
            var kept = Set<FileID>()
            for chunk in fileIds.chunked(500) {
                let marks = databaseQuestionMarks(count: chunk.count)
                kept.formUnion(
                    try FileID.fetchAll(
                        db, sql: "SELECT media.fileId FROM media WHERE media.fileId IN (\(marks)) AND \(visible)",
                        arguments: StatementArguments(chunk)))
            }
            return kept
        }
    }
}
