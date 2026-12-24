// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

#if canImport(AVFoundation)
    import AVFoundation
    import CoreMedia
    import CoreVideo
    import Foundation

    /// Shared steps for the videos the app writes: memory films, Live Photo effects and then-and-now clips.
    ///
    /// Frames are rendered as fast as the device can, not in real time. The encoder takes that badly unless the inputs
    /// are marked as real-time, and AVFoundation's suspending append and finish calls can stay suspended for ever.
    /// Every wait here is bounded, so a stalled encoder fails the export instead of hanging it.
    enum VideoWriting {
        /// How long one frame may wait for the encoder.
        static let frameTimeout: Duration = .seconds(20)
        /// How long the writer may take to finish the file.
        static let finishTimeout: Duration = .seconds(30)

        /// Marks an input that receives frames in bursts.
        ///
        /// Without `expectsMediaDataInRealTime`, the encoder builds a deep look-ahead queue for offline input. When
        /// frames arrive faster than it drains, it can stop accepting frames for good, with no error and no CPU use.
        static func prepare(_ input: AVAssetWriterInput) {
            input.expectsMediaDataInRealTime = true
        }

        /// Appends one frame, waiting while the encoder is busy.
        ///
        /// Uses the non-suspending append and polls until the input takes the frame. Throws when the writer fails,
        /// the task is cancelled, or the frame waits longer than `frameTimeout`.
        static func append(
            _ buffer: CVReadOnlyPixelBuffer, at time: CMTime, to receiver: AVAssetWriterInput.PixelBufferReceiver,
            writer: AVAssetWriter
        ) async throws {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: frameTimeout)
            while true {
                try Task.checkCancellation()
                if try receiver.appendImmediately(buffer, with: time) { return }
                if let error = writer.error { throw error }
                if clock.now >= deadline { throw CocoaError(.fileWriteUnknown) }
                try await Task.sleep(for: .milliseconds(2))
            }
        }

        /// Finishes the file. A writer that does not report back within `finishTimeout`, or a cancelled task, ends
        /// the wait at once, cancels the writer and throws. Check `writer.status` afterwards, as with the plain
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
                        try? await Task.sleep(for: finishTimeout)
                        if !Task.isCancelled, gate.end(.failure(CocoaError(.fileWriteUnknown))) { cancelWriter() }
                    }
                    gate.setTimer(timer)
                }
            } onCancel: {
                if gate.end(.failure(CancellationError())) { cancelWriter() }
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
