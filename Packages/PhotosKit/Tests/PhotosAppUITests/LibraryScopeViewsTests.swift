// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import PhotosDomain
import PhotosModel
import PhotosStore
import Testing

@testable import PhotosAppUI

/// What the Library does around "My Photos" and "All Photos" (SPEC §23).
@MainActor @Suite struct LibraryScopeViewsTests {
    func media(_ id: FileID, _ time: Double) -> GridMedia {
        let date = Date(timeIntervalSince1970: time)
        return GridMedia(
            MediaItem(fileId: id, path: "/Photos/\(id).jpg", mimeType: "image/jpeg", etag: "e", modifiedAt: date, capturedAt: date))
    }

    func model(_ items: [GridMedia]) -> GridModel { GridModel(items: items, sectioning: .timeline(.day), order: .newestFirst) }

    @Test func theLibraryStaysAtThePhotoClosestInTime() {
        let all = model([media(5, 500), media(4, 400), media(3, 300), media(2, 200), media(1, 100)])
        let mine = model([media(5, 500), media(4, 400), media(1, 100)])
        let position = LibraryScopePosition()
        // Photo 3 is not in the other view.
        position.leave(top: 3, isAtNewest: false, model: all)
        #expect(position.arrive(in: .empty) == nil, "not there yet")
        #expect(position.arrive(in: mine) == 4)
        #expect(position.arrive(in: mine) == nil, "once")
        // Photo 4 is: the grid itself stays there.
        position.leave(top: 4, isAtNewest: false, model: all)
        #expect(position.arrive(in: mine) == nil)
        // At the newest photos the grid stays at the newest photos.
        position.leave(top: 3, isAtNewest: true, model: all)
        #expect(position.arrive(in: mine) == nil)
    }

    @Test func theClosestPhotoIsFoundAtBothEnds() {
        let items = [media(1, 100), media(2, 200), media(3, 300)]
        func nearest(_ time: Double) -> FileID? {
            LibraryScopePosition.nearest(to: Date(timeIntervalSince1970: time), in: items)
        }
        #expect(nearest(0) == 1)
        #expect(nearest(149) == 1)
        #expect(nearest(151) == 2)
        #expect(nearest(300) == 3)
        #expect(nearest(9000) == 3)
        #expect(LibraryScopePosition.nearest(to: Date(), in: []) == nil)
    }

    @Test func anEmptyMyPhotosSaysWhy() {
        let own = EmptyMyPhotos(folders: [], missing: [])
        let empty = EmptyMyPhotos(folders: ["/Me"], missing: [])
        let gone = EmptyMyPhotos(folders: ["/Me"], missing: ["/Me"])
        let partly = EmptyMyPhotos(folders: ["/Me", "/Us"], missing: ["/Me"])
        #expect(own.title == empty.title)
        #expect(empty.message.contains("/Me"))
        #expect(gone.title != empty.title)
        #expect(gone.message.contains("/Me"))
        #expect(partly.title == empty.title)
        let reading = EmptyMyPhotos(folders: ["/Me"], missing: [], reading: true)
        #expect(reading.title != empty.title)
        #expect(reading.message == empty.message)
    }

    @Test func theMenusOfferTheViewsOnlyWhereTheyDiffer() {
        func commands(_ main: MainActions) -> [CommandPalette.Command] {
            PaletteCommands.items(main: main, grid: nil).compactMap { if case .command(let command) = $0.action { command } else { nil } }
        }
        func main(_ scope: LibraryScope?) -> MainActions {
            var actions = MainActions(
                available: [], go: { _ in }, focusSearch: {}, newAlbum: {}, upload: {}, openPublicLink: {}, syncNow: {})
            actions.scope = scope
            return actions
        }
        let none = commands(main(nil))
        #expect(!none.contains(.showMyPhotos) && !none.contains(.showAllPhotos))
        let mine = commands(main(.mine))
        #expect(mine.contains(.showAllPhotos) && !mine.contains(.showMyPhotos))
        let all = commands(main(.all))
        #expect(all.contains(.showMyPhotos) && !all.contains(.showAllPhotos))
    }
}
