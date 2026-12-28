// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import SwiftUI

// MARK: - The welcome into the Library and the launch (SPEC §17.6.3) [welcome]

/// The short welcome after the first login: the app icon and a greeting fade out over a system material while the
/// Library comes up behind it. With Reduce Motion it only fades. It never takes input: the Library can be used at once.
struct FirstLaunchWelcome: View {
    var name: String
    /// The first run's done step (SPEC §22.2): a line under the greeting ("Backup is on…"); the welcome stays longer to be
    /// read, and VoiceOver hears it.
    var doneLine: String? = nil
    var onFinished: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: WelcomeTiming.Phase = .shown
    @ScaledMetric(relativeTo: .largeTitle) private var iconSize = 96.0

    var body: some View {
        let timing = WelcomeTiming(reduceMotion: reduceMotion)
        ZStack {
            Rectangle()
                .fill(.regularMaterial)
                .ignoresSafeArea()
            VStack(spacing: 18) {
                PhotosAppIcon()
                    .frame(width: iconSize, height: iconSize)
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
                    .scaleEffect(phase == .leaving ? timing.iconEndScale : 1)
                Text(Self.greeting(name: name))
                    .font(.largeTitle.bold())
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .opacity(phase == .leaving ? 0 : 1)
                if let doneLine {
                    Label(doneLine, systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .opacity(phase == .leaving ? 0 : 1)
                }
            }
            .padding(32)
        }
        .opacity(phase == .leaving ? 0 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            if let doneLine { AccessibilityNotification.Announcement(doneLine).post() }
            await WelcomeTiming.holdCalmly(WelcomeDebug.hold ?? (timing.hold + (doneLine == nil ? 0 : WelcomeTiming.doneLineExtra)))
            withAnimation(timing.leave) {
                phase = .leaving
            } completion: {
                onFinished()
            }
        }
    }

    static func greeting(name: String) -> String {
        name.isEmpty
            ? String(localized: "Welcome", bundle: .module, comment: "Shown for a moment after the first login, before the Library.")
            : String(
                localized: "Welcome, \(name)", bundle: .module,
                comment: "Shown for a moment after the first login, before the Library. The placeholder is the user's name.")
    }
}

/// How long the welcome and the launch reveal take: short, so they never stand between the user and the Library.
struct WelcomeTiming: Equatable {
    enum Phase: Equatable {
        case shown
        case leaving
    }

    var reduceMotion: Bool

    /// The icon and greeting stay still for this long.
    var hold: Double { reduceMotion ? 0.5 : 0.45 }
    /// Longer with the first run's done line under the greeting, so it can be read (SPEC §22.2).
    static let doneLineExtra = 1.4
    /// Then they leave in this long.
    var leaveDuration: Double { reduceMotion ? 0.35 : 0.6 }
    var leave: Animation { reduceMotion ? .easeInOut(duration: leaveDuration) : .smooth(duration: leaveDuration) }
    /// The icon grows towards the viewer as it leaves; with Reduce Motion it stays its size and only fades.
    var iconEndScale: CGFloat { reduceMotion ? 1 : 6 }
    /// Everything together, also for the UI tests.
    var total: Double { hold + leaveDuration }

    /// How long the welcome has been on screen undisturbed, after one more step of `step` seconds that took `took`: a
    /// step that took much longer means the app was busy (a launch, the first sync) and nothing moved on screen, so the
    /// hold starts again — the greeting is seen for its whole time, not swallowed by a busy moment.
    static func calmTime(after calm: Double, step: Double, took: Double) -> Double {
        took > step * 3 ? 0 : calm + took
    }

    /// Waits until the welcome has been shown undisturbed for `hold` seconds, at most `limit` seconds in all. The tests
    /// bring their own `clock`.
    static func holdCalmly(
        _ hold: Double, limit: Double = 3, clock: some Clock<Duration> = ContinuousClock()
    ) async {
        let step = 0.05
        let start = clock.now
        var calm = 0.0
        while calm < hold, !Task.isCancelled {
            let before = clock.now
            try? await clock.sleep(for: .seconds(step))
            let elapsed = before.duration(to: clock.now).components
            let took = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            calm = calmTime(after: calm, step: step, took: took)
            if start.duration(to: clock.now) > .seconds(limit) { return }
        }
    }

    /// The Library's first appearance on a normal launch: a quick fade that starts with the first frame and delays
    /// nothing.
    var revealDuration: Double { reduceMotion ? 0.2 : 0.35 }
}

/// The gentle first appearance of the app on a normal launch (SPEC §17.6.3): once per process, not on an account switch.
///
/// The content is never animated: a cover in the window's background colour fades away above it, animated on its own.
/// Fading (or scaling) the split view in one animated transaction made the Mac sidebar's rows that were built in it
/// keep their symbols at the opacity of that moment — Library's half drawn, Favorites, Memories, Places and the albums
/// invisible (SPEC §20.1).
struct LaunchReveal: ViewModifier {
    /// Already shown in this process (or replaced by the welcome).
    @MainActor static var done = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = LaunchReveal.done

    func body(content: Content) -> some View {
        let timing = WelcomeTiming(reduceMotion: reduceMotion)
        content
            .overlay {
                Rectangle()
                    .fill(.background)
                    .opacity(revealed ? 0 : 1)
                    // Only the cover's opacity animates; the content's transaction stays without an animation.
                    .animation(.easeOut(duration: timing.revealDuration), value: revealed)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onAppear {
                guard !revealed else { return }
                LaunchReveal.done = true
                revealed = true
            }
    }
}

/// Debug builds: `PHOTOS_DEBUG_WELCOME=login` shows the login screen although an account is logged in (screenshots);
/// `PHOTOS_DEBUG_WELCOME=transition` plays the welcome into the Library at launch, and lets the debug login
/// (`PHOTOS_DEBUG_LOGIN`) play it as a real first login does.
enum WelcomeDebug {
    static var value: String? {
        #if DEBUG
            ProcessInfo.processInfo.environment["PHOTOS_DEBUG_WELCOME"]
        #else
            nil
        #endif
    }

    static var showsLogin: Bool { value == "login" }
    /// `PHOTOS_DEBUG_WELCOME_HOLD=<seconds>`: the welcome stays that long before it leaves (UI tests wait for the app to
    /// be idle, which would otherwise be after the welcome).
    static var hold: Double? {
        #if DEBUG
            ProcessInfo.processInfo.environment["PHOTOS_DEBUG_WELCOME_HOLD"].flatMap(Double.init)
        #else
            nil
        #endif
    }
    static var playsTransition: Bool { value == "transition" }
}
