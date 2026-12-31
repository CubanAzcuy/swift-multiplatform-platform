/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// How the other products of this package join Apple's transport, so that this one refers to no API of theirs. They register
// when the app first names something of theirs: Swift runs nothing of a module by itself.
#if canImport(Darwin)
import Foundation
import SwiftMultiplatformRuntime

/// What the transport offers to a product that joins it.
package protocol AppleHost: AnyObject {
    func requireUsageText(_ keys: String...) throws
    @MainActor func request(_ name: String) async throws -> PermissionStatus
    /// Opens the camera for what `kind` makes. True when the file of `uri` was written.
    @MainActor func capture(to uri: String, _ kind: any CaptureKind) async throws -> Bool
}

/// A permission of another product.
package protocol ApplePermission: Sendable {
    @MainActor func status(_ host: any AppleHost) -> PermissionStatus
    /// Called while the status is "denied": the system can still ask.
    @MainActor func request(_ host: any AppleHost) async throws
}

package enum AppleExtensions {
    package typealias Contract = @MainActor (any AppleHost, BinaryValue) async throws -> BinaryValue
    private static let lock = NSLock()
    private static var permissions: [String: any ApplePermission] = [:]
    private static var contracts: [String: Contract] = [:]

    package static func add(_ permission: any ApplePermission, as name: String) {
        lock.lock(); defer { lock.unlock() }
        permissions[name] = permission
    }
    package static func add(contract id: String, _ run: @escaping Contract) {
        lock.lock(); defer { lock.unlock() }
        contracts[id] = run
    }
    static func permission(_ name: String) -> (any ApplePermission)? {
        lock.lock(); defer { lock.unlock() }
        return permissions[name]
    }
    static func contract(_ id: String) -> Contract? {
        lock.lock(); defer { lock.unlock() }
        return contracts[id]
    }
}
#endif
