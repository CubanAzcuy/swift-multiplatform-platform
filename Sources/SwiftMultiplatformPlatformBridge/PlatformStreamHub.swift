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
// Streams of platform events.
#if os(Android) || os(Linux)
import SwiftMultiplatformFoundation
#else
import Foundation
#endif
import SwiftMultiplatformRuntime

public final class PlatformStreamHub: @unchecked Sendable {
    private unowned let bridge: PlatformBridge
    private let lock = NSLock()
    private var listeners: [Int64: AsyncStream<BinaryValue>.Continuation] = [:]
    private var nextId: Int64 = 0

    init(_ bridge: PlatformBridge) { self.bridge = bridge }

    /// Subscribed until the stream is no longer read. Empty where there is no platform.
    public func stream(_ streamId: String, config: BinaryValue = .null) -> AsyncStream<BinaryValue> {
        AsyncStream { continuation in
            guard let transport = bridge.transport else { return continuation.finish() }
            lock.lock()
            nextId += 1
            let id = nextId
            listeners[id] = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                lock.lock()
                listeners[id] = nil
                lock.unlock()
                transport.unsubscribeStream(subscriptionId: id)
            }
            transport.subscribeStream(subscriptionId: id, streamId: streamId, configPayload: config.encoded())
        }
    }

    /// The platform's next event of a subscription.
    public func deliver(subscriptionId: Int64, payload: [UInt8]) {
        lock.lock()
        let listener = listeners[subscriptionId]
        lock.unlock()
        switch platformAnswer(payload) {
        case .success(let value): listener?.yield(value)
        case .failure: listener?.finish()          // it did not start
        }
    }
}

/// The latest event of a stream while the screen is started (ON_START to ON_STOP).
public func rememberPlatformStream<T>(_ streamId: String, initial: T, bridge: PlatformBridge = .shared,
                                      file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
                                      parse: @escaping (BinaryValue) -> T) -> MutableState<T> {
    // A new stream starts from `initial` again.
    let state = remember(AnyHashable(streamId), file: file, line: line, column: column) { mutableStateOf(initial) }
    LifecycleStartEffect(AnyHashable(streamId), file: file, line: line, column: column &+ 1) {
        let events = bridge.streams.stream(streamId)
        let task = Task { @MainActor in for await event in events { state.value = parse(event) } }
        return { task.cancel() }
    }
    return state
}

/// The same for values that compare: an event equal to the last one recomposes nothing.
public func rememberPlatformStream<T: Equatable>(_ streamId: String, initial: T, bridge: PlatformBridge = .shared,
                                      file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
                                      parse: @escaping (BinaryValue) -> T) -> MutableState<T> {
    // A new stream starts from `initial` again.
    let state = remember(AnyHashable(streamId), file: file, line: line, column: column) { mutableStateOf(initial, policy: structuralEqualityPolicy()) }
    LifecycleStartEffect(AnyHashable(streamId), file: file, line: line, column: column &+ 1) {
        let events = bridge.streams.stream(streamId)
        let task = Task { @MainActor in for await event in events { state.value = parse(event) } }
        return { task.cancel() }
    }
    return state
}
