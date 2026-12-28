// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import PhotosCore

/// What Shortcuts and Siri may reach while the app is locked (SPEC §8, §16.4).
@MainActor
@Suite struct IntentAccessTests {
    func refusal(_ lock: AppLock, guest: Bool = false, now: Date = Date()) -> IntentAccess.Refusal? {
        do throws(IntentAccess.Refusal) {
            try IntentAccess.check(lock: lock, isGuestModeActive: guest, now: now)
            return nil
        } catch {
            return error
        }
    }

    @Test func nothingIsReachedWhileTheAppIsLocked() {
        // Shortcuts starts the app in the background: it was not unlocked since.
        #expect(refusal(AppLock(settings: { (true, 60) })) == .locked)
        #expect(refusal(AppLock(settings: { (false, 60) })) == nil)
    }

    @Test func theLockClosesWithoutTheAppComingBack() {
        let lock = AppLock(settings: { (true, 60) })
        lock.unlockForTesting()
        let start = Date()
        #expect(refusal(lock, now: start) == nil)
        lock.didGoAway(now: start)
        #expect(refusal(lock, now: start.addingTimeInterval(30)) == nil)
        #expect(refusal(lock, now: start.addingTimeInterval(61)) == .locked)
    }

    @Test func guestModeShowsNothingElse() {
        #expect(refusal(AppLock(settings: { (false, 60) }), guest: true) == .guestMode)
    }

    /// Every intent of the file that reads or changes the library asks for an unlocked device, and gets the account through
    /// `IntentSession`, which is where the lock is checked. A new intent that forgets either is found here.
    @Test func everyLibraryIntentIsProtected() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../App/Shared/OrganizeIntents.swift").standardized
        let source = try String(contentsOf: file, encoding: .utf8)
        let parts = source.components(separatedBy: "\nstruct ").dropFirst()
            .filter { $0.prefix { $0 != "{" }.contains("Intent") && $0.contains("func perform()") }
        #expect(parts.count >= 12)
        for part in parts {
            let name = part.prefix { $0 != ":" }
            #expect(part.contains("authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication"), "\(name)")
            // Those that only open a place of the app go through its lock screen like any link.
            #expect(part.contains("IntentSession.current()") || part.contains("IntentModes = .foreground(.immediate)"), "\(name)")
        }
        #expect(source.contains("IntentAccess.session(of:"))
    }
}
