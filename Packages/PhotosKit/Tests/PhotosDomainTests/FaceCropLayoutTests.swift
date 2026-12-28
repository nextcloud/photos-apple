// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import PhotosDomain
import PhotosModel
import Testing

struct FaceCropLayoutTests {
    let view = CGSize(width: 200, height: 200)

    /// The point of the image (normalized) shown at the view's centre.
    func imagePoint(atViewCentre placement: FaceCropLayout.Placement, in view: CGSize) -> CGPoint {
        CGPoint(
            x: (view.width / 2 - placement.origin.x) / placement.size.width,
            y: (view.height / 2 - placement.origin.y) / placement.size.height)
    }

    @Test func squarePhotoCentresTheFaceAndKeepsTheMargin() throws {
        let box = FaceBox(x: 0.45, y: 0.4, width: 0.1, height: 0.1)
        let placement = try #require(FaceCropLayout.placement(box: box, imageAspect: 1, in: view))
        let centre = imagePoint(atViewCentre: placement, in: view)
        #expect(abs(centre.x - 0.5) < 1e-9 && abs(centre.y - 0.45) < 1e-9)
        // The crop (the part of the image that fills the view) is 1.4 times the face box.
        let crop = CGSize(width: view.width / placement.size.width, height: view.height / placement.size.height)
        #expect(abs(crop.width - 0.14) < 1e-9 && abs(crop.height - 0.14) < 1e-9)
    }

    @Test func landscapePhotoMapsBoxFractionsToTheSamePixels() throws {
        let aspect = 4.0 / 3.0
        let box = FaceBox(x: 0.7, y: 0.2, width: 0.1, height: 0.1)
        let placement = try #require(FaceCropLayout.placement(box: box, imageAspect: aspect, in: view))
        // The face centre is at the view's centre, although the box is far to the right.
        let centre = imagePoint(atViewCentre: placement, in: view)
        #expect(abs(centre.x - 0.75) < 1e-9 && abs(centre.y - 0.25) < 1e-9)
        // Displayed size keeps the photo's aspect ratio.
        #expect(abs(placement.size.width / placement.size.height - aspect) < 1e-9)
        // The crop is square in pixels: normalized width × aspect equals normalized height, and the larger box side
        // (the width, 0.1 × 4/3 heights) fills it with the 1.4 margin.
        let cropWidth = view.width / placement.size.width
        let cropHeight = view.height / placement.size.height
        #expect(abs(cropWidth * aspect - cropHeight) < 1e-9)
        #expect(abs(cropHeight - 0.1 * aspect * 1.4) < 1e-9)
    }

    @Test func portraitPhotoCentresTheFaceOnTheVerticalAxis() throws {
        let aspect = 3.0 / 4.0
        let box = FaceBox(x: 0.45, y: 0.7, width: 0.1, height: 0.2)
        let placement = try #require(FaceCropLayout.placement(box: box, imageAspect: aspect, in: view))
        let centre = imagePoint(atViewCentre: placement, in: view)
        #expect(abs(centre.x - 0.5) < 1e-9 && abs(centre.y - 0.8) < 1e-9)
        // Here the height is the larger box side in pixels; the crop is 1.4 times it.
        let cropHeight = view.height / placement.size.height
        #expect(abs(cropHeight - 0.2 * 1.4) < 1e-9)
        #expect(abs(cropHeight / aspect - view.width / placement.size.width) < 1e-9)
        #expect(placement.size.width < placement.size.height)
    }

    @Test func aPortraitPhotoUsesTheWidthWhenItIsTheLargerSideInPixels() throws {
        // 0.2 of a 3:4 photo's width is 0.15 of its height: wider than the 0.1 high box.
        let aspect = 3.0 / 4.0
        let box = FaceBox(x: 0.4, y: 0.7, width: 0.2, height: 0.1)
        let placement = try #require(FaceCropLayout.placement(box: box, imageAspect: aspect, in: view))
        let centre = imagePoint(atViewCentre: placement, in: view)
        #expect(abs(centre.x - 0.5) < 1e-9 && abs(centre.y - 0.75) < 1e-9)
        let cropHeight = view.height / placement.size.height
        #expect(abs(cropHeight - 0.2 * aspect * 1.4) < 1e-9)
    }

    @Test func theCropDoesNotDependOnThePreviewSize() throws {
        let box = FaceBox(x: 0.62, y: 0.18, width: 0.12, height: 0.16)
        let aspect = 1.5
        let small = try #require(FaceCropLayout.placement(box: box, imageAspect: aspect, in: CGSize(width: 56, height: 56)))
        let large = try #require(FaceCropLayout.placement(box: box, imageAspect: aspect, in: CGSize(width: 420, height: 420)))
        // The visible normalized region is the same: four times the pixels at four times the size.
        let smallCrop = CGSize(width: 56 / small.size.width, height: 56 / small.size.height)
        let largeCrop = CGSize(width: 420 / large.size.width, height: 420 / large.size.height)
        #expect(abs(smallCrop.width - largeCrop.width) < 1e-9 && abs(smallCrop.height - largeCrop.height) < 1e-9)
        #expect(abs(small.size.width * (420 / 56) - large.size.width) < 1e-9)
        #expect(abs(small.origin.x * (420 / 56) - large.origin.x) < 1e-9)
    }

    @Test func aFaceNearTheEdgeDoesNotLeaveAGap() throws {
        // Left top corner: centring the crop would show background beside the photo.
        let box = FaceBox(x: 0.0, y: 0.0, width: 0.08, height: 0.08)
        let placement = try #require(FaceCropLayout.placement(box: box, imageAspect: 4.0 / 3.0, in: view))
        #expect(placement.origin.x <= 0 && placement.origin.y <= 0)
        #expect(placement.origin.x + placement.size.width >= view.width)
        #expect(placement.origin.y + placement.size.height >= view.height)
        // The face is still inside the view.
        let faceMinX = placement.origin.x + 0 * placement.size.width
        let faceMaxX = placement.origin.x + 0.08 * placement.size.width
        let faceMinY = placement.origin.y + 0 * placement.size.height
        let faceMaxY = placement.origin.y + 0.08 * placement.size.height
        #expect(faceMinX >= -1e-9 && faceMaxX <= view.width + 1e-9 && faceMinY >= -1e-9 && faceMaxY <= view.height + 1e-9)
    }

    @Test func aBoxThatWouldFillThePhotoHasNoPlacement() {
        let big = FaceBox(x: 0.05, y: 0.05, width: 0.9, height: 0.9)
        #expect(FaceCropLayout.placement(box: big, imageAspect: 1, in: view) == nil)
        // 0.8 of a 4:3 photo's width is wider than its height; with the 1.4 margin the crop exceeds the photo.
        let wide = FaceBox(x: 0.1, y: 0.1, width: 0.8, height: 0.1)
        #expect(FaceCropLayout.placement(box: wide, imageAspect: 4.0 / 3.0, in: view) == nil)
    }

    @Test func unusableInputHasNoPlacement() {
        let box = FaceBox(x: 0.2, y: 0.2, width: 0.1, height: 0.1)
        #expect(FaceCropLayout.placement(box: FaceBox(x: 0.2, y: 0.2, width: 0, height: 0.1), imageAspect: 1, in: view) == nil)
        #expect(FaceCropLayout.placement(box: FaceBox(x: 0.2, y: 0.2, width: 0.1, height: -1), imageAspect: 1, in: view) == nil)
        #expect(FaceCropLayout.placement(box: box, imageAspect: 0, in: view) == nil)
        #expect(FaceCropLayout.placement(box: box, imageAspect: .nan, in: view) == nil)
        #expect(FaceCropLayout.placement(box: box, imageAspect: 1, in: .zero) == nil)
    }
}
