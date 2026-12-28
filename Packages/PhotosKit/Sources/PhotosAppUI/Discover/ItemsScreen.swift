// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosCore
import PhotosDomain
import PhotosModel
import PhotosStore
import SwiftUI

/// A grid of items from any source (place, person, tag, folder, memory, search result).
struct ItemsScreen<Accessory: View>: View {
    let title: String
    var sectioned = true
    var emptyMessage = ""
    /// `.newestFirst`: in time, whatever order `load` returns. `.asGiven`: in the order `load` returns (a smart album has
    /// one of its own); the grid opens at its top then.
    var order = GridOrder.newestFirst
    var extraActions: ([MediaItem]) -> [GridMenuAction] = { _ in [] }
    /// Loads the items; items not in the index are stored as collection media so the viewer can show them.
    /// A cover with the title above the photos (a memory, a person; SPEC §17.4).
    var hero: GridHero? = nil
    let load: @MainActor (AccountServices) async throws -> [MediaItem]
    @ViewBuilder var accessory: () -> Accessory

    @Environment(SessionModel.self) private var session
    @State private var feed = GridFeed()
    @State private var error: String?
    @AppStorage("gridColumns") private var columns = GridColumns.default

    var body: some View {
        MediaGridScreen(
            feed: feed, title: title, showsHeaders: sectioned,
            emptyTitle: error
                ?? (feed.loaded ? String(localized: "Nothing here", bundle: .module) : String(localized: "Loading…", bundle: .module)),
            emptyMessage: emptyMessage, columns: $columns, extraActions: extraActions,
            // Something that could not be loaded can be tried again; an empty list can be refreshed (SPEC §6.3).
            emptyAction: feed.loaded
                ? GridEmptyAction(
                    title: error == nil ? String(localized: "Refresh", bundle: .module) : String(localized: "Try again", bundle: .module)
                ) { Task { await reload() } } : nil,
            hero: hero,
            accessory: accessory
        )
        .task { await reload() }
        .refreshable { await reload() }
    }

    func reload() async {
        guard let services = session.services else { return }
        do {
            let items = try await load(services).filter { !$0.isLivePhotoVideo }
            error = nil
            feed.apply(await ItemsPreparation.prepare(items, order: order, library: services.library), flat: !sectioned, order: order)
        } catch {
            self.error = error.localizedDescription
            feed.apply([], flat: true)
        }
    }
}

enum ItemsPreparation {
    /// Stores the items for the viewer and turns them into grid rows, in `order`. Off the main thread: a memory or a map
    /// area can have tens of thousands of items.
    static func prepare(_ items: [MediaItem], order: GridOrder = .newestFirst, library: LibraryStore) async -> [GridMedia] {
        await Task.detached(priority: .userInitiated) {
            try? library.storeCollectionMedia(items)
            return rows(items, order: order)
        }.value
    }

    static func rows(_ items: [MediaItem], order: GridOrder) -> [GridMedia] {
        switch order {
        case .newestFirst: items.sorted { $0.timestamp > $1.timestamp }.map(GridMedia.init)
        case .asGiven: items.map(GridMedia.init)
        }
    }
}

extension ItemsScreen where Accessory == EmptyView {
    init(
        title: String, sectioned: Bool = true, emptyMessage: String = "", order: GridOrder = .newestFirst,
        extraActions: @escaping ([MediaItem]) -> [GridMenuAction] = { _ in [] },
        load: @escaping @MainActor (AccountServices) async throws -> [MediaItem]
    ) {
        self.init(title: title, sectioned: sectioned, emptyMessage: emptyMessage, order: order, extraActions: extraActions, load: load) {
            EmptyView()
        }
    }
}

/// A square cover with title and count, used by places, people, tags, folders and memories.
struct CollectionTile: View {
    let title: String
    var subtitle: String?
    var coverFileId: FileID?
    var faceBox: FaceBox?
    var circular = false
    /// What the tile is, for VoiceOver ("place", "person", "tag").
    var kind: String?
    /// The screen the tile opens zooms out of its picture (SPEC §17.4).
    var transition: Transition?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: circular ? .center : .leading, spacing: 6) {
            Group {
                if let coverFileId {
                    FaceCroppedPreview(fileId: coverFileId, box: faceBox)
                } else {
                    ZStack {
                        Color.secondary.opacity(0.15)
                        Image(systemName: "photo").foregroundStyle(.secondary)
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(circular ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: Design.coverCornerRadius)))
            .cardTransitionSource(
                id: transition?.id ?? "", in: transition?.namespace, cornerRadius: circular ? 1000 : Design.coverCornerRadius)
            // One line in the grid; wrapped at the accessibility text sizes instead of cut off after a few letters.
            Text(title).font(.headline).lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            if let subtitle {
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AccessibilityText.collection(title: title, kind: kind, detail: subtitle))
    }
}

extension CollectionTile {
    struct Transition {
        var id: String
        var namespace: Namespace.ID
    }
}

/// A preview zoomed onto a face box (margin factor 1.4, as the web app). The photo's aspect ratio is taken into
/// account, so the crop shows the same part of the photo on every photo shape and at every preview size.
struct FaceCroppedPreview: View {
    let fileId: FileID
    var box: FaceBox?
    @Environment(SessionModel.self) private var session
    @State private var image: CGImage?
    /// The photo `image` is of: with a new face in the same place, the box must not be cut out of the previous photo.
    @State private var imageFileId: FileID?

    private var cropsToFace: Bool { box.map { $0.width > 0 && $0.height > 0 } ?? false }

    var body: some View {
        GeometryReader { proxy in
            if cropsToFace, let box, let image, imageFileId == fileId,
                let placement = FaceCropLayout.placement(
                    box: box, imageAspect: Double(image.width) / Double(image.height), in: proxy.size)
            {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: placement.size.width, height: placement.size.height)
                    .offset(x: placement.origin.x, y: placement.origin.y)
            } else {
                // Until the photo is there (or without a usable box): the whole preview.
                PreviewImage(fileId: fileId, etag: "", bucket: cropsToFace ? 1024 : 256)
            }
        }
        .clipped()
        // With the photo's edit (SPEC §16.3): an edit changes the preview, so the crop loads it again.
        .task(
            id:
                "\(fileId)-\(box?.x ?? -1)-\(box?.y ?? -1)-\(box?.width ?? -1)-\(box?.height ?? -1)-\(session.edit(of: fileId)?.renderingDigest ?? "")"
        ) { await load() }
    }

    private func load() async {
        guard cropsToFace else { return }
        let loaded = await loadPreviewImage(session: session, fileId: fileId, etag: "", bucket: 1024)
        guard !Task.isCancelled else { return }
        (image, imageFileId) = (loaded, fileId)
    }
}
