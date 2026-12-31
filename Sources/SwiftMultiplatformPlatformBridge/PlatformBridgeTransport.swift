/*
 * Copyright 2026 The Android Open Source Project
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
// The one way across to the platform. Kotlin's half is dev.swiftmultiplatform.platform in the Android host.
#if os(Android) || os(Linux)
import SwiftMultiplatformFoundation
#else
import Foundation
#endif
import SwiftMultiplatformRuntime

/// What a platform implements. Payloads are `BinaryCoder` bytes. Calls may come from any thread.
public protocol PlatformBridgeTransport: AnyObject, Sendable {
    // Launchers of other activities, safe against the death of the process.
    func registerLauncher(key: String, contractId: String)
    func unregisterLauncher(key: String)
    func launchExternal(key: String, contractId: String, inputPayload: [UInt8])
    // Calls with one answer.
    func invokeCapability(requestId: Int64, capabilityId: String, payload: [UInt8])
    func cancelCapability(requestId: Int64)
    // Streams of events.
    func subscribeStream(subscriptionId: Int64, streamId: String, configPayload: [UInt8])
    func unsubscribeStream(subscriptionId: Int64)
}

/// Why the platform could not do something. `unsupported`: there is no such thing here.
public struct PlatformError: Error, Equatable, Sendable {
    public let code: String, message: String
    public init(code: String, message: String = "") { self.code = code; self.message = message }
    public static let unsupported = PlatformError(code: "unsupported", message: "Not available on this platform")
}

/// The bridge of the app: the platform sets `transport`, and hands its answers to the three parts.
public final class PlatformBridge: @unchecked Sendable {
    /// The app's bridge. On Apple and Linux it has its transport at once; the Android host sets one when its activity is made.
    public static let shared: PlatformBridge = {
        let bridge = PlatformBridge()
        #if canImport(Darwin)
        bridge.transport = ApplePlatformTransport(bridge: bridge)
        #elseif os(Linux)
        bridge.transport = LinuxPlatformTransport(bridge: bridge, services: .desktop)
        #endif
        return bridge
    }()
    /// Call when the app starts, if a tap on a notification may be what starts it: Apple only tells an app that listens by
    /// then. The bridge is also there without this, from its first use.
    public static func start() { _ = shared }
    private let lock = NSLock()
    private var current: PlatformBridgeTransport?
    /// How many `KeepScreenOn` are shown.
    @MainActor var screenHolders = 0
    public var transport: PlatformBridgeTransport? {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }
    public private(set) lazy var launchers = PlatformLauncherRegistry(self)
    public private(set) lazy var capabilities = PlatformCapabilityBus(self)
    public private(set) lazy var streams = PlatformStreamHub(self)

    public init(transport: PlatformBridgeTransport? = nil) {
        current = transport
        _ = launchers; _ = capabilities; _ = streams     // made now: lazy is not safe from two threads
    }
}

/// What `work` gave or threw, written as Kotlin writes an answer.
func platformPayload(_ work: @MainActor () async throws -> BinaryValue) async -> [UInt8] {
    let payload: BinaryValue
    do { payload = .map(["value": try await work()]) }
    catch let error as PlatformError { payload = .map(["errorCode": .string(error.code), "errorMessage": .string(error.message)]) }
    catch {
        #if canImport(Darwin)
        let message = error.localizedDescription
        #else
        let message = String(describing: error)
        #endif
        payload = .map(["errorCode": .string("failed"), "errorMessage": .string(message)])
    }
    return payload.encoded()
}

/// `{ value, errorCode, errorMessage }`, as Kotlin writes an answer.
func platformAnswer(_ payload: [UInt8]) -> Result<BinaryValue, PlatformError> {
    guard case let .map(map)? = BinaryValue.decode(payload) else {
        return .failure(PlatformError(code: "protocol", message: "Unreadable answer"))
    }
    if case let .string(code)? = map["errorCode"] {
        var message = ""
        if case let .string(text)? = map["errorMessage"] { message = text }
        return .failure(PlatformError(code: code, message: message))
    }
    return .success(map["value"] ?? .null)
}
