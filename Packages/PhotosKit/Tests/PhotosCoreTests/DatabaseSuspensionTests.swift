// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import Synchronization
import Testing

@testable import PhotosCore
@testable import PhotosModel
@testable import PhotosStore

/// When the databases are closed for the app's suspension (SPEC §5.4.2). The system is played by the test: the real
/// notifications would reach the databases of the tests that run at the same time.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct DatabaseSuspensionTests {
    final class Sleepers: Sendable {
        let waiting = Mutex<[(Duration, CheckedContinuation<Void, any Error>)]>([])
    }

    @MainActor final class FakeSystem {
        var log: [String] = []
        var isInBackground = false
        var isWorking = false
        var expired: (@MainActor () -> Void)?
        var openTasks = 0
        /// The timers that wait, by their delay.
        let sleepers = Sleepers()

        func start(_ suspension: DatabaseSuspension) {
            suspension.start(
                system: DatabaseSuspension.System(
                    suspend: { self.log.append("suspend") }, resume: { self.log.append("resume") },
                    isInBackground: { self.isInBackground },
                    beginTask: { expired in
                        self.expired = expired
                        self.openTasks += 1
                        return 1
                    },
                    endTask: { _ in
                        self.expired = nil
                        self.openTasks -= 1
                    },
                    sleep: { [sleepers] delay in
                        try await withCheckedThrowingContinuation { waiting in sleepers.waiting.withLock { $0.append((delay, waiting)) } }
                        try Task.checkCancellation()
                    }),
                isWorking: { self.isWorking })
        }

        /// Lets the newest timer run out (the ones before it were cancelled) and returns how long it would have waited.
        func passTime() async -> Duration? {
            _ = await eventually { self.sleepers.waiting.withLock { !$0.isEmpty } }
            let waiting = sleepers.waiting.withLock { all in
                defer { all = [] }
                return all
            }
            for (_, sleeper) in waiting { sleeper.resume() }
            for _ in 0..<20 { await Task.yield() }
            try? await Task.sleep(for: .milliseconds(20))
            return waiting.last?.0
        }
    }

    let suspension = DatabaseSuspension()
    let system = FakeSystem()

    func leave() {
        system.isInBackground = true
        suspension.enteredBackground()
    }

    func comeBack() {
        system.isInBackground = false
        suspension.enteredForeground()
    }

    @Test func closesAMomentAfterTheAppLeftAndOpensWhenItIsBack() async {
        system.start(suspension)
        leave()
        // Not at once: the app keeps running until what it was writing is written.
        #expect(system.log.isEmpty)
        #expect(system.openTasks == 1)
        #expect(await system.passTime() == DatabaseSuspension.grace)
        #expect(system.log == ["suspend"])
        #expect(system.openTasks == 0)
        comeBack()
        #expect(system.log == ["suspend", "resume"])
        comeBack()
        #expect(system.log == ["suspend", "resume"])
    }

    @Test func aShortVisitElsewhereClosesNothing() async {
        system.start(suspension)
        leave()
        comeBack()
        #expect(system.openTasks == 0)
        _ = await system.passTime()
        #expect(system.log.isEmpty)
    }

    /// The system ends the time early: closed at once, before the app is suspended.
    @Test func closesWhenTheTimeIsUp() {
        system.start(suspension)
        system.isWorking = true
        leave()
        system.expired?()
        #expect(system.log == ["suspend"])
        #expect(system.openTasks == 0)
    }

    /// A backup pass that uses the time after the app left goes on until it ends or the time does.
    @Test func workUnderWayIsWaitedFor() async {
        system.start(suspension)
        system.isWorking = true
        leave()
        _ = await system.passTime()
        #expect(system.log.isEmpty)
        #expect(await system.passTime() == DatabaseSuspension.recheck)
        #expect(system.log.isEmpty)
        system.isWorking = false
        _ = await system.passTime()
        #expect(system.log == ["suspend"])
    }

    /// A background task has minutes of its own; the short time of the app ends in between.
    @Test func aBackgroundTaskKeepsThemOpen() async {
        system.start(suspension)
        leave()
        _ = await system.passTime()
        #expect(system.log == ["suspend"])

        suspension.wake()
        #expect(system.log == ["suspend", "resume"])
        await suspension.whileAwake {
            _ = await system.passTime()
            system.expired?()
            #expect(system.log == ["suspend", "resume"])
        }
        // Its time is over with it: at once, nothing else keeps the app running.
        #expect(system.log == ["suspend", "resume", "suspend"])
    }

    /// A push or an intent wakes the suspended app, which then rests again by itself.
    @Test func wakingIsForAWhile() async {
        system.start(suspension)
        leave()
        _ = await system.passTime()
        suspension.wake()
        suspension.wake()
        #expect(system.log == ["suspend", "resume"])
        #expect(system.openTasks == 1)
        #expect(await system.passTime() == DatabaseSuspension.awakeTime)
        #expect(system.log == ["suspend", "resume", "suspend"])
        // In front it does nothing.
        comeBack()
        suspension.wake()
        #expect(system.openTasks == 0)
    }

    /// At launch the app counts as in the background until its first window is there.
    @Test func aLaunchIntoTheForegroundClosesNothing() async {
        system.isInBackground = true
        system.start(suspension)
        system.isInBackground = false
        #expect(await system.passTime() == DatabaseSuspension.awakeTime)
        #expect(system.log.isEmpty)
        #expect(system.openTasks == 0)
    }

    @Test func withoutAStartNothingHappens() async {
        suspension.enteredBackground()
        suspension.wake()
        await suspension.whileAwake {}
        #expect(!suspension.isSuspended)
        #expect(system.log.isEmpty)
    }

    /// The databases listen to GRDB's notifications, and what a suspended one says is no damage and no failure.
    @Test func databasesObserveTheNotifications() throws {
        let database = try AccountDatabase.temporary()
        #expect(database.writer.configuration.observesSuspensionNotifications)
        #expect(AccountDatabase.isInterruption(DatabaseError(resultCode: .SQLITE_ABORT)))
        #expect(AccountDatabase.isInterruption(DatabaseError(resultCode: .SQLITE_INTERRUPT)))
        #expect(!AccountDatabase.isInterruption(DatabaseError(resultCode: .SQLITE_CORRUPT)))
        #expect(!AccountDatabase.isInterruption(CancellationError()))
    }
}
