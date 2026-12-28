// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosBackup
import Testing

@testable import PhotosAppUI

/// "Backup is off" in the account menu and the notice at the newest photos of the Library.
@Suite struct BackupReminderTests {
    @Test func offeredOnlyWhileBackupCouldBeOnAndIsNot() {
        var settings = BackupSettings()
        #expect(BackupReminder.isOffered(isAvailable: true, settings: settings))
        #expect(!BackupReminder.isOffered(isAvailable: false, settings: settings))
        settings.filesAppMode = .keepFiles
        #expect(!BackupReminder.isOffered(isAvailable: true, settings: settings))
        settings.filesAppMode = .notUsed
        settings.isEnabled = true
        #expect(!BackupReminder.isOffered(isAvailable: true, settings: settings))
    }

    @Test func theNoticeWaitsForTheSecondLaunchAndGoesForGood() {
        #expect(!BackupReminder.isDue(isOffered: true, showsTips: true, launches: 1, isDismissed: false))
        #expect(BackupReminder.isDue(isOffered: true, showsTips: true, launches: 2, isDismissed: false))
        #expect(!BackupReminder.isDue(isOffered: true, showsTips: true, launches: 9, isDismissed: true))
        #expect(!BackupReminder.isDue(isOffered: true, showsTips: false, launches: 9, isDismissed: false))
        #expect(!BackupReminder.isDue(isOffered: false, showsTips: true, launches: 9, isDismissed: false))
    }

    @Test func allBackedUpNamesTheBurstPhotosThatAreNot() {
        #expect(DeviceBackupWording.summary(.allBackedUp, burstFramesLeftOut: 1) == "Backed up, except 1 burst photo")
        #expect(DeviceBackupWording.summary(.allBackedUp, burstFramesLeftOut: 9) == "Backed up, except 9 burst photos")
        #expect(DeviceBackupWording.summary(.allBackedUp) == DeviceBackupWording.summary(.allBackedUp, burstFramesLeftOut: 0))
        #expect(DeviceBackupWording.summary(.allBackedUp)?.contains("burst") == false)
    }
}
