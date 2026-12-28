// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import PhotosModel
@testable import PhotosNetworking

/// The server names files (`nc:file-name`); those names become files on the device when a photo is exported or shared.
@Suite struct SafeFileNameTests {
    @Test(arguments: [
        ("IMG_0001.jpg", "IMG_0001.jpg"), ("Fotos 2019: Ö (1).HEIC", "Fotos 2019: Ö (1).HEIC"), (".hidden.png", ".hidden.png"),
        ("日本.jpg", "日本.jpg"), ("👨‍👩‍👧.jpg", "👨‍👩‍👧.jpg"), ("../../Library/x.jpg", "x.jpg"), ("/etc/passwd", "passwd"), ("a/b/", "b"),
        ("..", "photo"), (".", "photo"), ("", "photo"), ("///", "photo"), ("a/..", "photo"), ("a\u{0}b\n.jpg", "ab.jpg"),
    ])
    func oneComponentIsLeft(name: String, expected: String) {
        #expect(SafeFileName.component(name) == expected)
    }

    static func response(_ properties: String, href: String) -> Data {
        Data(
            """
            <?xml version="1.0"?><d:multistatus xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">
            <d:response><d:href>\(href)</d:href><d:propstat><d:prop>
            <oc:fileid>42</oc:fileid><d:getcontenttype>image/jpeg</d:getcontenttype><d:resourcetype/>\(properties)
            </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>
            """.utf8)
    }

    @Test func aPhotoNeverHasANameThatLeavesItsFolder() throws {
        let data = Self.response(
            "<nc:file-name>../../../Library/Preferences/x.jpg</nc:file-name>", href: "/nextcloud/remote.php/dav/files/alice/Photos/a.jpg")
        let resource = try #require(try MultiStatus.parse(data).first)
        let item = try #require(MediaParser.mediaItem(from: resource, connection: connection))
        #expect(item.name == "x.jpg")
        #expect(item.path == "/Photos/a.jpg")

        let child = try #require(
            try MultiStatus.parse(
                Self.response("<nc:file-name>..</nc:file-name>", href: "/nextcloud/remote.php/dav/photos/alice/sharedalbums/Trip/42-a.jpg")
            ).first)
        #expect(MediaParser.collectionChild(from: child)?.item.name == "42")
    }
}
