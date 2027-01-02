// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import PhotosMedia

/// The time limits of video exports count only while the app runs (SPEC §15.8): a suspended app must not fail its export.
@Suite(.timeLimit(.minutes(1))) struct VideoWritingTests {
    @Test func shortStepsAddUp() {
        let start = ContinuousClock.now
        var time = RunningTime(at: start)
        for step in 1...100 { time.tick(at: start + .milliseconds(200 * step)) }
        #expect(time.elapsed == .seconds(20))
        #expect(time.elapsed >= VideoWriting.frameTimeout)
    }

    @Test func aSuspensionCountsAsOneShortStep() {
        let start = ContinuousClock.now
        var time = RunningTime(at: start)
        time.tick(at: start + .milliseconds(100))
        // The app was suspended for an hour between two looks at the clock.
        time.tick(at: start + .seconds(3600))
        #expect(time.elapsed == .milliseconds(100) + RunningTime.longestStep)
        #expect(time.elapsed < VideoWriting.frameTimeout)
        time.tick(at: start + .seconds(3600) + .milliseconds(100))
        #expect(time.elapsed == .milliseconds(200) + RunningTime.longestStep)
    }

    /// Still bounded: a stalled encoder ends the wait.
    @Test func theWaitEnds() async {
        let start = ContinuousClock.now
        await RunningTime.sleep(for: .milliseconds(300))
        #expect(ContinuousClock.now - start >= .milliseconds(300))
    }

    @Test func aCancelledWaitReturnsAtOnce() async {
        // Wait until the task runs before timing the cancellation: the whole suite runs in parallel, and contention on
        // the cooperative executor before the task starts is not time the cancelled wait took.
        let (started, continuation) = AsyncStream<Void>.makeStream()
        let task = Task {
            continuation.yield()
            await RunningTime.sleep(for: .seconds(50))
        }
        var next = started.makeAsyncIterator()
        _ = await next.next()
        let start = ContinuousClock.now
        task.cancel()
        await task.value
        #expect(ContinuousClock.now - start < .seconds(25))
    }
}
