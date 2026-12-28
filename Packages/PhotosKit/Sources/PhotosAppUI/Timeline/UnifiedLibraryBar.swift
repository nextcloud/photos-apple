// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosDomain
import SwiftUI

// The iPhone Library has two bottom bars that take turns (SPEC §17.5): the native tab bar at the newest photos, and a
// floating bar with the zoom levels while the grid is scrolled or shows years, months or days. Exactly one is there at any
// time. One decision says which (`LibraryBottomBar`), and `LibraryBarHandover` lets the one leave before the other comes.

/// Which bottom bar the iPhone's Library shows.
enum LibraryBottomBar: Equatable, Sendable {
    /// The native tab bar.
    case tabs
    /// The floating bar with the zoom levels (`UnifiedLibraryBar`).
    case levels
    /// Neither: photos are being selected, and the selection's actions are where the bars are.
    case selection

    /// The floating bar only where it has something to say: a timeline is at the front with photos to zoom, away from
    /// the newest ones. Everything else is the native tab bar's: an empty library or its first sync, a library shorter
    /// than the screen, an activity in the tab bar's accessory. While selecting there is neither.
    ///
    /// - Parameters:
    ///   - isTimeline: a timeline is at the root of the selected tab.
    ///   - isSelecting: photos are being selected in it.
    ///   - hasLevels: its zoom levels can be used: there are photos.
    ///   - level: the zoom level shown; nil before the timeline has appeared.
    ///   - isNearNewest: the grid is at its newest photos (`GridBottomPin.isNear`).
    ///   - showsActivity: an upload, the backup or an import shows in the tab bar's accessory.
    static func wanted(
        isTimeline: Bool, isSelecting: Bool, hasLevels: Bool, level: LibraryZoomLevel?, isNearNewest: Bool, showsActivity: Bool
    ) -> LibraryBottomBar {
        if isTimeline, isSelecting { return .selection }
        guard isTimeline, hasLevels, let level, !showsActivity else { return .tabs }
        return level == .all && isNearNewest ? .tabs : .levels
    }
}

/// Changes from one bottom bar to the other without both being seen: the native tab bar slides away before the floating
/// bar appears, and the floating bar has faded before the tab bar slides in.
struct LibraryBarHandover: Equatable, Sendable {
    /// The bar on screen, once the other has left.
    private(set) var settled = LibraryBottomBar.tabs

    /// How long the bar that leaves needs.
    static func delay(to bar: LibraryBottomBar) -> Duration {
        bar == .levels ? .milliseconds(260) : .milliseconds(140)
    }

    func hidesTabs(wanted: LibraryBottomBar) -> Bool { wanted != .tabs || settled == .levels }

    func showsLevels(wanted: LibraryBottomBar) -> Bool { wanted == .levels && settled == .levels }

    mutating func settle(on bar: LibraryBottomBar) { settled = bar }
}

#if os(iOS)
    /// The iPhone Library's floating bottom bar while scrolling (SPEC §17.5), as in Apple Photos' Liquid Glass design:
    /// three separate glass elements over the photos. At the leading edge a circle with Collections, in the middle a wide
    /// pill with the zoom levels, at the trailing edge a circle with Search. At the bottom (the newest photos) the native
    /// tab bar shows Library, Collections and Search instead; an upload, the backup or an import brings the native tab bar
    /// and its accessory back while it runs.
    struct UnifiedLibraryBar: View {
        @Bindable var model: LibraryZoomModel
        var gridStep: Int
        /// The tab the leading circle opens: the one the user is not in. Library would do nothing in the Library; in a
        /// timeline of the Collections tab (Favorites) it is the way back to it.
        var otherTab: AppDestination
        var onTab: (AppDestination) -> Void

        /// Grows with the text, like the pill's labels, up to where three elements still fit beside each other.
        @ScaledMetric(relativeTo: .subheadline) private var scaledHeight: CGFloat = 50
        var height: CGFloat { min(max(scaledHeight, 50), 64) }

        var body: some View {
            GlassEffectContainer(spacing: 14) {
                HStack(spacing: 14) {
                    circle(otherTab)
                    zoomPill
                    circle(.search)
                }
            }
            .glassEffectTransition(.matchedGeometry)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            // In landscape as wide as it needs, like the native tab bar, not across the screen.
            .frame(maxWidth: 440)
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 2)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("unified-library-bar")
            .accessibilityAddTraits(.isTabBar)
        }

        /// A tab as a circle with its symbol. `.primary` on the system's glass is readable over dark and bright photos.
        func circle(_ tab: AppDestination) -> some View {
            Button {
                onTab(tab)
            } label: {
                Image(systemName: tab.systemImage)
                    .font(.system(size: height * 0.42, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: height, height: height)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .barGlass(in: .circle)
            .accessibilityIdentifier("app-tab-\(tab.rawValue)")
            .accessibilityLabel(Text(String(localized: tab.title)))
            .accessibilityShowsLargeContentViewer {
                Label(String(localized: tab.title), systemImage: tab.systemImage)
            }
        }

        /// The zoom levels in a pill as wide as the space between the circles.
        var zoomPill: some View {
            LibraryZoomSegments(
                model: model, gridStep: gridStep, tight: true, bar: true, barHeight: height - 8,
                levels: LibraryZoomSegments.barLevels(showing: model.level)
            )
            .padding(4)
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .barGlass(in: .capsule)
        }
    }

    /// Liquid Glass for the floating bar's three elements (`glassEffect` with the interactive effect and the highlights
    /// and shadows of the system's glass); a solid surface with a hairline edge with Reduce Transparency or Increase
    /// Contrast, as the system does it.
    private struct BarGlass<S: InsettableShape>: ViewModifier {
        let shape: S
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
        @Environment(\.colorSchemeContrast) private var contrast

        func body(content: Content) -> some View {
            if reduceTransparency || contrast == .increased {
                content
                    .background(.background, in: shape)
                    .overlay { shape.strokeBorder(.separator, lineWidth: contrast == .increased ? 1 : 0.5) }
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            } else {
                // The system's glass with its refraction, edge highlight and shadow, so the bar matches the native tab bar,
                // and a breath of the page's colour in it: the small circles took on a dark photo behind them so much that
                // the symbol was hard to see.
                content.glassEffect(.regular.tint(Color(uiColor: .systemBackground).opacity(0.5)).interactive(), in: shape)
            }
        }
    }

    private extension View {
        func barGlass<S: InsettableShape>(in shape: S) -> some View {
            modifier(BarGlass(shape: shape))
        }
    }
#endif
