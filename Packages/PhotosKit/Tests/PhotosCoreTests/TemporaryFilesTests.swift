// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import PhotosModel
import Testing

@testable import PhotosCore

/// Photos the app wrote into the temporary directory do not outlive their account or the next launch (SPEC §8).
@Suite struct TemporaryFilesTests {
    let sandbox = Sandbox()

    func names() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path(percentEncoded: false)))
    }

    @Test func aLaunchRemovesWhatEarlierRunsLeft() async throws {
        defer { sandbox.remove() }
        let leftovers =
            TemporaryFiles.Folder.allCases.map(\.rawValue) + TemporaryFiles.workFolders
            + ["Import-1", "DeviceVideo-2", "Sweep-3", UUID().uuidString, "panorama-7.heic", "12-abc.mp4"]
        // What the next backup goes on with, and what others put there.
        let others = ["Backup", "com.apple.something", "panorama.txt", "holiday-1.mp4", "TemporaryItems"]
        for name in leftovers + others { try sandbox.write(to: sandbox.root.appending(path: "\(name)/a.jpg")) }

        await TemporaryFiles.sweep(sandbox.root)?.value

        #expect(try names() == Set(others + ["Container"]))
        #expect(TemporaryFiles.sweep(sandbox.root) == nil)
    }

    @Test func removingAnAccountRemovesItsCopies() throws {
        defer { sandbox.remove() }
        let alice = AccountID(rawValue: "alice@cloud.example.com")
        let bob = AccountID(rawValue: "bob@cloud.example.com")
        for path in ["Export/1/a.jpg", "Share/a.jpg", "MemoryFilms/a.mp4", "Uploads/b.jpg", "Backup/c.heic"] {
            try sandbox.write(to: sandbox.root.appending(path: path))
        }
        for id in [alice, bob] { try sandbox.write(to: sandbox.root.appending(path: "EditWith/\(id.storageKey)/a.psd")) }

        TemporaryFiles.removeFiles(of: alice, in: sandbox.root)

        // The photo Bob is editing in another app stays, and so do uploads and backups under way.
        #expect(Sandbox.files(in: sandbox.root) == ["Backup/c.heic", "EditWith/\(bob.storageKey)/a.psd", "Uploads/b.jpg"])
    }
}
