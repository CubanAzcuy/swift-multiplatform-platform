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
// Calls with one answer. Cancelling the task cancels the platform's work.
#if os(Android) || os(Linux)
import SwiftMultiplatformFoundation
#else
import Foundation
#endif
import SwiftMultiplatformRuntime

public final class PlatformCapabilityBus: @unchecked Sendable {
    private unowned let bridge: PlatformBridge
    private let lock = NSLock()
    private var waiting: [Int64: CheckedContinuation<BinaryValue, Error>] = [:]
    private var nextId: Int64 = 0

    init(_ bridge: PlatformBridge) { self.bridge = bridge }

    private func newId() -> Int64 { lock.lock(); defer { lock.unlock() }; nextId += 1; return nextId }
    private func take(_ id: Int64) -> CheckedContinuation<BinaryValue, Error>? {
        lock.lock(); defer { lock.unlock() }
        return waiting.removeValue(forKey: id)
    }

    public func invoke(_ capabilityId: String, _ request: BinaryValue = .null) async throws -> BinaryValue {
        guard let transport = bridge.transport else { throw PlatformError.unsupported }
        let id = newId()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                // Cancelled before the continuation was kept: the handler has run and found nothing.
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiting[id] = continuation
                lock.unlock()
                transport.invokeCapability(requestId: id, capabilityId: capabilityId, payload: request.encoded())
            }
        } onCancel: {
            if let continuation = take(id) {
                transport.cancelCapability(requestId: id)
                continuation.resume(throwing: CancellationError())
            }
        }
    }

    /// The same with `Codable` values.
    public func invoke<Request: Encodable, Response: Decodable>(_ capabilityId: String, _ request: Request,
                                                                as type: Response.Type = Response.self) async throws -> Response {
        let value = try await invoke(capabilityId, BinaryCoder.value(of: request))
        return try BinaryCoder.decode(Response.self, from: value)
    }

    /// The platform's answer to `requestId`; one that was cancelled is dropped.
    public func deliver(requestId: Int64, payload: [UInt8]) {
        guard let continuation = take(requestId) else { return }
        switch platformAnswer(payload) {
        case .success(let value): continuation.resume(returning: value)
        case .failure(let error): continuation.resume(throwing: error)
        }
    }
}
