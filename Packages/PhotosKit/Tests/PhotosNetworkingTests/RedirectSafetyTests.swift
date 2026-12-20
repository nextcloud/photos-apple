// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import PhotosNetworking

/// A redirect must not carry the app password to a host the user did not enter (SPEC §8).
struct RedirectSafetyTests {
    func authorizedRequest(to url: String) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.setValue("Basic YWxpY2U6c2VjcmV0", forHTTPHeaderField: "Authorization")
        request.setValue("true", forHTTPHeaderField: "OCS-APIRequest")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    func follow(_ url: String, from source: String?) throws -> URLRequest {
        let next = authorizedRequest(to: url)
        return try #require(SessionDelegate.redirect(next, from: source.map { URL(string: $0)! }))
    }

    @Test func sameServerKeepsTheLogin() throws {
        let followed = try follow("https://cloud.example.org/remote.php/dav/files/alice/", from: "https://cloud.example.org/remote.php/dav")
        #expect(followed.value(forHTTPHeaderField: "Authorization") == "Basic YWxpY2U6c2VjcmV0")
    }

    @Test func httpsUpgradeOnTheSameHostKeepsTheLogin() throws {
        let followed = try follow("https://cloud.example.org/login", from: "http://cloud.example.org/remote.php/dav")
        #expect(followed.value(forHTTPHeaderField: "Authorization") != nil)
    }

    @Test func anotherHostLosesTheLogin() throws {
        let followed = try follow("https://evil.example.net/collect", from: "https://cloud.example.org/remote.php/dav")
        #expect(followed.value(forHTTPHeaderField: "Authorization") == nil)
        // The rest of the request stays as it was.
        #expect(followed.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(followed.url?.absoluteString == "https://evil.example.net/collect")
    }

    @Test func anotherPortLosesTheLogin() throws {
        let followed = try follow("https://cloud.example.org:8443/next", from: "https://cloud.example.org/remote.php/dav")
        #expect(followed.value(forHTTPHeaderField: "Authorization") == nil)
        // A default port spelled out is the same server as no port.
        let kept = try follow("https://cloud.example.org:443/next", from: "https://cloud.example.org/remote.php/dav")
        #expect(kept.value(forHTTPHeaderField: "Authorization") != nil)
    }

    @Test func aDowngradeToHTTPLosesTheLogin() throws {
        let followed = try follow("http://cloud.example.org/remote.php/dav", from: "https://cloud.example.org/remote.php/dav")
        #expect(followed.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func aSubdomainAndAnotherSchemeAreOtherServers() {
        #expect(
            !SessionDelegate.isSameServer(
                URL(string: "https://cloud.example.org/a")!, URL(string: "https://sub.cloud.example.org/a")!))
        #expect(!SessionDelegate.isSameServer(URL(string: "https://cloud.example.org/a")!, URL(string: "ftp://cloud.example.org/a")!))
        #expect(SessionDelegate.isSameServer(URL(string: "http://127.0.0.1:8089/a")!, URL(string: "http://127.0.0.1:8089/b")!))
        #expect(!SessionDelegate.isSameServer(URL(string: "http://127.0.0.1:8089/a")!, URL(string: "http://127.0.0.1:8090/b")!))
    }

    @Test func aRequestWithoutASourceIsTreatedAsAnotherServer() throws {
        let followed = try follow("https://cloud.example.org/next", from: nil)
        #expect(followed.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func aRedirectWithoutATargetIsNotFollowed() {
        var request = authorizedRequest(to: "https://cloud.example.org/next")
        request.url = nil
        #expect(SessionDelegate.redirect(request, from: URL(string: "https://cloud.example.org/")) == nil)
    }
}
