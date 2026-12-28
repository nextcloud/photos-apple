// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosCore
import PhotosNetworking
import PhotosStore
import SwiftUI

/// The folders of "My Photos" (SPEC §23): everything on the user's own storage, or the chosen folders with their
/// subfolders.
struct MyPhotosSection: View {
    /// Opened from the Library: a folder chosen here is what the user wants to see.
    var showsChosen = false
    @Environment(SessionModel.self) private var session
    @State private var pickingFolder = false

    var body: some View {
        if let model = session.libraryScope {
            Section {
                Button {
                    Task { await model.setPersonalFolders([]) }
                } label: {
                    HStack {
                        Label(Self.ownStorageTitle, systemImage: "person")
                        Spacer()
                        if model.personalFolders.isEmpty { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(model.personalFolders.isEmpty ? .isSelected : [])
                ForEach(model.personalFolders, id: \.self) { (folder: String) in row(folder, model: model) }
                Button(
                    PlatformWording.title(
                        mac: LocalizedStringResource("Add Folder…", bundle: .module),
                        other: LocalizedStringResource("Add folder…", bundle: .module))
                ) { pickingFolder = true }
                // On the button: a sheet of the section would be one of every row, which closes the sheet around it.
                .sheet(isPresented: $pickingFolder) {
                    ServerFolderPicker(excluded: model.personalFolders) { folder in
                        if showsChosen { model.scope = .mine }
                        Task { await model.setPersonalFolders(model.personalFolders + [folder]) }
                    }
                }
                if model.working { ProgressView().controlSize(.small) }
                if let error = model.error { Text(error).foregroundStyle(.red).font(.footnote) }
            } header: {
                // The sheet has it as its title.
                if !showsChosen { Text(LibraryScopeWording.title(.mine)) }
            } footer: {
                Text(
                    "Without a folder, My Photos has all photos on your own storage. Add folders to see only those, with their subfolders. Folders shared with you are only part of it when you add them here.",
                    bundle: .module, comment: "Settings › Sharing & family: footer of the section My Photos.")
            }
            .disabled(model.working)
        }
    }

    static var ownStorageTitle: String {
        String(
            localized: "Everything in my own storage", bundle: .module,
            comment: "Settings, section My Photos: the choice without folders, with a checkmark while it is on.")
    }

    func row(_ folder: String, model: LibraryScopeModel) -> some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder)
                    if model.missingFolders.contains(folder) {
                        Text(
                            "Not on your Nextcloud any more", bundle: .module,
                            comment: "Settings, section My Photos: below a folder that was renamed, moved or deleted on the server."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: model.missingFolders.contains(folder) ? "questionmark.folder" : "folder")
            }
            Spacer()
            Button(role: .destructive) {
                Task { await model.setPersonalFolders(model.personalFolders.filter { $0 != folder }) }
            } label: {
                Label(String(localized: "Remove", bundle: .module), systemImage: "minus.circle").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(
                Text(
                    "Remove \(folder)", bundle: .module,
                    comment: "VoiceOver: the button that takes a folder out of a list in Settings. The placeholder is the folder."))
        }
    }
}

/// The folders of "My Photos" on their own, opened from the Library's title menu.
struct MyPhotosFoldersSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { MyPhotosSection(showsChosen: true) }
                .formStyle(.grouped)
                .navigationTitle(LibraryScopeWording.title(.mine))
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done", bundle: .module)) { dismiss() }
                    }
                }
        }
        .sheetMinimumSize(width: 460, height: 380)
    }
}

/// The shared folders of "All Photos" (SPEC §23, SH-8): every folder shared with the user, or the ones they pick.
struct AllPhotosSection: View {
    @Environment(SessionModel.self) private var session

    var body: some View {
        if let partners = session.partners, let model = session.libraryScope {
            Section {
                Toggle(
                    String(
                        localized: "Include all folders shared with me", bundle: .module,
                        comment: "Settings, section All Photos: switch. New shared folders are added by themselves while it is on."),
                    isOn: Binding(get: { model.includesAllShared }, set: { on in Task { await model.setIncludesAllShared(on) } }))
                if !partners.loaded {
                    SkeletonRows(count: 2, thumbnail: 28, circular: true).padding(-16)
                } else if partners.candidates.isEmpty && partners.settings.folders.isEmpty {
                    Text("No one has shared a folder with you yet.", bundle: .module).foregroundStyle(.secondary)
                }
                ForEach(partners.candidates) { share in
                    let included = Binding<Bool>(
                        get: { partners.isIncluded(share) }, set: { on in Task { await partners.setIncluded(share, on) } })
                    Toggle(isOn: included) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(share.ownerDisplayName)
                            Text(PartnerTimelineModel.path(of: share)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(model.includesAllShared)
                }
                // Folders whose share is gone or was moved: they can only be removed.
                ForEach(staleFolders(partners)) { folder in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(folder.ownerDisplayName)
                            Text("\(folder.path) is no longer shared with you", bundle: .module).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(String(localized: "Remove", bundle: .module)) { Task { await partners.remove(folder) } }
                    }
                }
                if partners.working { ProgressView().controlSize(.small) }
                if let error = partners.error { Text(error).foregroundStyle(.red).font(.footnote) }
            } header: {
                Text(LibraryScopeWording.title(.all))
            } footer: {
                Text(
                    "Photos in these folders appear in All Photos beside your own, marked with a badge, and in My Photos only when you add the folder there. The Photos app on the web is not changed.",
                    bundle: .module, comment: "Settings › Sharing & family: footer of the section All Photos.")
            }
            .disabled(partners.working)
            .task { await partners.loadCandidates() }
        }
    }

    func staleFolders(_ partners: PartnerTimelineModel) -> [PartnerFolder] {
        guard partners.loaded, partners.error == nil else { return [] }
        let shared = Set(partners.candidates.map { PartnerTimelineModel.path(of: $0) })
        return partners.settings.folders.filter { !shared.contains($0.path) }
    }
}
