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
        // MARK: Moments (SPEC §16.1)

        /// New moment titles: the headers on screen show them at once; their heights stay (one line either way).
        func setMoments(_ moments: MomentHeaders) {
            guard core.headerTexts.setMoments(moments), isViewLoaded else { return }
            pillSection = nil
            updateDatePill(animated: false)
            let kind = UICollectionView.elementKindSectionHeader
            for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: kind) {
                guard let header = collectionView.supplementaryView(forElementKind: kind, at: indexPath) as? SectionHeader else { continue }
                configure(header, section: indexPath.section)
            }
        }

        func configure(_ header: SectionHeader, section index: Int) {
            guard let section = model.sections[safe: index] else { return }
            header.configure(core.headerTexts.text(for: section), metrics: headerMetrics)
            header.openMoment = { [weak self] id in self?.callbacks?.openMoment?(id) }
        }

        // MARK: Updates

        /// What SwiftUI hands the grid.
        struct Input {
            var update: GridFeed.Update
            var zoomStep: Int
            var selection: Set<FileID>
            var isSelecting: Bool
            var showsHeaders: Bool
            var squareTiles: Bool
            var opensAtNewest: Bool
        }

        /// Photos that came, went or moved while the user scrolled (a page of the first sync, an upload) wait until the
        /// grid is at rest: laying them out moves the offset, which stops the scroll under the finger. What the user asked
        /// for (a zoom, a deletion) does not wait.
        private func holds(_ input: Input) -> Bool {
            guard isUserScrolling, view.window != nil, callbacks?.motion?.hasExpectations != true else { return false }
            let plan = core.plan(
                input.update, zoomStep: input.zoomStep, showsHeaders: input.showsHeaders, squareTiles: input.squareTiles)
            return !plan.layoutChanged && (plan.relayouts || plan.sectionChanges != nil)
        }

        func applyHeldUpdate() {
            guard let held = heldInput, !isUserScrolling else { return }
            update(held)
        }

        func update(_ input: Input) {
            loadViewIfNeeded()
            if holds(input) {
                heldInput = input
                applySelection(input, modelChanged: false)
                return
            }
            heldInput = nil
            core.bottomPin.open(atBottom: input.opensAtNewest)
            let update = input.update
            let plan = core.begin(
                update, zoomStep: input.zoomStep, showsHeaders: input.showsHeaders, squareTiles: input.squareTiles)
            let fades = (plan.relayouts || plan.sectionChanges != nil) && callbacks?.motion?.takeFade() == true
            if plan.relayouts {
                let pinched = plan.layoutChanged ? pinchAnchor : nil
                pinchAnchor = nil
                let wasAtBottom = isAtBottom
                let anchor = pinched?.id ?? anchorItem()
                // The tile a peek is over may be somewhere else now.
                peek?.end()
                core.show(update.model, relayout: true)
                yearTicker.reset()
                let relayout: () -> Void = { [self] in
                    if plan.reloads {
                        collectionView.reloadData()
                    } else {
                        collectionView.collectionViewLayout.invalidateLayout()
                    }
                    // A pinch scaled the tiles while the fingers moved: the new layout takes over at full size.
                    collectionView.transform = .identity
                    if let pinched {
                        place(pinched.id, viewY: pinched.y)
                    } else {
                        restore(anchor, wasAtBottom: wasAtBottom)
                    }
                }
                // Zoom, or another view of the library: a short cross-fade between the two layouts.
                crossfade(plan.layoutChanged || fades) { relayout() }
                core.noteLayout(width: gridWidth)
                refreshVisibleTiles()
            } else if let changes = plan.sectionChanges {
                crossfade(fades) { apply(changes, model: update.model) }
            } else if case .content(let ids) = plan.change {
                core.show(update.model, relayout: false)
                refreshVisibleTiles(only: ids)
            }
            applySelection(input, modelChanged: plan.relayouts || plan.sectionChanges != nil)
            if plan.relayouts || plan.sectionChanges != nil { reloadScrubber() }
            followBottom()
        }

        private func crossfade(_ fades: Bool, _ change: () -> Void) {
            guard fades, view.window != nil, !UIAccessibility.isReduceMotionEnabled else { return change() }
            withoutActuallyEscaping(change) { change in
                UIView.transition(
                    with: collectionView, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction], animations: change)
            }
        }

        private func applySelection(_ input: Input, modelChanged: Bool) {
            // While a two-finger drag selects, SwiftUI may not have heard of the selection mode yet: it stays on.
            if input.isSelecting != isSelecting, input.isSelecting || !multiSelectInteraction {
                setSelecting(input.isSelecting)
            }
            syncSelection(input.selection, modelChanged: modelChanged)
        }

        /// Some sections came, went or changed (an upload, a sync page): only those are updated, in one batch, instead
        /// of reloading and laying out every section of the library.
        private func apply(_ changes: GridModel.SectionChanges, model: GridModel) {
            guard view.window != nil else {
                // Not on screen (another tab, a pushed screen): nothing to animate, but the user comes back to it.
                let wasAtBottom = isAtBottom
                let anchor = anchorItem()
                core.show(model, relayout: true)
                collectionView.reloadData()
                restore(anchor, wasAtBottom: wasAtBottom)
                return
            }
            // Tiles the user just deleted or archived leave in an animated batch, and come back the same way on Undo.
            if let motion = callbacks?.motion, motion.hasExpectations,
                let items = GridItemChanges.make(old: core.model, new: model, changes: changes),
                let style = motion.style(gone: items.gone, back: items.back)
            {
                applyAnimated(items, style: style, content: changes.content, model: model)
                return
            }
            let wasAtBottom = isAtBottom
            let anchor = anchorItem()
            // The collection view must know the old sections before the batch (after a reload it may not have asked yet).
            _ = collectionView.numberOfSections
            core.show(model, relayout: true)
            let layout = collectionView.collectionViewLayout as? GridCollectionLayout
            layout?.offsetAfterUpdate = { [weak self] in self?.offsetAfterUpdate(keeping: anchor) }
            UIView.performWithoutAnimation {
                collectionView.performBatchUpdates {
                    collectionView.deleteSections(changes.deleted)
                    collectionView.insertSections(changes.inserted)
                    collectionView.reloadSections(changes.reloaded)
                } completion: { _ in
                    // New photos at the bottom while the grid was held there: stay on them, unless the user has scrolled
                    // away since (`scrollToBottom` only moves a grid that is still held).
                    self.scrollToBottom()
                }
            }
            layout?.offsetAfterUpdate = nil
            restore(anchor, wasAtBottom: wasAtBottom)
            if !changes.content.isEmpty { refreshVisibleTiles(only: changes.content) }
        }

        /// Single tiles leave (and come) with their style while their neighbours flow into the gap, in one spring.
        private func applyAnimated(_ items: GridItemChanges, style: GridLeaveStyle, content: Set<FileID>, model: GridModel) {
            _ = collectionView.numberOfSections
            peek?.end()
            core.show(model, relayout: true)
            let layout = collectionView.collectionViewLayout as? GridCollectionLayout
            layout?.leaveStyle = style
            UIView.animate(springDuration: 0.45, bounce: 0, options: [.allowUserInteraction]) {
                self.collectionView.performBatchUpdates {
                    self.collectionView.deleteSections(items.deletedSections)
                    self.collectionView.insertSections(items.insertedSections)
                    self.collectionView.deleteItems(at: items.deletedItems)
                    self.collectionView.insertItems(at: items.insertedItems)
                } completion: { _ in
                    layout?.leaveStyle = nil
                    self.scrollToBottom()
                }
            }
            // A day that now starts its month says so.
            if !items.headerChanges.isEmpty { reconfigureVisibleHeaders() }
            if !content.isEmpty { refreshVisibleTiles(only: content) }
            pillSection = nil
        }

        private func reconfigureVisibleHeaders() {
            let kind = UICollectionView.elementKindSectionHeader
            for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: kind) {
                guard let header = collectionView.supplementaryView(forElementKind: kind, at: indexPath) as? SectionHeader else { continue }
                configure(header, section: indexPath.section)
            }
        }

        /// A heart springs up over the tiles on screen that were just made favourites.
        func playHeartBursts(_ ids: [FileID]) {
            guard isViewLoaded, view.window != nil else { return }
            if menuShowing {
                pendingBursts += ids
                return
            }
            let wanted = Set(ids)
            for case let cell as PhotoCell in collectionView.visibleCells {
                guard let id = cell.fileId, wanted.contains(id) else { continue }
                cell.playHeartBurst()
            }
        }

        func setSelecting(_ selecting: Bool) {
            isSelecting = selecting
            collectionView.isEditing = selecting
            collectionView.allowsMultipleSelection = selecting
            if selecting { peek?.end() }
        }

        /// Reconfigures the cells on screen: badges, and a preview that fits the current tile size. A cell keeps the
        /// picture it shows until the better one is there.
        func refreshVisibleTiles(only ids: Set<FileID>? = nil) {
            guard isViewLoaded else { return }
            let side = geometry.side
            let scale = previewScale
            for case let cell as PhotoCell in collectionView.visibleCells {
                guard let id = cell.fileId, ids?.contains(id) ?? true else { continue }
                if let item = detail(for: id) {
                    cell.configure(item: item, owner: self, tileSide: side, scale: scale)
                } else if let row = model.row(id: id) {
                    cell.prepare(row: row, owner: self, tileSide: side)
                    requestDetails([id]) { [weak self] in self?.refreshVisibleTiles(only: [id]) }
                }
            }
        }

        func syncSelection(_ selection: Set<FileID>, modelChanged: Bool = false) {
            guard self.selected.needsApply(selection, modelChanged: modelChanged) else { return }
            let selected = currentSelection()
            defer { self.selected.reset(currentSelection()) }
            guard selected != selection else { return }
            for id in selected.subtracting(selection) {
                if let indexPath = indexPath(for: id) { collectionView.deselectItem(at: indexPath, animated: false) }
            }
            var missing = false
            for id in selection.subtracting(selected) {
                if let indexPath = indexPath(for: id) {
                    collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
                } else {
                    missing = true
                }
            }
            if missing {
                // Selected items that are gone (deleted, filtered out): tell SwiftUI, outside of its view update.
                let remaining = currentSelection()
                DispatchQueue.main.async { [weak self] in self?.callbacks?.selectionChanged(remaining) }
            }
        }

        func currentSelection() -> Set<FileID> {
            Set((collectionView.indexPathsForSelectedItems ?? []).compactMap { fileId(at: $0) })
        }

        func fileId(at indexPath: IndexPath) -> FileID? { core.fileId(at: indexPath) }

        func indexPath(for id: FileID) -> IndexPath? { core.indexPath(for: id) }

        /// The Library's years, months or days cover the grid (SPEC §17.5): its tiles, headers and scrubber are out of
        /// VoiceOver's reach meanwhile.
        func setCovered(_ covered: Bool) {
            view.accessibilityElementsHidden = covered
            collectionView?.accessibilityElementsHidden = covered
            // A leaf element has no children for any accessibility client: the SwiftUI host lists the grid's cells
            // even when it is hidden.
            collectionView?.isAccessibilityElement = covered
        }

        /// The tile's frame in this controller's view, when it is on screen (the zoom transition of the viewer).
        func tileFrame(_ id: FileID) -> CGRect? {
            guard isViewLoaded, let indexPath = indexPath(for: id),
                let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame
            else { return nil }
            let visible = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
            guard visible.intersects(frame) else { return nil }
            return view.convert(frame, from: collectionView)
        }

        /// Scrolls the tile on screen if it is not (the viewer was paged far from where it was opened).
        func reveal(_ id: FileID) {
            guard isViewLoaded, let indexPath = indexPath(for: id), let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame
            else { return }
            let visible = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
            guard !visible.contains(frame) else { return }
            collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
            notePlacement()
        }
    }
#endif
