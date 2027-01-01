/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Linux's half of the bridge, over xdg-desktop-portal.
#if os(Linux) || os(macOS)     // macOS only for the tests
#if os(Linux)
import SwiftMultiplatformFoundation
#else
import Foundation
#endif
import SwiftMultiplatformRuntime

/// What the file dialog is asked for.
struct LinuxChoice: Equatable, Sendable {
    var save = false, multiple = false
    /// Without any, every file can be chosen.
    var extensions: [String] = []
    /// Where the dialog starts; with a file's name at the end, it proposes that name.
    var location: String?
}

/// What the transport needs of the desktop. Tests give their own.
struct LinuxServices: Sendable {
    var connect: @Sendable () throws -> any PortalConnection
    /// The chosen paths, none when the user closed the dialog, nil when no dialog could be shown.
    var choose: @MainActor @Sendable (LinuxChoice) async -> [String]?
    /// A notification without the portal's dictionary: id, title, body.
    var notify: @Sendable (String, String, String) -> Void
    var media: any MediaEngine = NoMedia()
}

/// The transport of Linux. `PlatformBridge.shared` has it without the app doing anything.
final class LinuxPlatformTransport: PlatformBridgeTransport, @unchecked Sendable {
    typealias Call = @MainActor (BinaryValue) async throws -> BinaryValue

    weak var bridge: PlatformBridge?
    let services: LinuxServices
    let notifier: LinuxNotifier
    // Filled by `init`, and only read afterwards.
    var contracts: [String: Call] = [:]
    var capabilities: [String: Call] = [:]
    // Used on the main thread only.
    private var tasks: [Int64: Task<Void, Never>] = [:]
    /// What the portals said to the app's requests. None of them tells without asking the user.
    var answered: [String: PermissionStatus] = [:]
    var important: Set<String> = []
    var later: [Int: Task<Void, Never>] = [:]
    var tapListeners: [Int64: @MainActor (Int) -> Void] = [:]
    var earlyTaps: [Int] = []
    /// Stops the recording that runs.
    var recording: LinuxStop?
    private var streams: [Int64: LinuxStop] = [:]

    init(bridge: PlatformBridge, services: LinuxServices) {
        self.bridge = bridge
        self.services = services
        notifier = LinuxNotifier(connect: services.connect)
        notifier.tapped = { [weak self] id in DispatchQueue.main.async { MainActor.assumeIsolated { self?.tapped(id) } } }
        addPermissions()
        addDocuments()
        addServices()
        capabilities["platform.isAvailable"] = { [unowned self] input in
            let id = input.portalString ?? ""
            let added = LinuxExtensions.contract(id)?.available(services.media) == true
            return .bool(added || contracts[id] != nil || capabilities[id] != nil)
        }
        capabilities["capture.stop"] = { [unowned self] _ in
            recording?.stop()
            return .null
        }
    }

    /// Runs `work`, which may wait for the portal, off the main thread.
    static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(with: Result { try work() }) }
        }
    }
    /// The same with a connection of its own.
    func portals<T: Sendable>(_ work: @escaping @Sendable (any PortalConnection) throws -> T) async throws -> T {
        let connect = services.connect
        return try await Self.background { try work(connect()) }
    }

    /// Calls arrive from any thread and are run on the main one, in their order.
    private func onMain(_ run: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { run() } }
    }

    // The app's process stays while a dialog of the desktop is up.
    func registerLauncher(key: String, contractId: String) {}
    func unregisterLauncher(key: String) {}

    func launchExternal(key: String, contractId: String, inputPayload: [UInt8]) {
        onMain { [self] in
            let contract = contracts[contractId]
            let added = LinuxExtensions.contract(contractId)
            let input = BinaryValue.decode(inputPayload) ?? .null
            Task { @MainActor [weak self] in
                let payload = await platformPayload {
                    if let added, let self { return try await added.run(self, input) }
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
                let answer = await platformPayload {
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

    /// Notification taps and what other products add; other streams stay silent.
    func subscribeStream(subscriptionId: Int64, streamId: String, configPayload: [UInt8]) {
        onMain { [self] in
            if let added = LinuxExtensions.stream(streamId) { return run(added, subscriptionId) }
            guard streamId == "notifications.tap" else { return }
            tapListeners[subscriptionId] = { [weak self] id in
                self?.bridge?.streams.deliver(subscriptionId: subscriptionId, payload: BinaryValue.map(["value": .int(Int64(id))]).encoded())
            }
            let early = earlyTaps
            earlyTaps = []
            early.forEach { tapped($0) }
        }
    }
    func unsubscribeStream(subscriptionId: Int64) {
        onMain { [self] in
            tapListeners[subscriptionId] = nil
            streams.removeValue(forKey: subscriptionId)?.stop()
        }
    }
    /// Runs an added stream off the main thread until it is unsubscribed.
    @MainActor private func run(_ stream: @escaping LinuxExtensions.Stream, _ subscriptionId: Int64) {
        let stop = LinuxStop(), media = services.media
        streams[subscriptionId] = stop
        DispatchQueue.global().async { [weak bridge = self.bridge] in
            do {
                try stream(media, stop) { value in
                    bridge?.streams.deliver(subscriptionId: subscriptionId, payload: BinaryValue.map(["value": value]).encoded())
                }
            } catch {
                let code = (error as? PlatformError)?.code ?? "failed"
                bridge?.streams.deliver(subscriptionId: subscriptionId, payload: BinaryValue.map(["errorCode": .string(code)]).encoded())
            }
        }
    }
    @MainActor func tapped(_ id: Int) {
        if tapListeners.isEmpty { earlyTaps.append(id) } else { tapListeners.values.forEach { $0(id) } }
    }

    // Permissions.

    @MainActor func status(_ name: String) async -> PermissionStatus {
        // The desktop asks nothing for these.
        if name == "notifications" || name == "photosRead" { return .granted }
        guard let permission = LinuxExtensions.permission(name) else { return .unavailable }
        if let unasked = permission.unasked(services.media) { return unasked }
        if let known = answered[name] { return known }
        let there = try? await portals { try permission.isThere($0) }
        return there == true ? .denied : .unavailable
    }

    @MainActor func request(_ name: String) async throws -> PermissionStatus {
        let now = await status(name)
        guard now != .unavailable, let permission = LinuxExtensions.permission(name),
              permission.unasked(services.media) == nil else { return now }
        // Also after a "no": the portal answers from what it has kept, or asks again.
        let code = try await portals { try permission.ask($0) }
        let status: PermissionStatus = code == 0 ? .granted : code == 1 ? .permanentlyDenied : .denied
        answered[name] = status
        return status
    }

    private func addPermissions() {
        capabilities["permissions.status"] = { [unowned self] input in
            .string(await status(input.portalString ?? "").rawValue)
        }
        contracts["permissions.request"] = { [unowned self] input in
            .string(try await request(input.portalString ?? "").rawValue)
        }
    }
}

extension BinaryValue {
    var portalString: String? { if case let .string(s) = self { return s }; return nil }
    var portalInt: Int? { if case let .int(n) = self { return Int(n) }; return nil }
    subscript(portal key: String) -> BinaryValue { if case let .map(m) = self { return m[key] ?? .null }; return .null }
    var portalStrings: [String] { if case let .list(l) = self { return l.compactMap(\.portalString) }; return [] }
}
#endif
