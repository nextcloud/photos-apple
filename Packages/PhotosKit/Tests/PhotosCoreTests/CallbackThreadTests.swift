// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Testing

/// Callbacks of the system that arrive on a background queue.
///
/// A closure written in main actor code belongs to the main actor, also when the system calls it elsewhere, and then Swift
/// stops the app (`dispatch_assert_queue`). The compiler does not warn, and the simulator has no background tasks, so the
/// nightly tasks crashed on devices only. These tests read the source instead.
@Suite struct CallbackThreadTests {
    /// All Swift files of the app and the package, without tests.
    private static func sources() throws -> [(name: String, text: String)] {
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized
        return try ["App", "Packages/PhotosKit/Sources"].flatMap { folder in
            let files = FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil)
            return try (files?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
                .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
        }
    }

    @Test func backgroundTasksStartOnTheMainQueue() throws {
        let calls = try Self.sources().flatMap { file in
            file.text.components(separatedBy: "BGTaskScheduler.shared.register(").dropFirst().map { (file.name, $0.prefix { $0 != "{" }) }
        }
        #expect(calls.count >= 8)
        for (name, arguments) in calls {
            #expect(arguments.contains("using: .main"), "\(name): the handler would run on a background queue")
        }
    }

    /// Methods that call back on a queue of their own and are not imported as `@Sendable`.
    @Test(arguments: [".sendMessage(", ".requestDownload(", ".requestDeleteFiles("])
    func callbacksOnOtherQueuesDoNotBelongToTheMainActor(method: String) throws {
        for file in try Self.sources() {
            for call in file.text.components(separatedBy: method).dropFirst() {
                // The call and its closures, up to the next blank line: "{ [weak self] reply in", also the second one.
                let statement = call.components(separatedBy: "\n\n")[0].prefix(900)
                let closures = statement.matches(of: /\{\s*([^{}\n]*?)\s+in\b/).map { String($0.1) }
                #expect(!closures.isEmpty, "\(file.name): \(method) without a closure")
                for closure in closures {
                    #expect(closure.contains("@Sendable") || closure.contains("@MainActor"), "\(file.name): \(method) { \(closure) in")
                }
            }
        }
    }
}
