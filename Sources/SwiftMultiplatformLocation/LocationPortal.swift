/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// The location permission on Linux: a session of the location portal is started, which asks the user, and closed again.
#if os(Linux) || os(macOS)     // macOS only for the tests
import SwiftMultiplatformPlatformBridge

struct LocationPortalPermission: LinuxPermission {
    static let added: Void = register()
    private static func register() {
        // A desktop's programs have no background to speak of: "always" is the same question.
        LinuxExtensions.add(LocationPortalPermission(), as: "locationWhenInUse")
        LinuxExtensions.add(LocationPortalPermission(), as: "locationAlways")
    }

    static var version: PortalCall { PortalCall.property("Location", "version") }
    /// Accuracy 5 is the exact place.
    static func createSession(token: String) -> PortalCall {
        PortalCall("Location", "CreateSession", [.dict(["session_handle_token": .string(token), "accuracy": .uint32(5)])])
    }
    static func start(session: String, token: String) -> PortalCall {
        PortalCall("Location", "Start", [.path(session), .string(""), .dict(["handle_token": .string(token)])])
    }
    static func close(session: String) -> PortalCall { PortalCall("Session", "Close", [], path: session) }

    func isThere(_ portals: any PortalConnection) throws -> Bool { !(try portals.call(Self.version)).isEmpty }
    func ask(_ portals: any PortalConnection) throws -> UInt32 {
        guard case let .path(session)? = try portals.call(Self.createSession(token: PortalCall.token())).first else {
            throw PlatformError(code: "protocol", message: "No location session")
        }
        defer { _ = try? portals.call(Self.close(session: session)) }
        return try portals.request(Self.start(session: session, token: PortalCall.token())).code
    }
}
#endif
