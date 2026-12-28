// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Network
import Synchronization

/// A small HTTP/1.1 server on the loopback interface, for what only a real `URLSession` transfer shows (redirects).
/// `/redirect/<status>/<port>/<rest>` redirects to `/<rest>` on that port; everything else is answered with 200.
final class LocalHTTPServer: Sendable {
    struct Request: Sendable, Equatable {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
    }

    let requests = Mutex<[Request]>([])
    private let listener: NWListener
    private let queue = DispatchQueue(label: "local-http-server")

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            receive(connection, buffer: Data())
        }
        let (states, continuation) = AsyncStream.makeStream(of: NWListener.State.self)
        listener.stateUpdateHandler = { continuation.yield($0) }
        listener.start(queue: queue)
        for await state in states {
            switch state {
            case .ready: return listener.port?.rawValue ?? 0
            case .failed(let error): throw error
            default: continue
            }
        }
        return 0
    }

    func stop() { listener.cancel() }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [self] data, _, isComplete, error in
            var buffer = buffer
            buffer.append(data ?? Data())
            if let request = Self.parse(buffer) {
                requests.withLock { $0.append(request) }
                connection.send(
                    content: Self.answer(to: request), completion: .contentProcessed { _ in connection.cancel() })
            } else if error == nil, !isComplete {
                receive(connection, buffer: buffer)
            }
        }
    }

    private static func parse(_ data: Data) -> Request? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 { headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces) }
        }
        let body = data[end.upperBound...]
        guard body.count >= Int(headers["content-length"] ?? "0") ?? 0 else { return nil }
        return Request(method: String(first[0]), path: String(first[1]), headers: headers, body: Data(body))
    }

    private static func answer(to request: Request) -> Data {
        let parts = request.path.split(separator: "/", maxSplits: 3)
        guard parts.first == "redirect", parts.count == 4 else {
            return Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        }
        let location = "http://127.0.0.1:\(parts[2])/\(parts[3])"
        return Data("HTTP/1.1 \(parts[1]) Moved\r\nLocation: \(location)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
    }
}
