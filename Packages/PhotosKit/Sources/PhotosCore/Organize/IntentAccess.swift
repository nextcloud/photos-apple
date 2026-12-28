// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation

/// What Shortcuts, Siri and widgets' actions may reach of the account (SPEC §8, §16.4).
///
/// The intents run without a window, so nothing they do passes the lock screen of the app (`AppLockGate`). Every intent
/// that reads, exports, shares or changes photos gets its session here.
@MainActor
public enum IntentAccess {
    public enum Refusal: Error, Equatable, Sendable {
        case signedOut
        /// App lock is on and the app is locked: it has to be opened and unlocked first.
        case locked
        /// Guest Mode shows one album or memory and nothing else.
        case guestMode
    }

    /// The session an intent may use. Refused while the app is locked, also when it was unlocked but has been away for
    /// longer than "Lock after" since, and in Guest Mode.
    public static func session(of app: AppModel) throws(Refusal) -> SessionModel {
        try check()
        guard let session = app.session, !session.isSignedOut else { throw .signedOut }
        return session
    }

    /// Throws while nothing of the account may be used.
    public static func check() throws(Refusal) {
        try check(lock: .shared, isGuestModeActive: GuestMode.shared.isActive)
    }

    static func check(lock: AppLock, isGuestModeActive: Bool, now: Date = Date()) throws(Refusal) {
        // The app may have gone away unlocked and not come back since: only then the time decides.
        lock.refresh(now: now)
        if lock.requiresUnlock { throw .locked }
        if isGuestModeActive { throw .guestMode }
    }
}
