// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import SwiftUI
import Testing

@testable import PhotosAppUI

/// Parts of the app outside the window that `AppLockGate` covers (SPEC §8).
@Suite struct PrivacyGateTests {
    @Test func aSectionClosesWhenTheAppGoesAway() {
        for phase in [ScenePhase.inactive, .background] {
            var lock = SectionLock()
            // The system's prompt makes the scene inactive before the answer.
            lock.sceneChanged(to: phase)
            lock.startOpening()
            #expect(!lock.isOpen)
            lock.finishOpening()
            #expect(lock.isOpen)
            lock.sceneChanged(to: .active)
            #expect(lock.isOpen)
            lock.sceneChanged(to: phase)
            #expect(!lock.isOpen && !lock.isOpening)
        }
    }

    /// "Delete permanently?" must not close the list it asks about.
    @Test func aQuestionOfTheSectionKeepsItOpenUntilTheAppIsGone() {
        var lock = SectionLock()
        lock.startOpening()
        lock.finishOpening()
        lock.sceneChanged(to: .inactive, isAsking: true)
        #expect(lock.isOpen)
        lock.sceneChanged(to: .background, isAsking: true)
        #expect(!lock.isOpen)
    }

    @Test func leavingDuringTheAnimationKeepsItClosed() {
        var lock = SectionLock()
        lock.startOpening()
        lock.sceneChanged(to: .background)
        lock.finishOpening()
        #expect(!lock.isOpen)
    }

    #if os(macOS)
        @Test func theMenuBarPanelShowsNothingBehindTheLock() {
            func content(shown: Bool = true, locked: Bool = false, guest: Bool = false, broken: Bool = false, signedIn: Bool = true)
                -> MenuBarPanelContent
            {
                MenuBarPanelContent(
                    isShown: shown, isLocked: locked, isGuestModeActive: guest, hasDatabaseProblem: broken, isSignedIn: signedIn)
            }
            #expect(content() == .account)
            #expect(content(locked: true) == .locked)
            #expect(content(locked: true, guest: true) == .locked)
            #expect(content(guest: true) == .guestMode)
            #expect(content(signedIn: false) == .signedOut)
            #expect(content(shown: false) == .nothing)
            #expect(content(broken: true, signedIn: false) == .databaseProblem)
            #expect(content(locked: true, broken: true, signedIn: false) == .locked)
        }
    #endif
}
