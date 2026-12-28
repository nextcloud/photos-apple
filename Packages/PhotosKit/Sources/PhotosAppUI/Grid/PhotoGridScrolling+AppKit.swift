// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

#if os(macOS)
    import AppKit
    import PhotosCore
    import PhotosDomain
    import UniformTypeIdentifiers
    import PhotosMedia
    import PhotosModel
    import PhotosStore
    import SwiftUI

    extension PhotoGridScrollView {
        // MARK: Scroll position

        var topInset: CGFloat { contentInsets.top }

        /// The document offset at the very bottom (the newest photos), within what can be scrolled. Content shorter
        /// than the clip view has no bottom of its own: it sits at the top, which is the bottom too.
        var bottomOffset: CGFloat {
            let layoutHeight = collectionView.collectionViewLayout?.collectionViewContentSize.height ?? 0
            let contentHeight = layoutHeight > 0 ? layoutHeight : collectionView.frame.height
            let offset = GridAnchor.offset(
                documentY: Double(contentHeight), topInset: Double(topInset), contentHeight: Double(contentHeight),
                viewportHeight: Double(contentView.bounds.height))
            return CGFloat(offset)
        }

        /// Scrolled all the way to the bottom (the newest photos), within a point. A grid that opens at its top has no
        /// bottom to stay at: an album that grows keeps its place.
        var isAtBottom: Bool {
            opensAtNewest && abs(contentView.bounds.minY - bottomOffset) <= 1
        }

        /// Scrolls to the bottom: the newest photos, where the grid opens (as Apple Photos) and stays while new ones
        /// arrive.
        func scrollToBottom() {
            if model.hasTiles { placed = true }
            let height = max(collectionView.frame.height, collectionView.collectionViewLayout?.collectionViewContentSize.height ?? 0)
            if collectionView.frame.height < height {
                collectionView.setFrameSize(NSSize(width: collectionView.frame.width, height: height))
            }
            scroll(toDocumentY: height)
        }

        /// To the newest photos, wherever the grid is (Go ▸ Newest Photos, All Photos when already there).
        func scrollToNewest(animated: Bool) {
            guard model.hasTiles else { return }
            collectionView.layoutSubtreeIfNeeded()
            let target = bottomOffset
            let stretch = 1.5 * contentView.bounds.height
            guard animated, target - contentView.bounds.minY > 1, window != nil,
                !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            else {
                scrollToBottom()
                return
            }
            // From far away only the last stretch is animated: the photos in between would all be asked for.
            if target - contentView.bounds.minY > stretch { scroll(toDocumentY: target - stretch + topInset) }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                contentView.animator().setBoundsOrigin(NSPoint(x: contentView.bounds.minX, y: target))
            }
            reflectScrolledClipView(contentView)
        }

        /// Opens the grid at the bottom, once: the newest photos are at the bottom of the library. A grid that opens at its
        /// top (an album, Similar Photos) stays there.
        func placeAtBottomIfNeeded() {
            guard opensAtNewest, !placed, model.hasTiles, contentView.bounds.height > 0 else { return }
            placed = true
            collectionView.layoutSubtreeIfNeeded()
            scrollToBottom()
        }

        private func anchorCandidates(top: CGFloat) -> [GridAnchor.Candidate] {
            guard let layout = collectionView.collectionViewLayout else { return [] }
            let strip = NSRect(x: 0, y: top, width: collectionView.bounds.width, height: CGFloat(geometry.side) + 80)
            return layout.layoutAttributesForElements(in: strip).compactMap { attributes in
                guard attributes.representedElementCategory == .item, let indexPath = attributes.indexPath else { return nil }
                return GridAnchor.Candidate(section: indexPath.section, item: indexPath.item, maxY: Double(attributes.frame.maxY))
            }
        }

        /// The first item below the pinned header, unless the grid is at the bottom (then it stays there).
        /// Taken from the layout, not from the views on screen, which lag behind right after a relayout.
        func anchorItem() -> FileID? {
            let top = contentView.bounds.minY + topInset
            return core.anchorItem(isAtBottom: isAtBottom, top: Double(top)) { [self] in anchorCandidates(top: top) }
        }

        /// The first tile below the pinned header at the top of the visible area, also at the bottom (Handoff, zooming
        /// out of the densest step).
        func topVisibleItem() -> FileID? {
            let top = contentView.bounds.minY + topInset
            return core.firstVisibleItem(top: Double(top)) { [self] in anchorCandidates(top: top) }
        }

        func restore(_ anchor: FileID?) {
            core.restore(anchor) { [weak self] anchor in self?.restoreNow(anchor) }
        }

        /// Puts the grid back after a relayout: at `anchor`, or at the bottom if it was pinned there.
        func restore(_ anchor: FileID?, wasAtBottom: Bool) {
            if let anchor {
                restore(anchor)
            } else if wasAtBottom {
                scrollToBottom()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isAtBottom else { return }
                    self.scrollToBottom()
                }
            }
        }

        private func restoreNow(_ anchor: FileID) {
            guard let indexPath = core.indexPath(for: anchor) else { return }
            collectionView.needsLayout = true
            collectionView.layoutSubtreeIfNeeded()
            // Scrolling is limited by the document's frame, which can still be the one of the old layout.
            if let height = collectionView.collectionViewLayout?.collectionViewContentSize.height, collectionView.frame.height < height {
                collectionView.setFrameSize(NSSize(width: collectionView.frame.width, height: height))
            }
            guard let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame else { return }
            scroll(toDocumentY: frame.minY - CGFloat(headerHeight(section: indexPath.section)))
        }

        /// The tile's frame in this view, top-left origin as SwiftUI measures it; nil when it is not on screen.
        func tileFrame(_ id: FileID) -> CGRect? {
            guard let indexPath = core.indexPath(for: id), let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame,
                contentView.documentVisibleRect.intersects(frame)
            else { return nil }
            let local = convert(frame, from: collectionView)
            return isFlipped ? local : CGRect(x: local.minX, y: bounds.height - local.maxY, width: local.width, height: local.height)
        }

        /// Scrolls so that the tile's top is at `fraction` of the visible height (a zoom from the days).
        func place(_ id: FileID, fraction: Double) {
            place(id, offset: topInset + CGFloat(fraction) * max(contentView.bounds.height - topInset, 0))
        }

        /// Scrolls so that the tile's middle is `offset` below the top of the clip view, now and after the layout pass.
        func place(_ id: FileID, offset: CGFloat) {
            core.restore(id) { [weak self] id in
                guard let self, let indexPath = self.core.indexPath(for: id) else { return }
                self.collectionView.needsLayout = true
                self.collectionView.layoutSubtreeIfNeeded()
                if let height = self.collectionView.collectionViewLayout?.collectionViewContentSize.height,
                    self.collectionView.frame.height < height
                {
                    self.collectionView.setFrameSize(NSSize(width: self.collectionView.frame.width, height: height))
                }
                guard let frame = self.collectionView.layoutAttributesForItem(at: indexPath)?.frame else { return }
                self.scroll(toDocumentY: frame.midY - offset + self.topInset)
            }
        }

        /// Scrolls the tile into the middle of the visible area if it is not wholly visible.
        func reveal(_ id: FileID) {
            guard let indexPath = core.indexPath(for: id) else { return }
            collectionView.layoutSubtreeIfNeeded()
            if let height = collectionView.collectionViewLayout?.collectionViewContentSize.height, collectionView.frame.height < height {
                collectionView.setFrameSize(NSSize(width: collectionView.frame.width, height: height))
            }
            guard let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame else { return }
            var visible: NSRect = contentView.bounds
            visible.origin.y += topInset
            visible.size.height -= topInset
            guard !visible.contains(frame) else { return }
            scroll(toDocumentY: frame.midY - visible.height / 2)
        }

        /// Scrolls so that the document offset `y` is at the top of the visible area (below the toolbar).
        private func scroll(toDocumentY y: CGFloat) {
            let offset = GridAnchor.offset(
                documentY: Double(y), topInset: Double(topInset), contentHeight: Double(collectionView.frame.height),
                viewportHeight: Double(contentView.bounds.height))
            contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: CGFloat(offset)))
            reflectScrolledClipView(contentView)
        }

        private var scrollRange: Double {
            Double(collectionView.frame.height - contentView.bounds.height + topInset)
        }

        func reloadScrubber() {
            let visibleHeight = Double(contentView.bounds.height - topInset)
            guard headersShown, visibleHeight > 0 else {
                scrubber.isHidden = true
                return
            }
            let sections = model.sections
            // Placeholder tiles (the first sync's skeleton) count: the scrubber covers the whole library.
            sectionOffsets = geometry.sectionOffsets(
                itemCounts: sections.map(\.tileCount), headerHeights: sections.map { headerMetrics.height(for: $0) })
            let total = sectionOffsets.last ?? 0
            let range = total - visibleHeight
            // Not worth it for a library that fits on two screens.
            guard range > visibleHeight else {
                scrubber.isHidden = true
                return
            }
            scrubber.isHidden = false
            scrubber.ticks = model.yearStarts.map { entry in
                GridScrubberView.Tick(fraction: min(sectionOffsets[entry.section] / range, 1), label: String(entry.year))
            }
        }

        private func section(atFraction fraction: Double) -> GridSection? {
            guard let total = sectionOffsets.last else { return nil }
            let range = max(total - Double(contentView.bounds.height - topInset), 0)
            // The section under the pinned header, i.e. the one whose items are at the top.
            guard let index = GridGeometry.section(at: fraction * range + 1, in: sectionOffsets) else { return nil }
            return model.sections[safe: index]
        }

        func scrubberLabel(at fraction: Double) -> String {
            section(atFraction: fraction).map(GridHeaderTexts.scrubberLabel) ?? ""
        }

        private var scrollFraction: Double {
            let range = scrollRange
            return range > 0 ? min(max(Double(contentView.bounds.minY + topInset) / range, 0), 1) : 0
        }

        func scroll(toFraction fraction: Double) {
            scroll(toDocumentY: CGFloat(fraction * scrollRange))
        }

        /// Jumps to the start of the next older (+1) or newer (−1) year. The library lists its years oldest first (top to
        /// bottom), an album set to Newest first the other way round.
        func scrollToYear(delta: Int) {
            let years = model.yearStarts
            guard let first = years.first, let last = years.last, let current = section(atFraction: scrollFraction)?.year,
                let index = years.firstIndex(where: { $0.year == current })
            else { return }
            let step = first.year <= last.year ? -delta : delta
            let target = years[max(0, min(years.count - 1, index + step))]
            guard target.section < sectionOffsets.count else { return }
            scroll(toDocumentY: CGFloat(sectionOffsets[target.section]))
        }

        @objc func didScroll(_ notification: Notification) {
            // A peek belongs to the tile under the pointer; the grid moved away under it.
            if peek?.isPeeking == true { peek?.end() }
            hoverLift?.drop()
            guard !scrubber.isHidden else { return }
            let fraction = scrollFraction
            scrubber.scrolled(to: fraction, label: scrubberLabel(at: fraction))
        }
    }
#endif
