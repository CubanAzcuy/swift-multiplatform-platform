/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Linux's permissions, and how the other products of this package add their permissions, contracts and streams, as in
// Extensions.apple.swift.
#if os(Linux) || os(macOS)     // macOS only for the tests
#if os(Linux)
import SwiftMultiplatformFoundation
#else
import Foundation
#endif
import SwiftMultiplatformRuntime

/// A permission that a portal is asked for. Both calls wait for the portal.
package protocol LinuxPermission: Sendable {
    /// Whether there is such a thing here to ask about.
    func isThere(_ portals: any PortalConnection) throws -> Bool
    /// Asks: the request's response code.
    func ask(_ portals: any PortalConnection) throws -> UInt32
    /// The status of one that no portal is asked for; nil for one that is asked.
    func unasked(_ media: any MediaEngine) -> PermissionStatus?
}
package extension LinuxPermission {
    func unasked(_ media: any MediaEngine) -> PermissionStatus? { nil }
}

struct CameraPortalPermission: LinuxPermission {
    static var presence: PortalCall { PortalCall.property("Camera", "IsCameraPresent") }
    static func access(token: String) -> PortalCall { PortalCall("Camera", "AccessCamera", [.dict(["handle_token": .string(token)])]) }
    static var remote: PortalCall { PortalCall("Camera", "OpenPipeWireRemote", [.dict([:])]) }

    func isThere(_ portals: any PortalConnection) throws -> Bool { try portals.call(Self.presence).first == .bool(true) }
    func ask(_ portals: any PortalConnection) throws -> UInt32 { try portals.request(Self.access(token: PortalCall.token())).code }
}

package enum LinuxExtensions {
    /// Delivers values until `stop` is set. Runs off the main thread.
    package typealias Stream = @Sendable (any MediaEngine, LinuxStop, (BinaryValue) -> Void) throws -> Void
    private static let lock = NSLock()
    private static var contracts: [String: LinuxContract] = ["camera.takePicture": .takePicture]
    private static var streams: [String: Stream] = [:]
    private static var permissions: [String: any LinuxPermission] = ["camera": CameraPortalPermission()]

    package static func add(_ permission: any LinuxPermission, as name: String) {
        lock.lock(); defer { lock.unlock() }
        permissions[name] = permission
    }
    package static func add(contract id: String, _ contract: LinuxContract) {
        lock.lock(); defer { lock.unlock() }
        contracts[id] = contract
    }
    package static func add(stream id: String, _ stream: @escaping Stream) {
        lock.lock(); defer { lock.unlock() }
        streams[id] = stream
    }
    static func contract(_ id: String) -> LinuxContract? {
        lock.lock(); defer { lock.unlock() }
        return contracts[id]
    }
    static func stream(_ id: String) -> Stream? {
        lock.lock(); defer { lock.unlock() }
        return streams[id]
    }
    static func permission(_ name: String) -> (any LinuxPermission)? {
        lock.lock(); defer { lock.unlock() }
        return permissions[name]
    }
}
#endif
