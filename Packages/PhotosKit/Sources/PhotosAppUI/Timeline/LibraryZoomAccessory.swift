// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosDomain
import SwiftUI

// The iPhone Library's zoom levels in the native tab bar accessory (SPEC §17.5, issue #46): as in Apple Photos, the
// native tab bar (Library · Collections · Search) stays at the bottom in the system's Liquid Glass. Scrolling away from
// the newest photos minimizes it, and the tab bar's accessory shows the zoom picker inline between the open tab and
// Search. It has only Years · Months · All (no Days: the days come from a pinch or a month card, with All lit). Its glass
// is the one pill; the chosen level sits on a sliding capsule of the system's Liquid Glass inside it.

/// When the iPhone Library shows the zoom picker in the tab bar's bottom accessory.
enum LibraryZoomAccessory {
    /// A timeline of the Library has the zoom picker in the tab bar's accessory: away from its newest photos or on
    /// Years, Months and Days, with photos in the grid and nothing selected. While the grid is pinned at its newest
    /// photos, before the first photos and during their first sync the native tab bar stands alone. The picker stays
    /// while the grid is only near the newest photos, so that the tab bar never stands minimized without it. While
    /// photos are being selected or an upload, the backup or an import shows in the accessory, the picker has no place
    /// there.
    ///
    /// - Parameters:
    ///   - isTimeline: a timeline is at the root of the selected tab.
    ///   - isSelecting: photos are being selected in it.
    ///   - hasTiles: the timeline's grid has photos.
    ///   - level: the zoom level shown; nil before the timeline has appeared (no picker yet).
    ///   - isAtNewest: the grid is pinned at its bottom, the newest photos (`GridBottomPin.isPinned`).
    ///   - showsActivity: an upload, the backup or an import shows in the tab bar's accessory.
    static func shows(
        isTimeline: Bool, isSelecting: Bool, hasTiles: Bool, level: LibraryZoomLevel?, isAtNewest: Bool,
        showsActivity: Bool
    ) -> Bool {
        guard isTimeline, !isSelecting, hasTiles, !showsActivity, let level else { return false }
        return level != .all || !isAtNewest
    }
}

#if os(iOS)
    /// What the accessory shows for the Library's zoom picker: the zoom model, the grid step its chosen level grows from
    /// and shrinks to, and what a tap on the chosen All does: back to the newest photos, with the tab bar expanded.
    struct ZoomAccessoryContent {
        let model: LibraryZoomModel
        let gridStep: Int
        let onReturnToNewest: () -> Void
    }

    /// The Library's zoom picker in the tab bar's bottom accessory (SPEC §17.5, issue #46). The accessory's own Liquid
    /// Glass is the one pill: the levels sit on it without a track of their own, the chosen one on a sliding capsule of
    /// the system's Liquid Glass (`glassEffect`), as in Apple Photos. It always has only Years · Months · All, as in
    /// Apple Photos; while the days are shown (a pinch or a month card leads there) All is lit. A tap on the chosen All
    /// while All is shown goes back to the newest photos, as a tap on All or Library did before.
    struct LibraryZoomAccessoryView: View {
        @Bindable var model: LibraryZoomModel
        let gridStep: Int
        let onReturnToNewest: () -> Void

        var body: some View {
            ZoomLevelSegments(chosen: model.level.pickerSegment, choose: choose)
        }

        private func choose(_ level: LibraryZoomLevel) {
            guard level != model.level else {
                if level == .all { onReturnToNewest() }
                return
            }
            model.select(level, currentStep: gridStep)
        }
    }

    /// The levels as equal segments on the accessory's glass: the chosen one on a sliding capsule of the system's Liquid
    /// Glass, the others plain labels. No track of its own, so the accessory's glass stays the one pill.
    private struct ZoomLevelSegments: View {
        let chosen: LibraryZoomLevel
        let choose: (LibraryZoomLevel) -> Void

        @Namespace private var thumb
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            HStack(spacing: 0) {
                ForEach(LibraryZoomLevel.pickerSegments, id: \.self) { level in
                    let selected = level == chosen
                    Button {
                        choose(level)
                    } label: {
                        Text(LibraryZoomPicker.title(level))
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // The labels stop growing at some size, as a tab bar's do, so that they never clip in the fixed-height
                    // segments; a long press shows them large.
                    .accessibilityShowsLargeContentViewer { Text(LibraryZoomPicker.title(level)) }
                    .background {
                        if selected {
                            Color.clear
                                .glassEffect(.regular.interactive(), in: Capsule())
                                .padding(.horizontal, 4)
                                .padding(.vertical, 3)
                                .matchedGeometryEffect(id: "thumb", in: thumb)
                        }
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .frame(maxWidth: .infinity)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: chosen)
        }
    }
#endif
