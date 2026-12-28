// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import OSLog

#if canImport(UIKit) && !os(watchOS)
    import UIKit
#endif

/// Lets go of the databases before iOS suspends the app (SPEC §5.4.2).
///
/// The databases are in the App Group container, where the widgets and extensions read them. iOS ends an app that is
/// suspended while it holds a lock on a file there (0xdead10cc); a write under way is enough. GRDB takes no more locks
/// after its suspend notification and rolls back what is open, so the only question is when: as late as possible, and
/// never while something still works. This follows the app into the background, keeps it running for a moment with a
/// UIKit background task so that work under way ends properly, then suspends the databases. Whatever starts the app in
/// the background again (a background task, a push, an intent, finished uploads) asks for the app's model, which wakes
/// them (`wake`); work the system gave time of its own holds them open until it ends (`whileAwake`).
///
/// A write that is cut off fails with an interruption, not with a loss: the sync, the outbox and the backup go on from
/// where they were. Reads are not affected.
@MainActor public final class DatabaseSuspension {
    /// What the state machine needs from the system; replaced in tests.
    struct System {
        var suspend: @MainActor () -> Void
        var resume: @MainActor () -> Void
        var isInBackground: @MainActor () -> Bool
        /// Asks for time in the background; the closure runs when it is over. Nil when there is none.
        var beginTask: @MainActor (_ expired: @escaping @MainActor () -> Void) -> Int?
        var endTask: @MainActor (Int) -> Void
        var sleep: @Sendable (Duration) async throws -> Void
    }

    public static let shared = DatabaseSuspension()

    /// How long the databases stay open after the app left the screen, for what is just being written.
    static let grace = Duration.seconds(4)
    /// How long they stay open after something woke the app in the background, unless it holds them.
    static let awakeTime = Duration.seconds(20)
    /// How often work under way is asked again whether it has ended.
    static let recheck = Duration.seconds(2)

    private var system: System?
    /// Something is under way that should end properly in the short time the app gets after it left the screen.
    private var isWorking: @MainActor () -> Bool = { false }
    private(set) var isSuspended = false
    private var isInFront = true
    private var holds = 0
    private var timer: Task<Void, Never>?
    private var backgroundTask: Int?
    private let logger = Logger(subsystem: "com.nextcloud.photos", category: "database")

    init() {}

    /// Starts following the app. Until then, and on platforms where apps are not suspended, everything here does nothing.
    func start(system: System, isWorking: @escaping @MainActor () -> Bool) {
        self.system = system
        self.isWorking = isWorking
        isInFront = !system.isInBackground()
        if !isInFront { rest(after: Self.awakeTime) }
    }

    // MARK: What happens to the app

    func enteredForeground() {
        guard system != nil else { return }
        isInFront = true
        endRest()
        resume()
    }

    func enteredBackground() {
        guard system != nil else { return }
        isInFront = false
        rest(after: Self.grace)
    }

    /// Something works with the app while it is in the background. Cheap when it is in front.
    public func wake() {
        guard system != nil, !isInFront else { return }
        resume()
        rest(after: Self.awakeTime)
    }

    /// Keeps the databases open while `body` runs in time the system gave it (a background task), and closes them when
    /// that ends.
    public func whileAwake<T: Sendable>(_ body: @MainActor () async -> T) async -> T {
        hold()
        defer { release() }
        return await body()
    }

    /// Like `whileAwake`, for work that begins and ends in different places. Every `hold` needs one `release`.
    func hold() {
        holds += 1
        if !isInFront { resume() }
    }

    func release() {
        holds -= 1
        guard system != nil, !isInFront, holds == 0 else { return }
        // The system ends its time now, unless there is time from somewhere else: then the timer goes on.
        if backgroundTask == nil { suspend() }
    }

    // MARK: Going to rest

    private func rest(after delay: Duration) {
        guard let system else { return }
        if backgroundTask == nil { backgroundTask = system.beginTask { [weak self] in self?.timeIsUp() } }
        timer?.cancel()
        timer = Task { [weak self] in
            var delay = delay
            while true {
                do { try await system.sleep(delay) } catch { return }
                guard let self, !Task.isCancelled else { return }
                // The app came to the front without telling (at launch, before its first window).
                guard system.isInBackground() else { return self.enteredForeground() }
                guard self.holds > 0 || self.isWorking() else { return self.settle() }
                delay = Self.recheck
            }
        }
    }

    private func settle() {
        suspend()
        endRest()
    }

    /// The app's time in the background is over, and it is suspended in a moment, unless something has time of its own.
    private func timeIsUp() {
        if holds == 0 && system?.isInBackground() == true { suspend() }
        // What has time of its own closes them when it ends (`release`).
        endRest()
    }

    private func endRest() {
        timer?.cancel()
        timer = nil
        if let backgroundTask { system?.endTask(backgroundTask) }
        backgroundTask = nil
    }

    private func suspend() {
        guard !isSuspended, let system else { return }
        isSuspended = true
        logger.info("databases suspended")
        system.suspend()
    }

    private func resume() {
        guard isSuspended, let system else { return }
        isSuspended = false
        logger.info("databases resumed")
        system.resume()
    }
}

extension DatabaseSuspension {
    /// Follows the real app. Not on the Mac and the Apple Watch: Macs do not suspend apps, and the watch app has no database.
    func start(isWorking: @escaping @MainActor () -> Bool) {
        #if canImport(UIKit) && !os(watchOS)
            let application = UIApplication.shared
            start(
                system: System(
                    suspend: { NotificationCenter.default.post(name: Database.suspendNotification, object: nil) },
                    resume: { NotificationCenter.default.post(name: Database.resumeNotification, object: nil) },
                    isInBackground: { application.applicationState == .background },
                    beginTask: { expired in
                        let task = application.beginBackgroundTask(withName: "Database") { MainActor.assumeIsolated { expired() } }
                        return task == .invalid ? nil : task.rawValue
                    },
                    endTask: { application.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: $0)) },
                    sleep: { try await Task.sleep(for: $0) }),
                isWorking: isWorking)
            // Synchronous, on the main thread: the databases are open again before any view hears that the app is back.
            let center = NotificationCenter.default
            for name in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
                center.addObserver(forName: name, object: nil, queue: nil) { _ in
                    MainActor.assumeIsolated { DatabaseSuspension.shared.enteredForeground() }
                }
            }
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { DatabaseSuspension.shared.enteredBackground() }
            }
        #endif
    }
}
