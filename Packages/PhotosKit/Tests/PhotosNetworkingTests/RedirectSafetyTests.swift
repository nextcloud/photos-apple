// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Synchronization
import Testing

@testable import PhotosNetworking

/// A redirect takes nothing of the account (login, Recognize key, bodies, photos) to a server the user did not enter, and
/// a redirect within the user's own server works (SPEC §8).
@Suite(.timeLimit(.minutes(1))) struct RedirectSafetyTests {
    static let login = "Basic YWxpY2U6c2VjcmV0"

    static func request(_ url: String, method: String = "GET", body: String? = nil, withLogin: Bool = true) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = method
        request.httpBody = body.map { Data($0.utf8) }
        if withLogin {
            request.setValue(login, forHTTPHeaderField: "Authorization")
            request.setValue("recognize-key", forHTTPHeaderField: "X-Recognize-Api-Key")
        }
        return request
    }

    /// What follows a redirect, given that `URLSession` proposes the new request without the login.
    static func follow(_ target: String, from source: String, original: URLRequest? = nil, status: Int = 302) -> URLRequest? {
        SessionDelegate.redirect(
            request(target, withLogin: false), from: URL(string: source), status: status, original: original ?? request(source))
    }

    @Test(arguments: [
        ("https://cloud.example.org/remote.php/dav", "https://cloud.example.org/remote.php/dav/files/alice/"),
        ("https://cloud.example.org/a", "https://CLOUD.example.org:443/b"),
        ("http://cloud.example.org/a", "https://cloud.example.org/a"),
        ("http://127.0.0.1:8089/a", "http://127.0.0.1:8089/b"),
    ])
    func theSameServerGetsTheLoginAgain(source: String, target: String) throws {
        let followed = try #require(Self.follow(target, from: source))
        #expect(followed.value(forHTTPHeaderField: "Authorization") == Self.login)
        #expect(followed.value(forHTTPHeaderField: "X-Recognize-Api-Key") == "recognize-key")
    }

    @Test(arguments: [
        ("https://cloud.example.org/a", "https://evil.example.net/a"),
        ("https://cloud.example.org/a", "https://sub.cloud.example.org/a"),
        ("https://cloud.example.org/a", "https://cloud.example.org:8443/a"),
        ("https://cloud.example.org/a", "http://cloud.example.org/a"),
        ("https://cloud.example.org/a", "ftp://cloud.example.org/a"),
        ("http://127.0.0.1:8089/a", "http://127.0.0.1:8090/a"),
    ])
    func anotherServerGetsNothingOfTheAccount(source: String, target: String) {
        #expect(Self.follow(target, from: source) == nil)
        // The remote wipe check: no login header, the app password is in the body (which a 302 drops from the proposal).
        let wipe = Self.request(source, method: "POST", body: "token=app-password", withLogin: false)
        #expect(Self.follow(target, from: source, original: wipe) == nil)
        #expect(Self.follow(target, from: source, original: wipe, status: 308) == nil)
        // A file upload or a WebSocket.
        let plain = Self.request(target, withLogin: false)
        #expect(SessionDelegate.redirect(plain, from: URL(string: source), original: plain, sendsAccountData: true) == nil)
    }

    /// The login screen's look at `status.php` has nothing of an account: it follows to another server, never out of https.
    @Test func aRequestWithoutAccountDataIsFollowedButNotToPlainHTTP() {
        let plain = Self.request("https://example.org/status.php", withLogin: false)
        #expect(Self.follow("https://cloud.example.org/status.php", from: "https://example.org/status.php", original: plain) != nil)
        #expect(Self.follow("http://cloud.example.org/status.php", from: "https://example.org/status.php", original: plain) == nil)
        #expect(Self.follow("file:///etc/passwd", from: "http://example.org/status.php", original: plain) == nil)
    }

    @Test func aRedirectWithoutSourceOrTargetIsNotFollowed() {
        var request = Self.request("https://cloud.example.org/next")
        #expect(SessionDelegate.redirect(request, from: nil, original: nil) == nil)
        request.url = nil
        #expect(SessionDelegate.redirect(request, from: URL(string: "https://cloud.example.org/"), original: nil) == nil)
    }

    // MARK: With a real URLSession

    static func client() -> HTTPClient {
        HTTPClient(trustStore: TrustStore(directory: nil), configuration: .ephemeral)
    }

    static let headers = ["Authorization": login, "X-Recognize-Api-Key": "recognize-key"]

    @Test(arguments: [301, 302, 307, 308], ["GET", "PROPFIND", "POST"])
    func aRedirectWithinTheServerWorks(status: Int, method: String) async throws {
        let server = try LocalHTTPServer()
        let port = try await server.start()
        defer { server.stop() }
        let body = method == "GET" ? nil : Data("body".utf8)
        let url = URL(string: "http://127.0.0.1:\(port)/redirect/\(status)/\(port)/final")!
        let answer = try await Self.client().send(HTTPRequest(method: method, url: url, headers: Self.headers, body: body))
        #expect(answer.status == 200)
        let last = try #require(server.requests.withLock { $0.last })
        #expect(last.path == "/final")
        #expect(last.method == method)
        #expect(last.headers["authorization"] == Self.login)
        #expect(last.headers["x-recognize-api-key"] == "recognize-key")
        #expect(last.body == body ?? Data())
    }

    @Test(arguments: [301, 302, 303, 307, 308])
    func anotherServerIsNeverAsked(status: Int) async throws {
        let (server, other) = (try LocalHTTPServer(), try LocalHTTPServer())
        let (port, otherPort) = (try await server.start(), try await other.start())
        defer {
            server.stop()
            other.stop()
        }
        let refused = NetworkError.redirected(to: "http://127.0.0.1:\(otherPort)")
        let url = URL(string: "http://127.0.0.1:\(port)/redirect/\(status)/\(otherPort)/collect")!
        let client = Self.client()
        await #expect(throws: refused) { try await client.send(HTTPRequest(url: url, headers: Self.headers)) }
        await #expect(throws: refused) { try await client.download(HTTPRequest(url: url, headers: Self.headers)) }
        let file = FileManager.default.temporaryDirectory.appending(path: "redirect-\(UUID().uuidString)")
        try Data("photo".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        // Without a login header too: the file itself must not go there.
        await #expect(throws: refused) { try await client.upload(HTTPRequest(method: "PUT", url: url), fromFile: file) }

        let connection = ServerConnection(
            serverURL: URL(string: "http://127.0.0.1:\(port)/redirect/\(status)/\(otherPort)")!, userId: "alice", loginName: "alice",
            appPassword: "app-password", userAgent: "tests")
        let account = AccountAPI(ocs: OCSClient(http: client, connection: connection))
        await #expect(throws: refused) { try await account.remoteWipeRequested() }
        await #expect(throws: refused) { try await account.confirmRemoteWipe() }
        #expect(other.requests.withLock { $0 }.isEmpty)
    }

    // MARK: Background uploads

    /// The system's background session follows redirects by itself, so the address is asked before the file is handed over.
    @Test func aBackgroundUploadIsNotHandedOverWhenTheServerRedirectsElsewhere() async throws {
        let (server, other) = (try LocalHTTPServer(), try LocalHTTPServer())
        let (port, otherPort) = (try await server.start(), try await other.start())
        defer {
            server.stop()
            other.stop()
        }
        let redirects = BackgroundRedirectGuard(http: Self.client())
        func upload(to path: String) -> HTTPRequest {
            HTTPRequest(method: "PUT", url: URL(string: "http://127.0.0.1:\(port)\(path)")!, headers: Self.headers)
        }
        await #expect(throws: NetworkError.redirected(to: "http://127.0.0.1:\(otherPort)")) {
            try await redirects.checked(upload(to: "/redirect/308/\(otherPort)/collect"))
        }
        #expect(other.requests.withLock { $0 }.isEmpty)

        // Within the server: the upload starts at the final address, where it arrives with its login.
        let moved = try await redirects.checked(upload(to: "/redirect/308/\(port)/final"))
        #expect(moved.url.path() == "/final")
        #expect(moved.method == "PUT")
        #expect(moved.headers["Authorization"] == Self.login)
        #expect(moved.headers["X-Recognize-Api-Key"] == nil)

        // No redirect: asked once, then trusted for a while.
        let before = server.requests.withLock { $0.count }
        for name in ["a", "b", "c"] { #expect(try await redirects.checked(upload(to: "/\(name)")).url.path() == "/\(name)") }
        #expect(server.requests.withLock { $0.count } == before + 1)
        let later = Date().addingTimeInterval(BackgroundRedirectGuard.validity + 1)
        _ = try await redirects.checked(upload(to: "/d"), now: later)
        #expect(server.requests.withLock { $0.count } == before + 2)
    }

    /// An answer from another server (the redirect appeared after the check) does not count as an upload.
    @Test func anAnswerOfAnotherServerIsNoUpload() throws {
        let trust = SessionDelegate(trustStore: TrustStore(directory: nil), clientCredentials: nil)
        func event(_ answered: String) throws -> BackgroundUploadEvent {
            let response = try #require(
                HTTPURLResponse(url: URL(string: answered)!, statusCode: 201, httpVersion: nil, headerFields: nil))
            return BackgroundSessionDelegate.event(
                jobId: "1", response: response, body: Data(), error: nil, url: URL(string: "https://cloud.example.org/a.jpg"), trust: trust)
        }
        #expect(try event("https://evil.example.net/a.jpg").error == .redirected(to: "https://evil.example.net"))
        #expect(try event("https://cloud.example.org/a.jpg").response?.status == 201)
    }
}
