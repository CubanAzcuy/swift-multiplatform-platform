/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Apple's half of the bridge: iPhone, iPad, Mac (Catalyst and AppKit) and Apple TV. Kotlin's half is dev.swiftmultiplatform.platform.
#if canImport(Darwin)
import Foundation
import SwiftMultiplatformRuntime

/// The transport of Apple's platforms. `PlatformBridge.shared` has it without the app doing anything.
final class ApplePlatformTransport: PlatformBridgeTransport, AppleHost, @unchecked Sendable {
    typealias Call = @MainActor (BinaryValue) async throws -> BinaryValue
    /// Sends events until the block it returns is run.
    typealias Events = @MainActor (BinaryValue, @escaping @MainActor (BinaryValue) -> Void) -> @MainActor () -> Void

    weak var bridge: PlatformBridge?
    /// What Info.plist says; tests give their own.
    let info: (String) -> Any?
    // Filled by `init`, and only read afterwards.
    var contracts: [String: Call] = [:]
    var capabilities: [String: Call] = [:]
    var events: [String: Events] = [:]
    // Used on the main thread only.
    private var tasks: [Int64: Task<Void, Never>] = [:]
    private var subscriptions: [Int64: @MainActor () -> Void] = [:]

    init(bridge: PlatformBridge, info: @escaping (String) -> Any? = { Bundle.main.object(forInfoDictionaryKey: $0) }) {
        self.bridge = bridge
        self.info = info
        addPermissions()
        addPickers()
        addCamera()
        addNotifications()
        addServices()
        capabilities["platform.isAvailable"] = { [unowned self] input in
            let id = input.appleString ?? ""
            return .bool((launcher(id) != nil || capabilities[id] != nil) && !Self.missing.contains(id))
        }
    }

    /// Calls that are there only to say that this platform can't.
    static var missing: Set<String> {
        #if os(tvOS)
        ["share.text", "notifications.post"]
        #else
        []
        #endif
    }

    /// The system ends an app that asks for something without saying why in Info.plist. Better an error that names the key.
    func requireUsageText(_ keys: String...) throws {
        for key in keys where (info(key) as? String)?.isEmpty != false {
            let message = "Info.plist has no \(key). Add it with a sentence that says why the app needs this."
            print("PlatformBridge: \(message)")
            throw PlatformError(code: "missingUsageText", message: message)
        }
    }

    /// Calls arrive from any thread and are run on the main one, in their order.
    private func onMain(_ run: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { run() } }
    }
    private static func answer(_ work: @MainActor () async throws -> BinaryValue) async -> [UInt8] {
        let payload: BinaryValue
        do { payload = .map(["value": try await work()]) }
        catch let error as PlatformError { payload = .map(["errorCode": .string(error.code), "errorMessage": .string(error.message)]) }
        catch { payload = .map(["errorCode": .string("failed"), "errorMessage": .string(error.localizedDescription)]) }
        return payload.encoded()
    }

    /// The transport's own, else one that another product added.
    private func launcher(_ id: String) -> Call? {
        if let own = contracts[id] { return own }
        guard let added = AppleExtensions.contract(id) else { return nil }
        return { input in try await added(self, input) }
    }

    // Nothing to keep here: Apple does not end an app's process while its own picker is up.
    func registerLauncher(key: String, contractId: String) {}
    func unregisterLauncher(key: String) {}

    func launchExternal(key: String, contractId: String, inputPayload: [UInt8]) {
        onMain { [self] in
            let contract = launcher(contractId)
            let input = BinaryValue.decode(inputPayload) ?? .null
            Task { @MainActor [weak self] in
                let payload = await Self.answer {
                    guard let contract else { throw PlatformError(code: "unsupported", message: "No launcher for \(contractId)") }
                    return try await contract(input)
                }
                self?.bridge?.launchers.deliver(key: key, payload: payload)
            }
        }
    }

    func invokeCapability(requestId: Int64, capabilityId: String, payload: [UInt8]) {
        onMain { [self] in
            let call = capabilities[capabilityId]
            let input = BinaryValue.decode(payload) ?? .null
            tasks[requestId] = Task { @MainActor [weak self] in
                let answer = await Self.answer {
                    guard let call else { throw PlatformError(code: "unsupported", message: "No capability \(capabilityId)") }
                    return try await call(input)
                }
                self?.tasks[requestId] = nil
                self?.bridge?.capabilities.deliver(requestId: requestId, payload: answer)
            }
        }
    }
    func cancelCapability(requestId: Int64) {
        onMain { [self] in tasks.removeValue(forKey: requestId)?.cancel() }
    }

    func subscribeStream(subscriptionId: Int64, streamId: String, configPayload: [UInt8]) {
        onMain { [self] in
            guard let start = events[streamId] else { return }
            subscriptions[subscriptionId] = start(BinaryValue.decode(configPayload) ?? .null) { [weak self] value in
                self?.bridge?.streams.deliver(subscriptionId: subscriptionId, payload: BinaryValue.map(["value": value]).encoded())
            }
        }
    }
    func unsubscribeStream(subscriptionId: Int64) {
        onMain { [self] in subscriptions.removeValue(forKey: subscriptionId)?() }
    }
}

extension BinaryValue {
    var appleString: String? { if case let .string(s) = self { return s }; return nil }
    var appleInt: Int? { if case let .int(n) = self { return Int(n) }; return nil }
    var appleBool: Bool { if case let .bool(b) = self { return b }; return false }
    subscript(apple key: String) -> BinaryValue { if case let .map(m) = self { return m[key] ?? .null }; return .null }
    var appleStrings: [String] { if case let .list(l) = self { return l.compactMap(\.appleString) }; return [] }
}
#endif
