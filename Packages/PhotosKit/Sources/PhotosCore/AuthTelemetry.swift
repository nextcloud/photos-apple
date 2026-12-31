// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Synchronization

/// Privacy-safe authentication state for diagnostics (P0.4): no passwords, tokens, account names or URLs are kept.
///
/// It records what the app observed (challenges, successful authenticated requests and the outcome of a 401
/// verification) so an export can tell a revoked app password from a temporary network, TLS or server failure.
public final class AuthTelemetry: Sendable {
    public enum State: String, Sendable, Equatable {
        case signedIn = "signed in"
        case verifying = "verifying"
        case signedOut = "signed out"
    }

    public enum VerificationOutcome: Sendable, Equatable {
        /// The server accepted the stored app password: the 401 was transient or stale.
        case verified
        /// The server confirmed the app password is no longer valid.
        case rejected
        /// The verification could not reach a verdict (offline, timeout, 5xx, maintenance, TLS, …).
        case temporary(reason: String)
    }

    public struct Snapshot: Sendable, Equatable {
        public var state: State
        public var lastSuccess: Date?
        public var lastFailure: String?
        public var lastFailureAt: Date?
        public var lastChallengeAt: Date?
        public var lastVerificationAt: Date?
        public var challenges = 0
        public var verifications = 0
        public var recoveries = 0
    }

    private let storage: Mutex<Snapshot>

    public init(state: State = .signedIn) {
        storage = Mutex(Snapshot(state: state))
    }

    public func snapshot() -> Snapshot { storage.withLock { $0 } }

    /// A request with the app password got a 2xx answer.
    public func recordAuthenticated(now: Date = Date()) {
        storage.withLock { snapshot in
            snapshot.lastSuccess = now
            if snapshot.state == .verifying { snapshot.state = .signedIn }
        }
    }

    /// A request got HTTP 401 and the account is being verified. The credentials are not considered invalid yet.
    public func recordChallenge(now: Date = Date()) {
        storage.withLock { snapshot in
            guard snapshot.state != .signedOut else { return }
            snapshot.state = .verifying
            snapshot.challenges += 1
            snapshot.lastChallengeAt = now
            snapshot.lastFailure = "HTTP 401"
            snapshot.lastFailureAt = now
        }
    }

    /// The result of the profile check after a 401.
    public func recordVerification(_ outcome: VerificationOutcome, now: Date = Date()) {
        storage.withLock { snapshot in
            snapshot.verifications += 1
            snapshot.lastVerificationAt = now
            switch outcome {
            case .verified:
                snapshot.state = .signedIn
                snapshot.recoveries += 1
                snapshot.lastSuccess = now
                snapshot.lastFailure = "HTTP 401 (app password verified valid)"
                snapshot.lastFailureAt = now
            case .rejected:
                snapshot.state = .signedOut
                snapshot.lastFailure = "HTTP 401 (app password rejected)"
                snapshot.lastFailureAt = now
            case .temporary(let reason):
                snapshot.state = .signedIn
                snapshot.lastFailure = "Verification failed: \(reason)"
                snapshot.lastFailureAt = now
            }
        }
    }

    /// The account was marked signed out without a new profile check (e.g. its stored password is gone).
    public func recordSignedOut(reason: String, now: Date = Date()) {
        storage.withLock { snapshot in
            snapshot.state = .signedOut
            snapshot.lastFailure = reason
            snapshot.lastFailureAt = now
        }
    }
}
