// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Synchronization
import Testing

@testable import PhotosCore
@testable import PhotosModel
@testable import PhotosNetworking

/// The checksums the Duplicates screen compares (SPEC §7.15).
@Suite struct DuplicateChecksumsTests {
    func item(_ id: FileID, etag: String = "e") -> MediaItem {
        MediaItem(fileId: id, path: "/\(id).jpg", mimeType: "image/jpeg", etag: etag)
    }

    @Test func aVersionOfAFileIsAskedForOnce() async {
        let asked = Mutex<[[FileID]]>([])
        let source = DuplicateChecksums { ids in
            asked.withLock { $0.append(ids) }
            return [1: ["SHA1": "aa"]]
        }
        #expect(await source.checksums(of: [item(1), item(2)]) == [1: ["SHA1": "aa"]])
        // Also that there is none is remembered.
        #expect(await source.checksums(of: [item(1), item(2)]) == [1: ["SHA1": "aa"]])
        #expect(asked.withLock { $0 } == [[1, 2]])
        _ = await source.checksums(of: [item(1, etag: "new"), item(2)])
        #expect(asked.withLock { $0 } == [[1, 2], [1]])
    }

    @Test func offlineNothingIsKnownAndNothingRemembered() async {
        let offline = Mutex(true)
        let source = DuplicateChecksums { _ in
            if offline.withLock({ $0 }) { throw NetworkError.offline }
            return [1: ["SHA1": "aa"]]
        }
        #expect(await source.checksums(of: [item(1)]).isEmpty)
        offline.withLock { $0 = false }
        #expect(await source.checksums(of: [item(1)]) == [1: ["SHA1": "aa"]])
    }

    /// What a stock server answers (Nextcloud 35).
    @Test func readsTheServersAnswer() async throws {
        let server = StubServer()
        server.set {
            $0.responses["SEARCH /remote.php/dav/"] = .init(
                status: 207,
                body: """
                    <?xml version="1.0"?><d:multistatus xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns"><d:response>\
                    <d:href>/remote.php/dav/files/alice/a.jpg</d:href><d:propstat><d:prop><oc:fileid>7</oc:fileid><oc:checksums>\
                    <oc:checksum>SHA1:E04A MD5:0b ADLER32:1</oc:checksum></oc:checksums></d:prop><d:status>HTTP/1.1 200 OK</d:status>\
                    </d:propstat></d:response></d:multistatus>
                    """)
        }
        let connection = ServerConnection(
            serverURL: server.url, userId: "alice", loginName: "alice", appPassword: "x", userAgent: "tests")
        let http = server.http()
        let api = PhotosAPI(dav: DAVClient(http: http, connection: connection), ocs: OCSClient(http: http, connection: connection))
        let found = try await DuplicateChecksums.fetch([7], api: api)
        #expect(found == [7: ["SHA1": "e04a", "MD5": "0b"]], "\(server.requests.map(\.line))")
    }
}
