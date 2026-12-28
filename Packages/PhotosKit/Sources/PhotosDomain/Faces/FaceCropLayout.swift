// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import PhotosModel

/// Places a photo in a cover view so that a face box is centred and the larger side of the box fills the view (margin
/// factor 1.4, as the web app). Face boxes from Recognize are fractions of the image's width and height, so the crop has
/// to account for the image's aspect ratio: a square crop in pixels is only square in fractions on a square photo.
public enum FaceCropLayout {
    /// The box is enlarged by this factor to include hair, ears and collar.
    public static let margin = 1.4

    /// Where the whole image goes inside the cover view.
    public struct Placement: Equatable, Sendable {
        /// Size of the whole image on screen.
        public var size: CGSize
        /// Offset of the image's top-left corner from the view's top-left corner. Never positive: the image covers the view.
        public var origin: CGPoint
    }

    /// - Parameters:
    ///   - box: The face's box, in fractions (0…1) of the image's width and height, origin top left.
    ///   - imageAspect: Width divided by height of the image as displayed (after its orientation is applied).
    ///   - view: Size of the cover view.
    /// - Returns: The image's size and offset, or nil when the box, aspect ratio or view has no area.
    public static func placement(
        box: FaceBox, imageAspect: Double, in view: CGSize, margin: Double = margin
    ) -> Placement? {
        guard box.width > 0, box.height > 0, margin > 0, imageAspect.isFinite, imageAspect > 0,
            view.width > 0, view.height > 0
        else { return nil }
        // Measure both sides of the face box in units of the image's height, so the crop is square in pixels.
        let boxWidthInHeights = box.width * imageAspect
        let cropInHeights = max(boxWidthInHeights, box.height) * margin
        let cropInWidths = cropInHeights / imageAspect
        guard cropInHeights > 0 else { return nil }
        // The crop lies inside the photo; a box that fills the photo is no crop at all.
        guard cropInHeights < 1, cropInWidths < 1 else { return nil }
        // Scale the image until the crop covers the view. On screen the crop is as wide as it is high, so the larger
        // view side decides.
        let displayedHeight = max(view.height, view.width) / cropInHeights
        let displayedWidth = displayedHeight * imageAspect
        let centerX = box.x + box.width / 2
        let centerY = box.y + box.height / 2
        let originX = view.width / 2 - centerX * displayedWidth
        let originY = view.height / 2 - centerY * displayedHeight
        // A face close to the edge: keep the image covering the view instead of showing a gap beside it. The face
        // stays inside the crop, only off the exact centre.
        return Placement(
            size: CGSize(width: displayedWidth, height: displayedHeight),
            origin: CGPoint(
                x: min(0, max(view.width - displayedWidth, originX)),
                y: min(0, max(view.height - displayedHeight, originY))))
    }
}
