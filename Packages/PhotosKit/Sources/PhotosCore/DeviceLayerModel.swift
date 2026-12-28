// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import OSLog
import Observation
import Photos
import PhotosBackup
import PhotosModel

#if os(iOS)
    import UIKit
#endif

/// The Library's device layer (SPEC §21.1): which photos of this device are not on the server yet, kept current as the
/// photo library, the backup's ledger and its uploads change. Read off the main actor; the main actor only receives the
/// finished snapshot.
@MainActor
@Observable
public final class DeviceLayerModel {
    /// The latest snapshot; empty while backup is off or the photos cannot be read.
    public private(set) var snapshot = DeviceLayerSnapshot.empty
    /// A snapshot was built for the current options (the summary says nothing before that).
    public private(set) var isLoaded = false
    /// Photos of bursts that backup does not take (`BackupStatus.burstFramesLeftOut`), counted with the photo library.
    public private(set) var burstFramesLeftOut = 0

    @ObservationIgnored weak var backup: BackupModel?
    /// PhotoKit's list from the last read, and the options it was read with: the ledger changes far more often than the
    /// photo library, and only the ledger is read again for it.
    @ObservationIgnored private var library: (items: [DeviceLibraryItem], burstFrames: Int, key: LibraryKey)?
    @ObservationIgnored private var libraryDirty = true
    @ObservationIgnored private var building: Task<Void, Never>?
    @ObservationIgnored private var buildAgain = false
    /// The next build does not wait for the interval to pass.
    @ObservationIgnored private var buildSoon = false
    /// The wait after a build, before the next one.
    @ObservationIgnored private var rest: Task<Void, Never>?
    /// The app is in front (iPhone, iPad). In the background nobody sees the layer: it is built when the app comes back.
    @ObservationIgnored private var isInFront = true
    @ObservationIgnored private var observer: LibraryObserver?
    @ObservationIgnored private var continuations: [UUID: AsyncStream<DeviceLayerSnapshot>.Continuation] = [:]
    @ObservationIgnored private let logger = Logger(subsystem: "com.nextcloud.photos", category: "backup")

    /// What PhotoKit is asked for: the options that select assets.
    struct LibraryKey: Equatable {
        var account: AccountID?
        var scope: String
    }

    /// Changes of the photo library and the ledger come in bursts; one build per this interval at most. While a pass
    /// records file after file every build would find something new, and each reads the ledger of the whole library: then
    /// a few seconds. The end of a pass does not wait.
    nonisolated static func interval(isRunning: Bool) -> Duration { isRunning ? .seconds(5) : .milliseconds(800) }

    nonisolated init() {}

    func attach(_ backup: BackupModel) {
        self.backup = backup
        #if os(iOS)
            // The model lives as long as the app, so the observers are never removed.
            isInFront = UIApplication.shared.applicationState != .background
            let changes: [(Notification.Name, Bool)] = [
                (UIApplication.willEnterForegroundNotification, true), (UIApplication.didBecomeActiveNotification, true),
                (UIApplication.didEnterBackgroundNotification, false),
            ]
            for (name, inFront) in changes {
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.appMoved(inFront: inFront) }
                }
            }
        #endif
        scheduleBuild()
    }

    private func appMoved(inFront: Bool) {
        isInFront = inFront
        if inFront, buildAgain { scheduleBuild(soon: true) }
    }

    /// The layer is built: backup is on (or Files keeps doing it and the app only checks), with access to the photos.
    var isActive: Bool {
        guard let backup else { return false }
        let access = backup.authorization == .authorized || backup.authorization == .limited
        return access && backup.isAvailable && backup.account != nil && backup.settings.isEnabled
    }

    /// The device's photos stand in the Library of this account: the layer is active for it and the option is on.
    public func showsInLibrary(of account: AccountID) -> Bool {
        guard let backup, isActive, backup.settings.showsDeviceInLibrary else { return false }
        return backup.account?.id == account
    }

    /// The snapshot now and every new one after it, for the Library's timeline (newest only: a slow reader skips some).
    public func snapshots() -> AsyncStream<DeviceLayerSnapshot> {
        let (stream, continuation) = AsyncStream<DeviceLayerSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuations[id] = continuation
        if isLoaded { continuation.yield(snapshot) }
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.continuations[id] = nil }
        }
        return stream
    }

    // MARK: Triggers

    /// Builds the layer again (the Library appeared, the account came back).
    public func refresh() {
        scheduleBuild(soon: true)
    }

    /// Backup options or the access to the photos changed.
    func settingsChanged() {
        libraryDirty = true
        scheduleBuild(soon: true)
    }

    /// The backup published a new status: uploads finished, failed or started.
    func statusChanged(from old: BackupStatus, to new: BackupStatus) {
        let changed: Bool =
            old.uploadingIdentifiers != new.uploadingIdentifiers || old.uploaded != new.uploaded || old.matched != new.matched
            || old.pending != new.pending || old.failed != new.failed || old.skipped != new.skipped || old.lastRun != new.lastRun
        let ended: Bool = old.isRunning && !new.isRunning
        if changed || ended { scheduleBuild(soon: ended) }
    }

    /// The device's photo library changed (a new photo, a deleted one, a favourite).
    func libraryChanged() {
        libraryDirty = true
        scheduleBuild()
    }

    // MARK: Building

    /// - Parameter soon: do not wait for the rest of the interval (something the user did, or the last word of a pass).
    private func scheduleBuild(soon: Bool = false) {
        guard building == nil, isInFront else {
            buildAgain = true
            if soon {
                buildSoon = true
                rest?.cancel()
            }
            return
        }
        buildAgain = false
        buildSoon = false
        building = Task { [weak self] in
            await self?.build()
            guard let self else { return }
            // A cancelled rest ends at once.
            let interval = Self.interval(isRunning: self.backup?.status.isRunning ?? false)
            if !self.buildSoon {
                let rest = Task { _ = try? await Task.sleep(for: interval) }
                self.rest = rest
                await rest.value
                self.rest = nil
            }
            self.building = nil
            if self.buildAgain { self.scheduleBuild() }
        }
    }

    private func build() async {
        guard let backup, isActive, let database = backup.backupServices()?.database else {
            stopObserving()
            library = nil
            if burstFramesLeftOut != 0 { burstFramesLeftOut = 0 }
            publish(snapshot == .empty ? nil : .empty, loaded: backup != nil && !(backup?.settings.isEnabled ?? false))
            return
        }
        startObserving()
        let settings = backup.settings
        let key = LibraryKey(
            account: backup.account?.id,
            scope: "\(settings.photos)|\(settings.videos)|\(settings.since?.timeIntervalSince1970 ?? 0)|\(settings.includeHidden)|"
                + settings.albumIdentifiers.joined(separator: ",") + "|\(backup.authorization.rawValue)")
        let cached = !libraryDirty && library?.key == key ? library : nil
        libraryDirty = false
        let inFlight = backup.status.uploadingIdentifiers
        let started = ContinuousClock.now
        let previous = snapshot
        // Comparing and registering 100 000 photos takes its time too: not on the main actor.
        let built = await Task.detached(priority: .utility) { () -> BuiltLayer in
            let items = cached?.items ?? DeviceLibraryReader.read(settings)
            let burstFrames = cached?.burstFrames ?? PhotoLibrarySource.burstFramesLeftOut(settings)
            let ledger = (try? DeviceLedger.load(database)) ?? [:]
            let snapshot = DeviceLayerBuilder.build(library: items, ledger: ledger, inFlight: inFlight)
            DeviceAssetDirectory.shared.register(snapshot)
            return BuiltLayer(
                items: items, burstFrames: burstFrames, notBackedUp: snapshot.notBackedUp, changed: snapshot == previous ? nil : snapshot)
        }.value
        if cached == nil {
            let elapsed = ContinuousClock.now - started
            logger.info(
                "backup: device layer read \(built.items.count, privacy: .public) assets, \(built.notBackedUp, privacy: .public) not backed up, in \(elapsed.formatted(.units(allowed: [.milliseconds])), privacy: .public)"
            )
        }
        library = (built.items, built.burstFrames, key)
        if burstFramesLeftOut != built.burstFrames { burstFramesLeftOut = built.burstFrames }
        publish(built.changed, loaded: true)
    }

    /// What a build brings back to the main actor.
    private struct BuiltLayer: Sendable {
        var items: [DeviceLibraryItem]
        var burstFrames: Int
        var notBackedUp: Int
        /// Nil: the same as before.
        var changed: DeviceLayerSnapshot?
    }

    private func publish(_ new: DeviceLayerSnapshot?, loaded: Bool) {
        let isNews = new != nil || loaded != isLoaded
        if let new { snapshot = new }
        if loaded != isLoaded { isLoaded = loaded }
        guard isNews else { return }
        for continuation in continuations.values { continuation.yield(snapshot) }
    }

    private func startObserving() {
        guard observer == nil else { return }
        let observer = LibraryObserver { [weak self] in
            Task { @MainActor in self?.libraryChanged() }
        }
        PHPhotoLibrary.shared().register(observer)
        self.observer = observer
    }

    private func stopObserving() {
        guard let observer else { return }
        PHPhotoLibrary.shared().unregisterChangeObserver(observer)
        self.observer = nil
    }
}

extension BackupModel {
    /// The backup summary of the Library and the account menu (SPEC §21.1).
    public var summary: BackupSummary {
        BackupSummary(
            isEnabled: settings.isEnabled && isAvailable, isLoaded: deviceLayer.isLoaded, snapshot: deviceLayer.snapshot,
            isRunning: status.isRunning)
    }

    /// "Back up now" for photos of this device (a selection in the Library, SPEC §21.1): they go first, a failed one
    /// at once.
    public func backUpNow(_ localIdentifiers: [String]) async {
        guard settings.isEnabled, !localIdentifiers.isEmpty, let engine = prepareEngine() else { return }
        #if DEBUG
            debugHold = false
        #endif
        await engine.prioritize(Set(localIdentifiers))
        await startBackup()
    }
}
