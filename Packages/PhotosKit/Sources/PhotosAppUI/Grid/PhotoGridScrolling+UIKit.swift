// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

#if canImport(UIKit)
    import PhotosCore
    import PhotosDomain
    import PhotosMedia
    import PhotosModel
    import PhotosStore
    import SwiftUI
    import UIKit

    extension PhotoGridController {
        // MARK: Scroll position

        var topInset: CGFloat { collectionView.adjustedContentInset.top }

        /// How the grid is laid out now, for `GridBottomPin`.
        private var bottomLayout: GridBottomPin.Layout {
            let insets = collectionView.adjustedContentInset
            return GridBottomPin.Layout(
                contentHeight: Double(collectionView.collectionViewLayout.collectionViewContentSize.height), topInset: Double(insets.top),
                bottomInset: Double(insets.bottom), viewportHeight: Double(collectionView.bounds.height))
        }

        /// The document offset at the very bottom: the newest photos.
        private var bottomOffset: CGFloat { CGFloat(bottomLayout.bottomOffset) }

        /// Held at the bottom (the newest photos); never in a grid that opens at its top (`GridBottomPin`).
        var isAtBottom: Bool { core.bottomPin.isPinned }

        /// A finger, its momentum, the date scrubber or an animated scroll moves the grid: nothing else may meanwhile.
        var isUserScrolling: Bool {
            guard isViewLoaded else { return false }
            return collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating || scrubber.isScrubbing
                || core.bottomPin.isHeadingToBottom
        }

        /// After a movement or a new layout: a grid held at its newest photos follows its bottom, and the bottom bar hears
        /// when the grid reaches or leaves them (its two forms, SPEC §17.5).
        func followBottom() {
            // Between two widths UIKit moves the grid as it likes; `viewDidLayoutSubviews` puts it where it belongs.
            guard isViewLoaded, adjustingOffset == 0, core.resizeAnchor == nil, !core.resizePinsBottom, model.hasTiles else { return }
            if core.bottomPin.update(offset: Double(collectionView.contentOffset.y), layout: bottomLayout, byUser: isUserScrolling) {
                setOffset(y: bottomOffset)
            }
            reportNearBottom()
        }

        func reportNearBottom() {
            let near = core.bottomPin.isNear
            if near != reportedNearBottom {
                reportedNearBottom = near
                callbacks?.tileLocator?.atBottomChanged(near)
            }
            let atNewest = core.bottomPin.isPinned
            if atNewest != reportedAtNewest {
                reportedAtNewest = atNewest
                callbacks?.tileLocator?.atNewestChanged(atNewest)
            }
        }

        /// Moves the grid without this counting as a movement of the user's.
        func setOffset(y: CGFloat) {
            adjustingOffset += 1
            collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: y), animated: false)
            adjustingOffset -= 1
            _ = core.bottomPin.update(offset: Double(collectionView.contentOffset.y), layout: bottomLayout)
        }

        /// The grid was put somewhere on purpose: where that is decides what the bottom bar shows.
        func notePlacement() {
            guard isViewLoaded else { return }
            core.bottomPin.placed(offset: Double(collectionView.contentOffset.y), layout: bottomLayout)
            reportNearBottom()
        }

        /// Puts a grid that is held at the bottom there again, after a change to its photos or its size.
        func scrollToBottom() {
            guard isViewLoaded, isAtBottom, !core.bottomPin.isHeadingToBottom else { return }
            adjustingOffset += 1
            collectionView.layoutIfNeeded()
            adjustingOffset -= 1
            setOffset(y: bottomOffset)
        }

        /// To the newest photos, wherever the grid is (a tap on Library or All when already there, Go ▸ Newest Photos).
        func scrollToNewest(animated: Bool) {
            guard isViewLoaded, model.hasTiles else { return }
            collectionView.layoutIfNeeded()
            let target = bottomOffset
            let distance = target - collectionView.contentOffset.y
            core.bottomPin.headToBottom()
            guard animated, distance > 1, view.window != nil, !UIAccessibility.isReduceMotionEnabled else {
                setOffset(y: target)
                notePlacement()
                return
            }
            // From far away only the last stretch is animated: the photos in between would all be asked for.
            let stretch = 1.5 * collectionView.bounds.height
            if distance > stretch { setOffset(y: target - stretch) }
            reportNearBottom()
            collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: target), animated: true)
            // Not every end of an animation is reported (the grid may leave the screen meanwhile).
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.endHeading(arrived: true)
                self?.applyHeldUpdate()
            }
        }

        // MARK: While the grid scrolls

        /// The scroll to the newest photos arrived, or a finger stopped it.
        private func endHeading(arrived: Bool) {
            guard core.bottomPin.isHeadingToBottom else { return }
            core.bottomPin.endHeading()
            // The bar may have come or gone on the way: the bottom is somewhere else than where the animation aimed.
            if arrived { scrollToBottom() }
            notePlacement()
        }

        /// What came in while the user scrolled is shown once the grid is at rest.
        private func scrollingEnded() {
            // UIKit still says "tracking" in the delegate call itself.
            DispatchQueue.main.async { [weak self] in self?.applyHeldUpdate() }
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { endHeading(arrived: false) }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { scrollingEnded() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scrollingEnded() }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            endHeading(arrived: true)
            scrollingEnded()
        }

        private func anchorCandidates(top: CGFloat) -> [GridAnchor.Candidate] {
            let strip = CGRect(x: 0, y: top, width: collectionView.bounds.width, height: CGFloat(geometry.side) + 100)
            return (collectionView.collectionViewLayout.layoutAttributesForElements(in: strip) ?? []).compactMap { attributes in
                guard attributes.representedElementCategory == .cell else { return nil }
                let indexPath = attributes.indexPath
                return GridAnchor.Candidate(section: indexPath.section, item: indexPath.item, maxY: Double(attributes.frame.maxY))
            }
        }

        /// The first item below the pinned header, unless the grid is at the bottom (then it stays there).
        /// Taken from the layout, not from the cells on screen, which lag behind right after a relayout.
        func anchorItem() -> FileID? {
            guard isViewLoaded else { return nil }
            let top = collectionView.contentOffset.y + topInset
            return core.anchorItem(isAtBottom: isAtBottom, top: Double(top)) { [self] in anchorCandidates(top: top) }
        }

        /// The first tile below the pinned header at the top of the screen, also at the bottom (Handoff, zooming out).
        func topVisibleItem() -> FileID? {
            guard isViewLoaded else { return nil }
            let top = collectionView.contentOffset.y + topInset
            return core.firstVisibleItem(top: Double(top)) { [self] in anchorCandidates(top: top) }
        }

        func restore(_ anchor: FileID?) {
            core.restore(anchor, isWanted: { [weak self] in self?.isUserScrolling == false }) { [weak self] anchor in
                self?.restoreNow(anchor)
            }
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
            adjustingOffset += 1
            collectionView.layoutIfNeeded()
            adjustingOffset -= 1
            if let offset = offset(keeping: anchor) { setOffset(y: offset) }
        }

        /// The offset that has `anchor` at the top of the visible area, in the layout as it is now.
        private func offset(keeping anchor: FileID) -> CGFloat? {
            guard let indexPath = indexPath(for: anchor),
                let frame = collectionView.collectionViewLayout.layoutAttributesForItem(at: indexPath)?.frame
            else { return nil }
            let layout = bottomLayout
            return CGFloat(
                GridAnchor.offset(
                    documentY: Double(frame.minY) - headerHeight(section: indexPath.section), topInset: layout.topInset,
                    contentHeight: layout.contentHeight, bottomInset: layout.bottomInset, viewportHeight: layout.viewportHeight))
        }

        /// Where a batch update leaves the grid, asked by the layout while the collection view applies it: at the bottom it
        /// is held at, or with `anchor` where it is. Set afterwards instead, the photos on screen jumped for a frame each
        /// time the first sync put a page of older photos above them.
        func offsetAfterUpdate(keeping anchor: FileID?) -> CGFloat? {
            if isAtBottom { return bottomOffset }
            return anchor.flatMap(offset(keeping:))
        }

        // MARK: Date scrubber

        /// The scrubber runs along the part of the grid that is not under the bars, inside the safe area.
        func layoutScrubber() {
            guard isViewLoaded else { return }
            let insets = collectionView.adjustedContentInset
            let width = min(GridScrubberView.width, view.bounds.width)
            let frame = CGRect(
                x: view.bounds.maxX - view.safeAreaInsets.right - width, y: insets.top, width: width,
                height: max(view.bounds.height - insets.top - insets.bottom, 0))
            let resized = frame.size != scrubber.frame.size
            scrubber.frame = frame
            if resized { reloadScrubber() }
        }

        /// Height of the part of the grid between the bars.
        private var visibleHeight: Double {
            let insets = collectionView.adjustedContentInset
            return Double(collectionView.bounds.height - insets.top - insets.bottom)
        }

        /// How far the grid scrolls, as document offsets of its top edge.
        private var scrollRange: Double { max((sectionOffsets.last ?? 0) - visibleHeight, 0) }

        func reloadScrubber() {
            guard isViewLoaded else { return }
            defer {
                pillSection = nil
                updateDatePill(animated: false)
            }
            let visibleHeight = visibleHeight
            guard headersShown, visibleHeight > 0 else {
                setScrubberShown(false)
                return
            }
            let sections = model.sections
            // Placeholder tiles (the first sync's skeleton) count: the scrubber covers the whole library.
            sectionOffsets = geometry.sectionOffsets(
                itemCounts: sections.map(\.tileCount), headerHeights: sections.map { headerMetrics.height(for: $0) })
            let range = scrollRange
            // Not worth it for a library that fits on two screens.
            guard range > visibleHeight else {
                setScrubberShown(false)
                return
            }
            setScrubberShown(true)
            scrubber.ticks = model.yearStarts.map { entry in
                GridScrubberView.Tick(fraction: min(sectionOffsets[entry.section] / range, 1), label: String(entry.year))
            }
            updateScrubberPosition(userInitiated: false)
        }

        /// One indicator at the edge: the scrubber's handle where it is shown, else the scroll view's own.
        private func setScrubberShown(_ shown: Bool) {
            scrubber.isHidden = !shown
            collectionView.showsVerticalScrollIndicator = !shown
        }

        private func section(atFraction fraction: Double) -> GridSection? {
            // The section under the pinned header, i.e. the one whose items are at the top.
            guard let index = GridGeometry.section(at: fraction * scrollRange + 1, in: sectionOffsets) else { return nil }
            return model.sections[safe: index]
        }

        func scrubberLabel(at fraction: Double) -> String {
            section(atFraction: fraction).map(GridHeaderTexts.scrubberLabel) ?? ""
        }

        private var scrollFraction: Double {
            let range = scrollRange
            return range > 0 ? min(max(Double(collectionView.contentOffset.y + topInset) / range, 0), 1) : 0
        }

        func scroll(toFraction fraction: Double) {
            scroll(toDocumentY: fraction * scrollRange)
        }

        private func scroll(toDocumentY y: Double) {
            let offset = GridAnchor.offset(
                documentY: y, topInset: Double(topInset), contentHeight: sectionOffsets.last ?? 0,
                bottomInset: Double(collectionView.adjustedContentInset.bottom), viewportHeight: Double(collectionView.bounds.height))
            collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: CGFloat(offset)), animated: false)
        }

        /// Jumps to the start of the next older (+1) or newer (−1) year. Years are listed oldest first (top to bottom).
        func scrollToYear(delta: Int) {
            let years = model.yearStarts
            guard let first = years.first, let last = years.last, let current = section(atFraction: scrollFraction)?.year,
                let index = years.firstIndex(where: { $0.year == current })
            else { return }
            // Newest first (a smart album sorted that way), older years are further down.
            let step = first.year <= last.year ? -delta : delta
            let target = years[max(0, min(years.count - 1, index + step))]
            guard target.section < sectionOffsets.count else { return }
            scroll(toDocumentY: sectionOffsets[target.section])
            updateScrubberPosition(userInitiated: false)
            UIAccessibility.post(notification: .pageScrolled, argument: scrubberLabel(at: scrollFraction))
        }

        private func updateScrubberPosition(userInitiated: Bool) {
            guard !scrubber.isHidden else { return }
            let fraction = scrollFraction
            scrubber.scrolled(to: fraction, label: scrubberLabel(at: fraction), userInitiated: userInitiated)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            #if os(iOS)
                heroHost.layout(collectionView)
            #endif
            // Only the user's scrolling shows the scrubber, not a jump to a photo or a relayout.
            updateScrubberPosition(userInitiated: scrollView.isTracking || scrollView.isDecelerating)
            updateDatePill(animated: true)
            // A peek belongs to the tile under the pointer; the grid moved away under it.
            if peek?.isPeeking == true, scrollView.isTracking || scrollView.isDecelerating { peek?.end() }
        }

        func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
            followBottom()
            layoutScrubber()
            reloadScrubber()
            layoutDatePill()
        }

        // MARK: Date pill (SPEC §17.2)

        /// The pill sits under the bars at the leading edge, clear of the date scrubber.
        func layoutDatePill() {
            guard isViewLoaded else { return }
            let inset: CGFloat = 16
            // Clear of the scrubber's handle at the trailing edge (its view is wider: it holds the date bubble too).
            let maxWidth = max(view.bounds.width - view.safeAreaInsets.left - view.safeAreaInsets.right - 2 * inset - 56, 80)
            let size = datePill.fittingSize(maxWidth: maxWidth)
            let rightToLeft = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
            let x = rightToLeft ? view.bounds.maxX - view.safeAreaInsets.right - inset - size.width : view.safeAreaInsets.left + inset
            let frame = CGRect(x: x, y: barInset + 8, width: size.width, height: size.height)
            guard frame != datePill.frame else { return }
            // Bounds and centre, not the frame: the pill may be scaled while it fades in.
            datePill.bounds = CGRect(origin: .zero, size: frame.size)
            datePill.center = CGPoint(x: frame.midX, y: frame.midY)
        }

        /// The bars' part of the top inset: a hero header (SPEC §17.4) adds its height to the content inset, but the pill
        /// stays under the bars and names what is just below them.
        private var barInset: CGFloat { collectionView.adjustedContentInset.top - collectionView.contentInset.top }

        /// The section under the pill names it; the text changes only when the month or the moment does. Cheap per frame:
        /// a binary search over the section offsets, text only when the section changes.
        func updateDatePill(animated: Bool) {
            guard isViewLoaded, headersShown, sectionOffsets.count > 1 else {
                pillSection = nil
                datePill.show(nil, handover: .none)
                datePill.setShown(false, animated: animated)
                return
            }
            let top = Double(collectionView.contentOffset.y + barInset)
            let probe = top + 8 + Double(datePill.bounds.height)
            if let index = GridGeometry.section(at: max(probe, 0), in: sectionOffsets), index != pillSection {
                let handover = GridDatePill.handover(from: pillSection, to: index)
                pillSection = index
                let pill = GridDatePill.make(sections: model.sections, index: index, moments: core.headerTexts.moments)
                if datePill.show(pill, handover: handover) { layoutDatePill() }
            }
            datePill.setShown(top > GridDatePill.revealOffset && datePill.pill != nil, animated: animated)
        }

        // MARK: Year ticks (SPEC §15.5)

        func contentOffsetChanged() {
            followBottom()
            #if os(iOS)
                // While the date scrubber is dragged it ticks per year itself.
                guard headersShown, core.pendingAnchor == nil, view.window != nil, !scrubber.isScrubbing else { return }
                let top = collectionView.contentOffset.y + topInset
                let probe = CGPoint(x: min(8, collectionView.bounds.width / 2), y: top + CGFloat(headerMetrics.titleHeight) + 24)
                let year = collectionView.indexPathForItem(at: probe).flatMap { model.sections[safe: $0.section]?.year }
                let now = ProcessInfo.processInfo.systemUptime
                let tick = yearTicker.update(
                    year: year, offset: Double(collectionView.contentOffset.y), time: now,
                    isUserScrolling: collectionView.isTracking || collectionView.isDecelerating,
                    isScrubbing: false)
                guard tick else { return }
                if tickFeedback == nil { tickFeedback = UISelectionFeedbackGenerator(view: view) }
                tickFeedback?.selectionChanged()
            #endif
        }
    }
#endif
