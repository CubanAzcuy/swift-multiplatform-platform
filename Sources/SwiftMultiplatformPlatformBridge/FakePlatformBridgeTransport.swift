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
// For tests: the transport writes down what it was asked, and the test answers.
#if os(Android) || os(Linux)
import SwiftMultiplatformFoundation
#else
import Foundation
#endif
import SwiftMultiplatformRuntime

public final class FakePlatformBridgeTransport: PlatformBridgeTransport, @unchecked Sendable {
    public enum Call: Equatable {
        case register(String, String), unregister(String)
        case launch(String, String, BinaryValue)
        case invoke(Int64, String, BinaryValue), cancel(Int64)
        case subscribe(Int64, String), unsubscribe(Int64)
    }
    private let lock = NSLock()
    private var made: [Call] = []
    public var calls: [Call] { lock.lock(); defer { lock.unlock() }; return made }
    public init() {}
    private func record(_ call: Call) { lock.lock(); made.append(call); lock.unlock() }
    private func value(_ bytes: [UInt8]) -> BinaryValue { BinaryValue.decode(bytes) ?? .null }

    public func registerLauncher(key: String, contractId: String) { record(.register(key, contractId)) }
    public func unregisterLauncher(key: String) { record(.unregister(key)) }
    public func launchExternal(key: String, contractId: String, inputPayload: [UInt8]) {
        record(.launch(key, contractId, value(inputPayload)))
    }
    public func invokeCapability(requestId: Int64, capabilityId: String, payload: [UInt8]) {
        record(.invoke(requestId, capabilityId, value(payload)))
    }
    public func cancelCapability(requestId: Int64) { record(.cancel(requestId)) }
    public func subscribeStream(subscriptionId: Int64, streamId: String, configPayload: [UInt8]) {
        record(.subscribe(subscriptionId, streamId))
    }
    public func unsubscribeStream(subscriptionId: Int64) { record(.unsubscribe(subscriptionId)) }

    /// An answer as Kotlin writes it.
    public static func answer(_ value: BinaryValue) -> [UInt8] { BinaryValue.map(["value": value]).encoded() }
    public static func failure(_ code: String, _ message: String = "") -> [UInt8] {
        BinaryValue.map(["errorCode": .string(code), "errorMessage": .string(message)]).encoded()
    }
}
