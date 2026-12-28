// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import PhotosStore
import Testing

@testable import PhotosCore

@Suite("What a sync's state means for the screens")
struct LibraryLoadStateTests {
    /// A screen that depends on it is not drawn again (and an open menu keeps its entries) while a sync goes through its steps.
    @Test("The steps of a sync are no change")
    func steps() {
        let first: [SyncStatus] = [.initialSync(itemsFetched: 0), .initialSync(itemsFetched: 9), .initialSync(itemsFetched: 5000)]
        #expect(first.allSatisfy { LibraryLoadState($0) == .firstSync })
        let later: [SyncStatus] = [
            .idle(lastSync: nil), .syncing, .reconciling(itemsChecked: 0), .reconciling(itemsChecked: 200), .idle(lastSync: .now),
        ]
        #expect(later.allSatisfy { LibraryLoadState($0) == .loaded })
    }

    @Test("Offline and failed only count while the library was never read")
    func stopped() {
        #expect(LibraryLoadState(.offline(lastSync: nil)) == .offline)
        #expect(LibraryLoadState(.failed(message: "No", lastSync: nil)) == .failed(message: "No"))
        #expect(LibraryLoadState(.offline(lastSync: .now)) == .loaded)
        #expect(LibraryLoadState(.failed(message: "No", lastSync: .now)) == .loaded)
    }
}
