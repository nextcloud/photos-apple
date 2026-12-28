// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosCore
import PhotosNetworking
import SwiftUI

/// Settings › Partner sharing (SPEC SH-8): share your own photos with a partner. What others share with you is chosen in
/// the section "All Photos" (`AllPhotosSection`).
struct PartnerSharingSection: View {
    @Environment(SessionModel.self) private var session
    @State private var sharingOwnFolder: SharingTarget?

    var body: some View {
        Section {
            Button(String(localized: "Share my photos with a partner…", bundle: .module)) {
                sharingOwnFolder = SharingTarget(path: session.features.userConfig.photosLocation, isFolder: true)
            }
        } header: {
            Text("Partner sharing", bundle: .module)
        } footer: {
            Text(
                "Shares your photo folder. Your partner adds it to All Photos in the settings of their app.", bundle: .module,
                comment: "Settings › Sharing & family: footer of the section Partner sharing.")
        }
        .sheet(item: $sharingOwnFolder) { target in
            if let services = session.services { FileSharingSheet(target: target, api: services.api.sharing) }
        }
    }
}
