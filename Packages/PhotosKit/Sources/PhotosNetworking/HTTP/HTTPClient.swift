// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Synchronization

/// Provides a client certificate identity for mTLS, per host.
public typealias ClientCredentialProvider = @Sendable (_ host: String) -> URLCredential?

/// The app's HTTP transport: one `URLSession` with the app's trust and client certificate handling.
public final class HTTPClient: Sendable {
    public let session: URLSession
    public let trustStore: TrustStore
    private let delegate: SessionDelegate

    public init(
        trustStore: TrustStore,
        clientCredentials: ClientCredentialProvider? = nil,
        configuration: URLSessionConfiguration = HTTPClient.defaultConfiguration()
    ) {
        self.trustStore = trustStore
        let delegate = SessionDelegate(trustStore: trustStore, clientCredentials: clientCredentials)
        self.delegate = delegate
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    public static func defaultConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        return configuration
    }

    /// Sends a request; one with a `retry` policy is sent again after a transient failure.
    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard let retry = request.retry else { return try await sendOnce(request) }
        return try await retry.run { try await self.sendOnce(request) }
    }

    private func sendOnce(_ request: HTTPRequest) async throws -> HTTPResponse {
        do {
            let (data, response) = try await session.data(for: request.urlRequest)
            delegate.didReceiveResponse(from: request.url)
            return try Self.answer(response, data: data)
        } catch {
            throw mapError(error, url: request.url)
        }
    }

    /// Downloads to a file in the temporary directory, returning its location (the caller moves it).
    public func download(_ request: HTTPRequest) async throws -> (URL, HTTPResponse) {
        do {
            let (location, response) = try await session.download(for: request.urlRequest)
            delegate.didReceiveResponse(from: request.url)
            let answer = try Self.answer(response, data: Data())
            // A folder the app empties at launch: a caller that was ended before it moved the file leaves it behind.
            let folder = FileManager.default.temporaryDirectory.appending(path: "Downloads", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appending(path: UUID().uuidString)
            try FileManager.default.moveItem(at: location, to: target)
            return (target, answer)
        } catch let error as NetworkError {
            throw error
        } catch {
            throw mapError(error, url: request.url)
        }
    }

    /// Uploads a file from disk; with a `retry` policy the whole file is sent again after a transient failure.
    public func upload(_ request: HTTPRequest, fromFile file: URL) async throws -> HTTPResponse {
        guard let retry = request.retry else { return try await uploadOnce(request, fromFile: file) }
        return try await retry.run { try await self.uploadOnce(request, fromFile: file) }
    }

    private func uploadOnce(_ request: HTTPRequest, fromFile file: URL) async throws -> HTTPResponse {
        do {
            let (data, response) = try await session.upload(for: request.urlRequest, fromFile: file)
            delegate.didReceiveResponse(from: request.url)
            return try Self.answer(response, data: data)
        } catch {
            throw mapError(error, url: request.url)
        }
    }

    /// The answer, or the error for a redirect the delegate did not follow.
    static func answer(_ response: URLResponse, data: Data) throws -> HTTPResponse {
        let answer = makeResponse(response, data: data)
        if let address = SessionDelegate.refusedRedirect(status: answer.status, headers: answer.headers, url: answer.url) {
            throw NetworkError.redirected(to: address)
        }
        return answer
    }

    static func makeResponse(_ response: URLResponse, data: Data) -> HTTPResponse {
        guard let http = response as? HTTPURLResponse else { return HTTPResponse(status: 0, data: data, url: response.url) }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String { headers[key.lowercased()] = value }
        }
        return HTTPResponse(status: http.statusCode, headers: headers, data: data, url: http.url)
    }

    func mapError(_ error: any Error, url: URL) -> NetworkError {
        delegate.networkError(for: error, url: url)
    }

    /// The certificate this client refused for a host, as long as the host has not presented an acceptable one since:
    /// the server's certificate changed (or the user's trust in it was removed). `nil` when the host is trusted.
    public func rejectedCertificate(for host: String) -> Data? {
        guard delegate.isRejected(host) else { return nil }
        return trustStore.lastFailure(for: host)
    }
}

final class SessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let trustStore: TrustStore
    let clientCredentials: ClientCredentialProvider?
    /// Hosts whose certificate was refused, with the time of the last refusal. An entry stays until the host presents
    /// a certificate that is accepted: one refusal cancels every task that shares the connection (HTTP/2), and each of
    /// them has to report the certificate, not a plain cancellation.
    private let rejectedHosts = Mutex<[String: Date]>([:])
    /// How long after a refusal a cancelled task of that host counts as cancelled by it.
    static let rejectionWindow: TimeInterval = 30

    init(trustStore: TrustStore, clientCredentials: ClientCredentialProvider?) {
        self.trustStore = trustStore
        self.clientCredentials = clientCredentials
    }

    /// The host's certificate was refused and it has not presented an acceptable one since.
    func isRejected(_ host: String) -> Bool {
        rejectedHosts.withLock { $0[host.lowercased()] != nil }
    }

    /// A task of this host that ended as "cancelled" just now was cancelled by a refused certificate. The mark is not
    /// used up: every task on the connection asks.
    func didRejectTrust(for host: String, now: Date = Date()) -> Bool {
        rejectedHosts.withLock { hosts in
            guard let rejected = hosts[host.lowercased()] else { return false }
            return now.timeIntervalSince(rejected) <= Self.rejectionWindow
        }
    }

    /// A request to this URL got an answer over TLS: the connection it used presented an acceptable certificate (a request
    /// on a connection that was already open asks no new trust question). That ends a refusal of the host, so the "certificate
    /// changed" state does not stay while requests go through.
    func didReceiveResponse(from url: URL) {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return }
        rejectedHosts.withLock { hosts in
            if hosts[host] != nil { hosts[host] = nil }
        }
    }

    /// Evaluates a server's certificate and remembers the outcome for its host.
    func accepts(_ trust: SecTrust, host: String, now: Date = Date()) -> Bool {
        let accepted = trustStore.evaluate(trust, host: host)
        rejectedHosts.withLock { $0[host.lowercased()] = accepted ? nil : now }
        return accepted
    }

    /// Maps a failure of a task of this delegate's session to a `NetworkError`.
    func networkError(for error: any Error, url: URL) -> NetworkError {
        if let error = error as? NetworkError { return error }
        let host = url.host() ?? ""
        guard let urlError = error as? URLError else {
            return .transport(code: (error as NSError).code, message: error.localizedDescription)
        }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return .offline
        case .timedOut: return .timedOut
        case .cancelled:
            if let certificate = trustStore.lastFailure(for: host), didRejectTrust(for: host) {
                return .untrustedCertificate(host: host, certificate: certificate)
            }
            return .cancelled
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
            .serverCertificateNotYetValid, .secureConnectionFailed:
            return .untrustedCertificate(host: host, certificate: trustStore.lastFailure(for: host))
        case .clientCertificateRequired, .clientCertificateRejected:
            return .clientCertificateRequired(host: host)
        default:
            return .transport(code: urlError.errorCode, message: urlError.localizedDescription)
        }
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        handle(challenge)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        handle(challenge)
    }

    /// Follows a redirect only where the account's data may go (`redirect`, SPEC §8).
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let original = task.originalRequest
        // A WebSocket sends the login as messages, an upload task its file: neither shows in the request.
        let sendsMore = task is URLSessionWebSocketTask || task is URLSessionUploadTask
        completionHandler(
            Self.redirect(
                request, from: response.url ?? original?.url, status: response.statusCode, original: original, sendsAccountData: sendsMore))
    }

    /// The request to follow a redirect with; nil: not followed, the caller gets the 3xx answer (`HTTPClient` turns it
    /// into `NetworkError.redirected`).
    ///
    /// Within the server the user entered (the same host and port, over the same scheme or upgraded from `http` to
    /// `https`) the request is sent on as it was: `URLSession` drops the `Authorization` header on every redirect, also
    /// on the same host, and turns a redirected POST into a GET; both are put back. To another server, or from `https`
    /// to `http`, nothing that belongs to the account is sent: not the login, not the Recognize key, not a body (the
    /// remote wipe check has the app password in it, an upload is a photo). Only a request without any of those (the
    /// login screen's look at `status.php`) is followed elsewhere, and never to an unencrypted address from `https`.
    static func redirect(
        _ request: URLRequest, from source: URL?, status: Int = 302, original: URLRequest?, sendsAccountData: Bool = false
    ) -> URLRequest? {
        guard let target = request.url, let source else { return nil }
        var next = request
        if isSameServer(source, target) {
            for header in credentialHeaders where next.value(forHTTPHeaderField: header) == nil {
                next.setValue(original?.value(forHTTPHeaderField: header), forHTTPHeaderField: header)
            }
            if status == 301 || status == 302, let original, let method = original.httpMethod, method != next.httpMethod {
                next.httpMethod = method
                next.httpBody = original.httpBody
                next.setValue(original.value(forHTTPHeaderField: "Content-Type"), forHTTPHeaderField: "Content-Type")
            }
            return next
        }
        guard !sendsAccountData, ![request, original].contains(where: { $0.map(carriesAccountData) ?? false }) else { return nil }
        let isEncrypted = target.scheme?.lowercased() == "https"
        guard isEncrypted || (target.scheme?.lowercased() == "http" && source.scheme?.lowercased() == "http") else { return nil }
        return next
    }

    static func carriesAccountData(_ request: URLRequest) -> Bool {
        credentialHeaders.contains { request.value(forHTTPHeaderField: $0) != nil } || request.httpBody?.isEmpty == false
            || request.httpBodyStream != nil
    }

    /// Headers that carry the account's credentials to its own server (pre-emptive Basic auth in `ServerConnection`,
    /// the Recognize API key added by `AccountServices`).
    static let credentialHeaders = ["Authorization", recognizeKeyHeader]
    static let recognizeKeyHeader = "X-Recognize-Api-Key"

    /// Where a redirect that was not followed points, e.g. `https://other.example.org`; nil for any other answer.
    static func refusedRedirect(status: Int, headers: [String: String], url: URL?) -> String? {
        guard [301, 302, 303, 307, 308].contains(status), let location = headers["location"],
            let target = URL(string: location, relativeTo: url)?.absoluteURL
        else { return nil }
        return address(of: target)
    }

    /// Scheme, host and port of a URL, as an error message names a server.
    static func address(of url: URL) -> String {
        var components = URLComponents()
        components.scheme = url.scheme
        components.host = url.host()
        components.port = url.port
        return components.string ?? url.host() ?? ""
    }

    static func isSameServer(_ first: URL, _ second: URL) -> Bool {
        guard let firstHost = first.host()?.lowercased(), let secondHost = second.host()?.lowercased(), firstHost == secondHost else {
            return false
        }
        // A WebSocket's handshake is an HTTP request on the same port.
        let schemes = ["ws": "http", "wss": "https"]
        let firstScheme = first.scheme?.lowercased() ?? ""
        let secondScheme = second.scheme?.lowercased() ?? ""
        let from = schemes[firstScheme] ?? firstScheme
        let to = schemes[secondScheme] ?? secondScheme
        let firstPort = effectivePort(first)
        let secondPort = effectivePort(second)
        if from == to { return firstPort == secondPort }
        // The usual upgrade to https (port 80 → 443, or the same custom port on both) is the same server.
        if from == "http" && to == "https" {
            return firstPort == secondPort || (firstPort == 80 && secondPort == 443)
        }
        return false
    }

    static func effectivePort(_ url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https", "wss": return 443
        case "http", "ws": return 80
        default: return nil
        }
    }

    func handle(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust:
            guard let trust = space.serverTrust else { return (.performDefaultHandling, nil) }
            if accepts(trust, host: space.host) {
                return (.useCredential, URLCredential(trust: trust))
            }
            return (.cancelAuthenticationChallenge, nil)
        case NSURLAuthenticationMethodClientCertificate:
            if let credential = clientCredentials?(space.host) { return (.useCredential, credential) }
            return (.performDefaultHandling, nil)
        default:
            // Basic auth is always sent pre-emptively; never answer a 401 challenge with stored credentials.
            return (.performDefaultHandling, nil)
        }
    }
}
