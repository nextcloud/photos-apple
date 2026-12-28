// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import SwiftUI
import Synchronization
import Testing

@testable import PhotosAppUI

/// The welcome into the Library (SPEC §17.6.3).

@Suite struct WelcomeTests {
    @Test func welcomeIsShortAndOnlyFadesWithReduceMotion() {
        let motion = WelcomeTiming(reduceMotion: false)
        let still = WelcomeTiming(reduceMotion: true)
        #expect(motion.total <= 1.2)
        #expect(still.total <= 1.2)
        #expect(still.iconEndScale == 1)
        #expect(motion.iconEndScale > 1)
        #expect(motion.revealDuration <= 0.4)
    }

    @MainActor @Test func greetingUsesTheNameWhenThereIsOne() {
        #expect(FirstLaunchWelcome.greeting(name: "Anna") == "Welcome, Anna")
        #expect(FirstLaunchWelcome.greeting(name: "") == "Welcome")
    }
}

@Suite struct WelcomeHoldTests {
    @Test func aBusyMomentStartsTheHoldAgain() {
        var calm = 0.0
        calm = WelcomeTiming.calmTime(after: calm, step: 0.05, took: 0.05)
        calm = WelcomeTiming.calmTime(after: calm, step: 0.05, took: 0.06)
        #expect(abs(calm - 0.11) < 0.0001)
        // The main thread was busy for a second: nothing was seen meanwhile.
        #expect(WelcomeTiming.calmTime(after: calm, step: 0.05, took: 1) == 0)
    }

    @Test func theHoldEndsWhenItWasSeenLongEnough() async {
        let clock = StepClock(sleepTakes: .milliseconds(50))
        await WelcomeTiming.holdCalmly(0.2, limit: 1, clock: clock)
        #expect(clock.elapsed >= .milliseconds(200))
        #expect(clock.elapsed <= .milliseconds(250))
    }

    /// An app that never calms down: every short wait takes much longer than asked for.
    @Test func theHoldNeverWaitsLongerThanItsLimit() async {
        let clock = StepClock(sleepTakes: .milliseconds(300))
        await WelcomeTiming.holdCalmly(0.2, limit: 1, clock: clock)
        #expect(clock.elapsed > .seconds(1))
        #expect(clock.elapsed <= .milliseconds(1300))
    }
}

/// A clock that only moves when somebody sleeps, always by the same time: a busy machine cannot change the result.
private final class StepClock: Clock {
    struct Instant: InstantProtocol {
        var offset: Duration
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private let sleepTakes: Duration
    private let time = Mutex(Duration.zero)

    init(sleepTakes: Duration) { self.sleepTakes = sleepTakes }

    var elapsed: Duration { time.withLock { $0 } }
    var now: Instant { Instant(offset: elapsed) }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        time.withLock { $0 += sleepTakes }
    }
}
