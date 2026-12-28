// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import PhotosBackup
@testable import PhotosModel
@testable import PhotosNetworking
@testable import PhotosStore

// Round 13: one file the server always fails on (5xx), or never answers, must not keep the others from being backed up.

extension BackupEngineTests {
    private var broken: NetworkError { .http(status: 500, message: nil) }

    @Test func aFileTheServerAlwaysFailsOnDoesNotBlockTheOthers() async throws {
        addPhotos(["0001", "0002", "0003"])
        remote.state.withLock { $0.uploadErrors["IMG_0001.heic"] = broken }
        await engine.run(settings)
        #expect(remote.uploads == ["IMG_0002.heic", "IMG_0003.heic"])
        #expect(status.phase == .incomplete(failed: 1))
        #expect(status.lastFailure == broken.localizedDescription)
        #expect(try await entry("0001")?.attempts == 1)

        // It backs off; when it is due again it comes after what is new.
        addPhotos(["0004"])
        clock.advance(BackupPolicy.retryBase + 1)
        await engine.run(settings)
        #expect(remote.attempts == ["IMG_0001.heic", "IMG_0002.heic", "IMG_0003.heic", "IMG_0004.heic", "IMG_0001.heic"])
        #expect(try await entry("0001")?.attempts == 2)
    }

    @Test func aBrokenServerEndsThePassAfterSeveralFiles() async throws {
        addPhotos((1...9).map { "000\($0)" })
        remote.state.withLock { $0.uploadError = broken }
        await engine.run(settings)
        #expect(remote.attempts.count == BackupPolicy.maxServerFailures)
        #expect(status.phase == .failed(broken.localizedDescription))
        #expect(status.failed == BackupPolicy.maxServerFailures)
        #expect(status.pending == 9 - BackupPolicy.maxServerFailures)

        // Those back off: the next pass goes on with the others.
        remote.state.withLock { $0.uploadError = nil }
        await engine.run(settings)
        #expect(remote.uploads == ["IMG_0006.heic", "IMG_0007.heic", "IMG_0008.heic", "IMG_0009.heic"])
    }

    @Test func onlyFailuresInARowMeanTheServer() async throws {
        addPhotos((1...9).map { "000\($0)" })
        remote.state.withLock { state in
            for number in [1, 2, 3, 4, 6, 7, 8, 9] { state.uploadErrors["IMG_000\(number).heic"] = broken }
        }
        await engine.run(settings)
        #expect(remote.attempts.count == 9)
        #expect(remote.uploads == ["IMG_0005.heic"])
        #expect(status.phase == .incomplete(failed: 8))
    }

    @Test func aFileThatNeverGetsAnAnswerGoesLastAndThenBacksOff() async throws {
        addPhotos(["0001", "0002", "0003"])
        remote.state.withLock { $0.uploadErrors["IMG_0001.heic"] = .timedOut }
        // It ends the pass: it may as well be the connection.
        await engine.run(settings)
        #expect(remote.uploads.isEmpty)
        #expect(try await entry("0001")?.state == BackupItemState.pending.rawValue)
        // The next pass takes the others first.
        await engine.run(settings)
        #expect(remote.uploads == ["IMG_0002.heic", "IMG_0003.heic"])
        // Three times is enough: it is a failure of this file, with a reason the user can read.
        await engine.run(settings)
        #expect(try await entry("0001")?.state == BackupItemState.failed.rawValue)
        #expect(status.lastFailure == NetworkError.timedOut.localizedDescription)
        await engine.run(settings)
        #expect(status.phase == .incomplete(failed: 1))
        #expect(remote.attempts.filter { $0 == "IMG_0001.heic" }.count == 3)
    }

    @Test func maintenanceStillEndsThePassWithoutAFailure() async throws {
        addPhotos(["0001", "0002"])
        remote.state.withLock { $0.uploadError = .maintenance }
        await engine.run(settings)
        #expect(remote.attempts.count == 1)
        #expect(status.failed == 0)
        #expect(status.pending == 2)
    }
}

extension BackgroundBackupTests {
    @Test func aServerErrorReportedByTheSystemBacksOffAndTheOthersGoOn() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        addPhotos(["0001", "0002"])
        let engine = await makeEngine(maxJobs: 1)
        let pass = Task { await engine.run(settings) }
        #expect(await eventually { transport.started.count == 1 })
        await report(engine, "IMG_0001.heic", status: 500)
        #expect(await eventually { transport.started.count == 2 })
        await report(engine, "IMG_0002.heic")
        await pass.value
        #expect(status.phase == .incomplete(failed: 1))
        #expect(try await entry(engine, "0001")?.state == BackupItemState.failed.rawValue)
        #expect(try await entry(engine, "0002")?.state == BackupItemState.uploaded.rawValue)
    }
}
