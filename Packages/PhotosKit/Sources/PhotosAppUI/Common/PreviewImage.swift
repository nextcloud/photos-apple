// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import CoreGraphics
import PhotosCore
import PhotosDomain
import PhotosMedia
import PhotosModel
import PhotosNetworking
import SwiftUI

/// Decoded BlurHash placeholders, cached.
enum BlurHashCache {
    nonisolated(unsafe) private static let cache: NSCache<NSString, ImageHolder> = {
        let cache = NSCache<NSString, ImageHolder>()
        cache.countLimit = 2000
        return cache
    }()

    final class ImageHolder: @unchecked Sendable {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    static func image(_ hash: String?) -> CGImage? {
        guard let hash, !hash.isEmpty else { return nil }
        if let cached = cache.object(forKey: hash as NSString) { return cached.image }
        guard let image = BlurHash.decode(hash, width: 24, height: 24) else { return nil }
        cache.setObject(ImageHolder(image), forKey: hash as NSString)
        return image
    }
}

/// A server preview with BlurHash placeholder (used for covers, viewer, lists).
public struct PreviewImage: View {
    let fileId: FileID
    let etag: String
    let bucket: Int
    var blurhash: String?
    var hasPreview: Bool = true
    var mimeType: String = "image/jpeg"
    var path: String?
    var contentMode: ContentMode = .fill
    @Environment(SessionModel.self) private var session
    @State private var image: CGImage?

    public init(
        fileId: FileID, etag: String, bucket: Int, blurhash: String? = nil, hasPreview: Bool = true, mimeType: String = "image/jpeg",
        path: String? = nil, contentMode: ContentMode = .fill
    ) {
        self.fileId = fileId
        self.etag = etag
        self.bucket = bucket
        self.blurhash = blurhash
        self.hasPreview = hasPreview
        self.mimeType = mimeType
        self.path = path
        self.contentMode = contentMode
    }

    public init(item: MediaItem, bucket: Int, contentMode: ContentMode = .fill) {
        self.init(
            fileId: item.fileId, etag: item.etag, bucket: bucket, blurhash: item.blurhash, hasPreview: item.hasPreview,
            mimeType: item.mimeType, path: item.path, contentMode: contentMode)
    }

    public var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.secondary.opacity(0.12)
                if let shown = image ?? BlurHashCache.image(blurhash) {
                    Image(decorative: shown, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
            .clipped()
        }
        // With the photo's edit (SPEC §16.3): a changed edit loads the new rendition.
        .task(id: "\(fileId)-\(etag)-\(bucket)-\(session.edit(of: fileId)?.renderingDigest ?? "")") { await load() }
    }

    func load() async {
        if let loaded = await loadPreviewImage(
            session: session, fileId: fileId, etag: etag, bucket: bucket, hasPreview: hasPreview, mimeType: mimeType, path: path)
        {
            image = loaded
        }
    }
}

/// Loads a preview through the session's image pipeline: from memory first, else from disk or the server.
@MainActor
func loadPreviewImage(
    session: SessionModel, fileId: FileID, etag: String, bucket: Int, hasPreview: Bool = true,
    mimeType: String = "image/jpeg", path: String? = nil
) async -> CGImage? {
    guard let services = session.services else { return nil }
    let shownEtag: String = services.images.displayedEtag(fileId: fileId, etag: etag)
    if let cached = services.images.cache.bestMemoryImage(fileId: fileId, etag: shownEtag, upTo: bucket) { return cached }
    let request = ImagePipeline.Request(
        fileId: fileId, etag: etag, bucket: bucket, hasPreview: hasPreview, mimeType: mimeType,
        originalURL: path.map { services.connection.originalURL(path: $0) })
    return await services.images.preview(request)
}
