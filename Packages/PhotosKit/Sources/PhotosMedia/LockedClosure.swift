// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

/// A closure stored beside a lock, not as the value of a `Mutex` itself.
///
/// A bare function value read through the generic `inout` of `Mutex.withLock` is wrapped in another pair of
/// reabstraction thunks on every read, and the write-back keeps the wrapped copy (swiftlang/swift#91348). The wrappers
/// accumulate in the stored value, so after thousands of reads calling the closure overflows the thread's stack —
/// unoptimized builds, and some optimized ones, crash after scrolling through a large library. A struct field crosses
/// `withLock` as plain bytes and is never re-wrapped: read it with `withLock { $0.closure }`.
struct LockedClosure<Closure: Sendable>: Sendable {
    var closure: Closure?

    init(_ closure: Closure? = nil) {
        self.closure = closure
    }
}
