// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

#if canImport(AVFoundation)
    import AVFoundation
    import CoreMedia
    import CoreVideo
    import Foundation

    /// Shared steps for the videos the app writes: memory films, Live Photo effects and then-and-now clips.
    ///
    /// Frames are rendered as fast as the device can, not in real time. The receiver's non-suspending
    /// `appendImmediately` takes bursts without needing the inputs to be marked as real-time, and AVFoundation's
    /// suspending finish call can stay suspended for ever. Every wait here is bounded, so a stalled encoder fails the
    /// export instead of hanging it. The limits count only the time the app ran (`RunningTime`): an export that was
    /// suspended with the app goes on when the user comes back.
    enum VideoWriting {
        /// How long one frame may wait for the encoder.
        static let frameTimeout: Duration = .seconds(20)
        /// How long the writer may take to finish the file.
        static let finishTimeout: Duration = .seconds(30)

        /// Appends one frame, waiting while the encoder is busy.
        ///
        /// Uses the non-suspending append and polls until the input takes the frame. Throws when the writer fails,
        /// the task is cancelled, or the frame waits longer than `frameTimeout` of running time.
        static func append(
            _ buffer: CVReadOnlyPixelBuffer, at time: CMTime, to receiver: AVAssetWriterInput.PixelBufferReceiver,
            writer: AVAssetWriter
        ) async throws {
            var waited = RunningTime()
            while true {
                try Task.checkCancellation()
                if try receiver.appendImmediately(buffer, with: time) { return }
                if let error = writer.error { throw error }
                if waited.tick() >= frameTimeout { throw CocoaError(.fileWriteUnknown) }
                try await Task.sleep(for: .milliseconds(2))
            }
        }

        /// Finishes the file. A writer that does not report back within `finishTimeout` of running time, or a cancelled
        /// task, ends the wait at once, cancels the writer and throws. Check `writer.status` afterwards, as with the plain
        /// `finishWriting()`.
        static func finish(_ writer: AVAssetWriter) async throws {
            try Task.checkCancellation()
            if writer.status != .writing { return }
            let gate = FinishGate()
            // `status` and `cancelWriting()` may be used from another thread; the SDK does not mark the writer as Sendable.
            let cancellation = UnsafeSendable(value: writer)
            let cancelWriter: @Sendable () -> Void = {
                if cancellation.value.status == .writing { cancellation.value.cancelWriting() }
            }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    gate.install(continuation)
                    writer.finishWriting {
                        gate.end(.success(()))
                    }
                    let timer = Task {
                        await RunningTime.sleep(for: finishTimeout)
                        if !Task.isCancelled, gate.end(.failure(CocoaError(.fileWriteUnknown))) { cancelWriter() }
                    }
                    gate.setTimer(timer)
                }
            } onCancel: {
                if gate.end(.failure(CancellationError())) { cancelWriter() }
            }
        }
    }

    /// How long something has waited while the app was running. A clock goes on while the system has the app suspended, so
    /// a limit measured with one had passed when the user came back, and the export failed though nothing was stuck. This
    /// adds up the short steps between two looks at the clock instead: a step that took much longer than it should was a
    /// suspension and counts as a short one.
    struct RunningTime {
        /// The most one step counts. Longer than any wait between two looks at the clock here.
        static let longestStep: Duration = .milliseconds(500)
        /// How often `sleep(for:)` looks at the clock.
        static let pollInterval: Duration = .milliseconds(250)

        private(set) var elapsed: Duration = .zero
        private var last: ContinuousClock.Instant

        init(at now: ContinuousClock.Instant = .now) { last = now }

        /// Adds the time since the last look and returns the sum.
        @discardableResult
        mutating func tick(at now: ContinuousClock.Instant = .now) -> Duration {
            elapsed += max(.zero, min(last.duration(to: now), Self.longestStep))
            last = now
            return elapsed
        }

        /// Returns after `duration` of running time, or at once when the task is cancelled.
        static func sleep(for duration: Duration) async {
            var time = RunningTime()
            while time.elapsed < duration {
                do { try await Task.sleep(for: min(pollInterval, duration - time.elapsed)) } catch { return }
                time.tick()
            }
        }
    }

    /// Carries a value across tasks when the type itself is not marked as Sendable.
    private struct UnsafeSendable<Value>: @unchecked Sendable {
        let value: Value
    }

    /// Ends a wait once: whichever comes first of the completion callback and the timeout resumes the continuation.
    /// Later calls do nothing.
    private final class FinishGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, any Error>?
        private var result: Result<Void, any Error>?
        private var timer: Task<Void, Never>?

        /// Takes the continuation. If the wait has already ended (cancellation before installation), resumes it at once.
        func install(_ continuation: CheckedContinuation<Void, any Error>) {
            let result: Result<Void, any Error>? = lock.withLock {
                if let result { return result }
                self.continuation = continuation
                return nil
            }
            if let result { continuation.resume(with: result) }
        }

        /// Remembers the timer so the first `end` can cancel it. A timer set after the wait ended is cancelled.
        func setTimer(_ task: Task<Void, Never>) {
            let ended: Bool = lock.withLock {
                if result != nil { return true }
                timer = task
                return false
            }
            if ended { task.cancel() }
        }

        /// Ends the wait once; returns true to the caller that ended it.
        @discardableResult
        func end(_ result: Result<Void, any Error>) -> Bool {
            let (first, continuation, timer): (Bool, CheckedContinuation<Void, any Error>?, Task<Void, Never>?) = lock.withLock {
                guard self.result == nil else { return (false, nil, nil) }
                self.result = result
                let continuation = self.continuation
                self.continuation = nil
                let timer = self.timer
                self.timer = nil
                return (true, continuation, timer)
            }
            timer?.cancel()
            continuation?.resume(with: result)
            return first
        }
    }
#endif
