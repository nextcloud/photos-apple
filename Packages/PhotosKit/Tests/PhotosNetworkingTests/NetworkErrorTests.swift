// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import PhotosNetworking

struct NetworkErrorTests {
    @Test func successStatusesHaveNoError() {
        for status in [200, 201, 204, 207, 299] {
            #expect(NetworkError.from(status: status, data: Data()) == nil)
        }
    }

    /// A redirect that reaches a caller was not followed (a target without a URL, or another server): not a success.
    @Test func redirectsThatWereNotFollowedAreErrors() {
        for status in [300, 301, 302, 303, 304, 307, 308] {
            #expect(NetworkError.from(status: status, data: Data()) == .http(status: status, message: nil))
            #expect(NetworkError.from(status: status, data: Data())?.isTransient == false)
        }
    }

    @Test func knownFailuresMapToSpecificErrors() {
        #expect(NetworkError.from(status: 401, data: Data()) == .unauthorized)
        #expect(NetworkError.from(status: 403, data: Data()) == .forbidden(message: nil))
        #expect(NetworkError.from(status: 404, data: Data()) == .notFound)
        #expect(NetworkError.from(status: 409, data: Data()) == .conflict)
        #expect(NetworkError.from(status: 412, data: Data()) == .preconditionFailed)
        #expect(NetworkError.from(status: 423, data: Data()) == .locked)
        #expect(NetworkError.from(status: 429, data: Data()) == .rateLimited)
        #expect(NetworkError.from(status: 503, data: Data()) == .maintenance)
        #expect(NetworkError.from(status: 507, data: Data()) == .insufficientStorage)
        #expect(NetworkError.from(status: 500, data: Data())?.isTransient == true)
    }
}
