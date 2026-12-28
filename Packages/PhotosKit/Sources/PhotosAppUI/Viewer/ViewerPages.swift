// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosDomain
import PhotosModel
import SwiftUI

/// The viewer's pages with what its body looks up in them: which photo a page shows, where a page is. Made once for a
/// context, in one pass over it; every lookup after that is a dictionary's, not a walk through the library.
struct ViewerPages: Equatable, Sendable {
    /// The pages: the context the viewer was opened with (a stack is one page), without what was deleted or archived.
    let ids: [FileID]
    /// The photo each page shows: itself, or the copy of its stack chosen in the strip.
    let files: [FileID]
    private let indexById: [FileID: Int]

    init(ids: [FileID], stacks: [FileID: [FileID]], removed: Set<FileID> = [], chosen: [FileID: FileID] = [:]) {
        let pages = ViewerStacks.pages(ids, stacks: stacks, removed: removed)
        self.ids = pages
        files =
            stacks.isEmpty
            ? pages : pages.map { ViewerStacks.shown(page: $0, stacks: stacks, chosen: chosen, removed: removed) ?? $0 }
        var index: [FileID: Int] = [:]
        index.reserveCapacity(pages.count)
        for (position, id) in pages.enumerated() where index[id] == nil { index[id] = position }
        indexById = index
    }

    func index(of page: FileID?) -> Int? { page.flatMap { indexById[$0] } }

    /// The page `delta` pages from `page`; nil at either end.
    func page(from page: FileID?, delta: Int) -> FileID? {
        guard let index = index(of: page), ids.indices.contains(index + delta) else { return nil }
        return ids[index + delta]
    }

    /// The photos on the pages next to `page`.
    func neighbours(of page: FileID?) -> [FileID] {
        guard let index = index(of: page) else { return [] }
        return [index - 1, index + 1].filter(files.indices.contains).map { files[$0] }
    }
}

/// Keeps the pages between two runs of the viewer's body: only a photo taken out or another copy chosen changes them.
/// A reference nobody observes; what the pages are made of is state of the viewer, whose change runs its body.
@MainActor final class ViewerPagesCache {
    private var made: (removed: Set<FileID>, chosen: [FileID: FileID], pages: ViewerPages)?
    /// How often pages were made (tests).
    private(set) var builds = 0

    func pages(ids: [FileID], stacks: [FileID: [FileID]], removed: Set<FileID>, chosen: [FileID: FileID]) -> ViewerPages {
        if let made, made.removed == removed, made.chosen == chosen { return made.pages }
        let pages = ViewerPages(ids: ids, stacks: stacks, removed: removed, chosen: chosen)
        made = (removed, chosen, pages)
        builds += 1
        return pages
    }
}

/// Where the page is while it is dragged down to close the viewer and while it lands in its tile (iPhone, iPad). A model
/// and not state of the viewer: it changes with every frame of the drag, and only the views that move with it
/// (`ViewerPosedPage`, `ViewerPosedBackdrop`, the controls) are drawn again then, not the viewer with its pages.
@MainActor @Observable final class ViewerDismissDrag {
    var pose = ViewerDismissPose.rest
}

/// The page in the pose of the drag.
struct ViewerPosedPage: ViewModifier {
    let drag: ViewerDismissDrag
    let page: CGSize

    func body(content: Content) -> some View { content.viewerDismissPose(drag.pose, page: page) }
}

/// The backdrop, fading to the grid behind the further the photo is dragged down.
struct ViewerPosedBackdrop: View {
    let tint: ViewerTint
    let drag: ViewerDismissDrag

    var body: some View { ViewerBackdrop(tint: tint).opacity(1 - Double(drag.pose.progress)) }
}
