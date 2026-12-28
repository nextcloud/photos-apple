// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Compression
import Foundation
import Testing

@testable import PhotosBackup

/// ZIP archives whose numbers are made up: refused with an error, never a trap or a full disk.
@Suite struct ZipSafetyTests {
    /// An archive of one entry whose central directory says what the test wants.
    struct Archive {
        var name = "a.jpg"
        var method: UInt16 = 0
        var content = Data("hello".utf8)
        /// Overrides what the directory says; larger than 32 bit goes into a ZIP64 extra field.
        var size: UInt64?
        var compressedSize: UInt64?
        var offset: UInt64 = 0
        /// A ZIP64 end record with these values.
        var zip64: (directorySize: UInt64, directoryOffset: UInt64, recordOffset: UInt64?)?

        func bytes() -> Data {
            var crc = CRC32()
            crc.update(method == 0 ? content : ZipSafetyTests.inflated)
            let name = Data(self.name.utf8)
            let size = size ?? UInt64(content.count)
            let compressed = compressedSize ?? UInt64(content.count)
            var file = Data()
            file.put(UInt32(0x0403_4b50), UInt16(45), UInt16(0), method, UInt32(0))
            file.put(crc.value, UInt32(content.count), UInt32(content.count), UInt16(name.count), UInt16(0))
            file += name + content

            var extra = Data()
            func short(_ value: UInt64) -> UInt32 {
                guard value >= 0xFFFF_FFFF else { return UInt32(value) }
                extra.put(value)
                return 0xFFFF_FFFF
            }
            let (shortSize, shortCompressed, shortOffset) = (short(size), short(compressed), short(offset))
            if !extra.isEmpty {
                var field = Data()
                field.put(UInt16(1), UInt16(extra.count))
                extra = field + extra
            }
            let directoryOffset = file.count
            file.put(UInt32(0x0201_4b50), UInt16(45), UInt16(45), UInt16(0), method, UInt32(0))
            file.put(crc.value, shortCompressed, shortSize, UInt16(name.count), UInt16(extra.count), UInt16(0), UInt16(0), UInt16(0))
            file.put(UInt32(0), shortOffset)
            file += name + extra
            let directorySize = file.count - directoryOffset
            if let zip64 {
                let record = file.count
                file.put(UInt32(0x0606_4b50), UInt64(44), UInt16(45), UInt16(45), UInt32(0), UInt32(0))
                file.put(UInt64(1), UInt64(1), zip64.directorySize, zip64.directoryOffset)
                file.put(UInt32(0x0706_4b50), UInt32(0), zip64.recordOffset ?? UInt64(record), UInt32(1))
                file.put(UInt32(0x0605_4b50), UInt32(0), UInt16(0xFFFF), UInt16(0xFFFF), UInt32.max, UInt32.max, UInt16(0))
            } else {
                file.put(UInt32(0x0605_4b50), UInt32(0), UInt16(1), UInt16(1), UInt32(directorySize), UInt32(directoryOffset), UInt16(0))
            }
            return file
        }

        func write() throws -> URL {
            let url = FileManager.default.temporaryDirectory.appending(path: "zip-safety-\(UUID().uuidString).zip")
            try bytes().write(to: url)
            return url
        }
    }

    /// 4 MB of zeros, which DEFLATE packs into a few kilobytes.
    static let inflated = Data(count: 4 << 20)
    static let deflated: Data = {
        var target = Data(count: 1 << 20)
        let count = target.withUnsafeMutableBytes { output in
            inflated.withUnsafeBytes { input in
                compression_encode_buffer(
                    output.bindMemory(to: UInt8.self).baseAddress!, output.count, input.bindMemory(to: UInt8.self).baseAddress!,
                    input.count, nil, COMPRESSION_ZLIB)
            }
        }
        return target.prefix(count)
    }()

    func open(_ archive: Archive) throws -> (ZipReader, URL) {
        let url = try archive.write()
        do {
            return (try ZipReader(url: url), url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    @Test func aSoundArchiveIsRead() throws {
        for archive in [
            Archive(), Archive(method: 8, content: Self.deflated, size: UInt64(Self.inflated.count)),
        ] {
            let (reader, url) = try open(archive)
            defer { try? FileManager.default.removeItem(at: url) }
            let entry = try #require(reader.entries.first)
            #expect(try reader.data(of: entry, limit: 8 << 20) == (archive.method == 0 ? archive.content : Self.inflated))
        }
    }

    static let directoryPlaces: [(UInt64, UInt64)] = [
        (.max, .max), (.max, 1), (1, .max), (UInt64(Int64.max), UInt64(Int64.max)), (1 << 40, 0),
    ]

    @Test(arguments: directoryPlaces) func impossibleDirectoryPlacesAreRefused(size: UInt64, offset: UInt64) {
        #expect(throws: ZipReader.ZipError.self) { try open(Archive(zip64: (size, offset, nil))) }
    }

    @Test(arguments: [UInt64.max, UInt64(Int64.max), 1 << 40] as [UInt64]) func impossibleRecordPlacesAreRefused(offset: UInt64) {
        #expect(throws: ZipReader.ZipError.self) { try open(Archive(zip64: (10, 0, offset))) }
    }

    @Test(arguments: [UInt64.max, UInt64.max - 29, UInt64(Int64.max), 1 << 40] as [UInt64]) func impossibleEntriesAreRefused(value: UInt64)
    {
        #expect(throws: ZipReader.ZipError.self) { try open(Archive(offset: value)) }
        #expect(throws: ZipReader.ZipError.self) { try open(Archive(compressedSize: value)) }
        // Sizes are added up for the progress of an import.
        #expect(throws: ZipReader.ZipError.self) { try open(Archive(method: 8, size: value)) }
    }

    /// The directory says 100 bytes, the data unpacks to 4 MB: not more than one piece is written before it stops.
    @Test func anEntryThatUnpacksToMoreThanItSaysStops() throws {
        let (reader, url) = try open(Archive(method: 8, content: Self.deflated, size: 100))
        defer { try? FileManager.default.removeItem(at: url) }
        let entry = try #require(reader.entries.first)
        var written = 0
        #expect(throws: ZipReader.ZipError.corrupt("a.jpg")) { try reader.stream(entry) { written += $0.count } }
        #expect(written == 0)
    }

    /// A stored entry's size is what the callers' limits look at.
    @Test func aStoredEntryLargerThanItSaysIsRefused() throws {
        let (reader, url) = try open(Archive(content: Data(count: 100_000), size: 10))
        defer { try? FileManager.default.removeItem(at: url) }
        let entry = try #require(reader.entries.first)
        #expect(throws: ZipReader.ZipError.corrupt("a.jpg")) { try reader.data(of: entry, limit: 1000) }
    }
}

private extension Data {
    mutating func put(_ values: any FixedWidthInteger...) {
        for value in values { append(contentsOf: Self.bytes(value)) }
    }

    static func bytes<Value: FixedWidthInteger>(_ value: Value) -> [UInt8] {
        Swift.withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }
}
