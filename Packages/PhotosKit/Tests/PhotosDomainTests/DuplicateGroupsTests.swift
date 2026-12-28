// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import PhotosDomain
@testable import PhotosModel

/// Which files count as copies of each other (SPEC §7.15): never two different photos called identical.
@Suite struct DuplicateGroupsTests {
    static let time = Date(timeIntervalSince1970: 1_767_225_600)

    func file(_ id: FileID, _ path: String, size: Int64 = 100, second: Double = 0, width: Int? = 4000) -> MediaItem {
        MediaItem(
            fileId: id, path: path, mimeType: "image/jpeg", size: size, modifiedAt: Self.time, capturedAt: Self.time + second,
            width: width, height: width == nil ? nil : 3000)
    }

    func ids(_ groups: [Duplicates.Group]) -> [Set<FileID>] { groups.map { Set($0.items) }.sorted { $0.min()! < $1.min()! } }

    @Test func sizeSecondDimensionsAndNameMakeProbableCopies() {
        let groups = Duplicates.groups([
            file(1, "/a.jpg"), file(2, "/copy/a.jpg"), file(3, "/x/a.jpg", size: 101), file(4, "/y/a.jpg", width: nil),
            file(5, "/z/a.jpg", second: 3),
        ])
        #expect(ids(groups) == [[1, 2]])
        #expect(groups[0].wastedBytes == 100)
        #expect(!groups[0].isVerified)
    }

    /// Two frames of a burst can have the same size, second and dimensions: they are no copies.
    @Test func differentNamesWithoutChecksumsAreNoCopies() {
        #expect(Duplicates.groups([file(1, "/IMG_0001.HEIC"), file(2, "/IMG_0002.HEIC")]).isEmpty)
    }

    @Test func equalChecksumsAreIdenticalWhateverTheName() {
        let groups = Duplicates.groups(
            [file(1, "/IMG_1.jpg"), file(2, "/2026/holiday.jpg")], checksums: [1: ["SHA1": "aa"], 2: ["SHA1": "aa", "MD5": "bb"]])
        #expect(ids(groups) == [[1, 2]])
        #expect(groups[0].isVerified)
    }

    @Test func differentChecksumsAreNoCopiesWhateverTheName() {
        #expect(
            Duplicates.groups([file(1, "/a.jpg"), file(2, "/b/a.jpg")], checksums: [1: ["SHA1": "aa"], 2: ["SHA1": "ab"]]).isEmpty)
        // One algorithm agrees and the other does not: not the same file.
        #expect(
            Duplicates.groups(
                [file(1, "/a.jpg"), file(2, "/b/a.jpg")],
                checksums: [1: ["SHA1": "aa", "MD5": "1"], 2: ["SHA1": "aa", "MD5": "2"]]
            ).isEmpty)
    }

    /// A file without a checksum makes the set unverified, and joins only photos it has the name of.
    @Test func aFileWithoutChecksumJoinsByName() {
        let checksums: [FileID: [String: String]] = [1: ["SHA1": "aa"], 2: ["SHA1": "aa"], 3: ["SHA1": "cc"]]
        let items = [file(1, "/a.jpg"), file(2, "/b/a.jpg"), file(3, "/c/other.jpg"), file(4, "/d/a (1).jpg")]
        let groups = Duplicates.groups(items, checksums: checksums)
        #expect(ids(groups) == [[1, 2, 4]])
        #expect(!groups[0].isVerified)
        // Two different photos of that name: nobody knows of which one it is a copy.
        let ambiguous = Duplicates.groups(
            [file(1, "/a.jpg"), file(2, "/b/a.jpg"), file(4, "/d/a.jpg")], checksums: [1: ["SHA1": "aa"], 2: ["SHA1": "bb"]])
        #expect(ambiguous.isEmpty)
    }

    @Test func groupsOfOneBucketHaveTheirOwnIds() {
        let groups = Duplicates.groups([file(1, "/a.jpg"), file(2, "/x/a.jpg"), file(3, "/b.jpg"), file(4, "/x/b.jpg")])
        #expect(ids(groups) == [[1, 2], [3, 4]])
        #expect(Set(groups.map(\.id)).count == 2)
    }

    @Test(arguments: [
        "IMG_1 (1).jpg", "IMG_1 (12).JPG", "img_1 copy.jpeg", "IMG_1 copy 2.jpg", "IMG_1 - Kopie.jpg", "IMG_1 - Copy (2).jpg", "IMG_1(1).jpg",
        "IMG_1 (copy 3).jpg", "IMG_1_copy.jpg", "IMG_1.jpg",
    ])
    func namesOfCopies(_ name: String) {
        #expect(Duplicates.isCopyName("IMG_1.JPG", name), "\(name)")
    }

    @Test(arguments: [("IMG_1.jpg", "IMG_2.jpg"), ("Trip (1).jpg", "Trip (2).jpg"), ("IMG_1.jpg", "IMG_1.png"), ("copy.jpg", "(1).jpg")])
    func namesOfOtherPhotos(_ first: String, _ second: String) {
        #expect(!Duplicates.isCopyName(first, second))
    }

    @Test func numberedPhotosAreCopiesOnlyOfAnOriginal() {
        let numbered = [file(1, "/Trip (1).jpg"), file(2, "/Trip (2).jpg")]
        #expect(Duplicates.groups(numbered).isEmpty)
        #expect(ids(Duplicates.groups(numbered + [file(3, "/Trip.jpg")])) == [[1, 2, 3]])
    }

    @Test func decomposedAndComposedNamesAreTheSame() {
        #expect(Duplicates.isCopyName("Übung.jpg", "U\u{308}bung.jpg"))
    }
}
