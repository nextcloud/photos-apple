// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosBackup
import PhotosCore
import SwiftUI

/// The photos and videos that could not be uploaded (SPEC §7.18.7): thumbnail, name and reason, and a way to try one or
/// all of them again now instead of after their waiting time.
struct BackupFailedView: View {
    @Environment(SessionModel.self) private var session
    /// Nil until they are read.
    @State private var entries: [BackupLedgerEntry]?
    /// Assets that are tried again since the list was read.
    @State private var retrying: Set<String> = []

    var body: some View {
        let backup = session.backup
        List {
            Section {
                ForEach(entries ?? [], id: \.self) { (entry: BackupLedgerEntry) in
                    BackupFailedItem(entry: entry, isRetrying: isRetrying(entry)) { retry(entry) }
                }
            } footer: {
                if entries?.isEmpty == false {
                    Text(
                        "Backup tries them again by itself after a while.", bundle: .module,
                        comment: "Footer of the list of photos that could not be uploaded.")
                }
            }
        }
        .overlay {
            if entries?.isEmpty == true {
                ContentUnavailableView(
                    String(
                        localized: "No failed uploads", bundle: .module,
                        comment: "Empty state of the list of photos that could not be uploaded."
                    ), systemImage: "checkmark.icloud")
            }
        }
        .navigationTitle(BackupFailedView.title)
        .toolbar {
            if entries?.isEmpty == false {
                Button(
                    String(
                        localized: "Try all again", bundle: .module, comment: "Button above the list of photos that could not be uploaded.")
                ) {
                    Task { await backup.startBackup(retryFailed: true) }
                }
                .disabled(backup.status.isRunning)
                .accessibilityIdentifier("backup-failed-retry-all")
            }
        }
        .task(id: FailedState(backup.status)) {
            entries = await backup.failedEntries()
            if !backup.status.isRunning { retrying = [] }
        }
    }

    static var title: String {
        String(
            localized: "Couldn't be uploaded", bundle: .module,
            comment: "Title of the list of photos and videos of this device whose upload failed.")
    }

    /// What the list depends on.
    struct FailedState: Equatable {
        var failed: Int
        var isRunning: Bool

        init(_ status: BackupStatus) {
            failed = status.failed
            isRunning = status.isRunning
        }
    }

    func isRetrying(_ entry: BackupLedgerEntry) -> Bool {
        retrying.contains(entry.localIdentifier) || session.backup.status.uploadingIdentifiers.contains(entry.localIdentifier)
    }

    func retry(_ entry: BackupLedgerEntry) {
        retrying.insert(entry.localIdentifier)
        let backup = session.backup
        Task { await backup.backUpNow([entry.localIdentifier]) }
    }
}

/// One photo or video that could not be uploaded.
private struct BackupFailedItem: View {
    let entry: BackupLedgerEntry
    let isRetrying: Bool
    let retry: () -> Void
    @ScaledMetric(relativeTo: .body) private var side = 48.0

    var body: some View {
        HStack(spacing: 12) {
            LocalAssetThumbnail(localIdentifier: entry.localIdentifier)
                .frame(width: side, height: side)
                .clipShape(.rect(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if let name = entry.name {
                    Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                }
                Text(entry.lastError ?? String(localized: "Failed", bundle: .module))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if isRetrying {
                ProgressView().controlSize(.small)
            } else {
                Button(action: retry) {
                    Label(String(localized: "Try again", bundle: .module), systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Try again", bundle: .module))
            }
        }
    }
}
