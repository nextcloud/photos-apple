// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import SwiftUI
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

    @Test func theHoldEndsAndNeverWaitsLongerThanItsLimit() async {
        let clock = ContinuousClock()
        let start = clock.now
        await WelcomeTiming.holdCalmly(0.2, limit: 1)
        let took = clock.now - start
        #expect(took >= .milliseconds(200))
        #expect(took < timingBudget(.seconds(2)))
    }
}
