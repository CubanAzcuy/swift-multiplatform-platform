/*
 * Copyright 2020 The Android Open Source Project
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
// Modified for SwiftMultiplatform: activity-compose's rememberLauncherForActivityResult over PlatformBridgeTransport.
#if os(Android) || os(Linux)
import SwiftMultiplatformFoundation
#else
import Foundation
#endif
import SwiftMultiplatformRuntime

/// Another activity and how its input and result cross over (androidx.activity's `ActivityResultContract`).
public protocol ActivityResultContract {
    associatedtype Input
    associatedtype Output
    var contractId: String { get }
    func createInput(_ input: Input) -> BinaryValue
    func parseResult(_ value: BinaryValue) -> Output
}

/// The launchers on screen, and the results that came before theirs was.
public final class PlatformLauncherRegistry: @unchecked Sendable {
    private unowned let bridge: PlatformBridge
    private let lock = NSLock()
    /// The launchers of a key, the newest last: two may share one, and the older gets the results again when the newer leaves.
    private var handlers: [String: [(token: Int, fn: ([UInt8]) -> Void)]] = [:]
    private var pending: [String: [UInt8]] = [:]
    private var nextToken = 0

    init(_ bridge: PlatformBridge) { self.bridge = bridge }

    /// Results waiting for their launcher: after the process was killed, they arrive before the screen is back.
    public var pendingResults: [String: [UInt8]] { lock.lock(); defer { lock.unlock() }; return pending }

    func register(key: String, contractId: String, _ handler: @escaping ([UInt8]) -> Void) -> Int {
        lock.lock()
        nextToken += 1
        let token = nextToken
        handlers[key, default: []].append((token, handler))
        let waiting = pending.removeValue(forKey: key)
        lock.unlock()
        bridge.transport?.registerLauncher(key: key, contractId: contractId)
        if let waiting { handler(waiting) }
        return token
    }

    func unregister(key: String, token: Int) {
        lock.lock()
        handlers[key]?.removeAll { $0.token == token }
        let last = handlers[key]?.isEmpty == true
        if last { handlers[key] = nil }
        lock.unlock()
        if last { bridge.transport?.unregisterLauncher(key: key) }
    }

    /// The platform's result for the launcher of `key`.
    public func deliver(key: String, payload: [UInt8]) {
        lock.lock()
        let handler = handlers[key]?.last?.fn
        if handler == nil { pending[key] = payload }
        lock.unlock()
        handler?(payload)
    }
}

/// Starts the other activity (activity-compose's `ManagedActivityResultLauncher`).
public struct ManagedActivityResultLauncher<Contract: ActivityResultContract> {
    let bridge: PlatformBridge
    public let key: String
    public let contract: Contract
    let onError: (PlatformError) -> Void

    public func launch(_ input: Contract.Input) {
        guard let transport = bridge.transport else { return onError(.unsupported) }
        transport.launchExternal(key: key, contractId: contract.contractId, inputPayload: contract.createInput(input).encoded())
    }
}
public extension ManagedActivityResultLauncher where Contract.Input == Void {
    func launch() { launch(()) }
}

private final class LauncherCallbacks<Output> {
    var onResult: (Output) -> Void = { _ in }
    var onError: (PlatformError) -> Void = { _ in }
}

/// `onResult` gets what the other activity gave back, also after the process was killed while it was up.
/// Give `key` for a name of your own; without it one is made and saved with the screen's state.
public func rememberPlatformLauncher<Contract: ActivityResultContract>(
    _ contract: Contract, key: String? = nil, bridge: PlatformBridge = .shared,
    onError: @escaping (PlatformError) -> Void = { print("PlatformBridge: \($0.code) \($0.message)") },
    file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
    onResult: @escaping (Contract.Output) -> Void
) -> ManagedActivityResultLauncher<Contract> {
    let made = rememberSaveable(file: file, line: line, column: column) { UUID().uuidString }
    let scopedKey = "\(contract.contractId)::\(key ?? made)"
    let callbacks = remember(file: file, line: line, column: column &+ 1) { LauncherCallbacks<Contract.Output>() }
    callbacks.onResult = onResult
    callbacks.onError = onError
    DisposableEffect(scopedKey, ObjectIdentifier(bridge), file: file, line: line, column: column &+ 2) {
        let token = bridge.launchers.register(key: scopedKey, contractId: contract.contractId) { payload in
            switch platformAnswer(payload) {
            case .success(let value): callbacks.onResult(contract.parseResult(value))
            case .failure(let error): callbacks.onError(error)
            }
        }
        return { bridge.launchers.unregister(key: scopedKey, token: token) }
    }
    return ManagedActivityResultLauncher(bridge: bridge, key: scopedKey, contract: contract, onError: onError)
}
