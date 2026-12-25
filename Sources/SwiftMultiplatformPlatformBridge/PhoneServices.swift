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
// Modified for SwiftMultiplatform: the contracts of androidx.activity's ActivityResultContracts that the app needs, and the calls of the built-in plugins.
#if os(Android) || os(Linux)
import SwiftMultiplatformFoundation
#else
import Foundation
#endif
import SwiftMultiplatformRuntime

private func text(_ value: BinaryValue?) -> String? { if case let .string(s)? = value { return s }; return nil }
private func strings(_ value: BinaryValue) -> [String] {
    if case let .list(list) = value { return list.compactMap { text($0) } }
    return []
}

/// Results are `content://` uris; nil or empty when the user chose nothing.
public enum ActivityResultContracts {
    public enum VisualMediaType: String, Sendable { case imageOnly, videoOnly, imageAndVideo }

    public struct PickVisualMedia: ActivityResultContract {
        public init() {}
        public var contractId: String { "media.pick" }
        public func createInput(_ input: VisualMediaType) -> BinaryValue { .map(["type": .string(input.rawValue), "max": .int(1)]) }
        public func parseResult(_ value: BinaryValue) -> String? { strings(value).first }
    }
    public struct PickMultipleVisualMedia: ActivityResultContract {
        let maxItems: Int
        public init(maxItems: Int = 10) { self.maxItems = max(maxItems, 2) }
        public var contractId: String { "media.pickMultiple" }
        public func createInput(_ input: VisualMediaType) -> BinaryValue {
            .map(["type": .string(input.rawValue), "max": .int(Int64(maxItems))])
        }
        public func parseResult(_ value: BinaryValue) -> [String] { strings(value) }
    }
    /// Takes a picture into the file of the input uri (`createFile` makes one). True when it was written.
    public struct TakePicture: ActivityResultContract {
        public init() {}
        public var contractId: String { "camera.takePicture" }
        public func createInput(_ input: String) -> BinaryValue { .string(input) }
        public func parseResult(_ value: BinaryValue) -> Bool { value == .bool(true) }
    }
    /// The same for a film.
    public struct CaptureVideo: ActivityResultContract {
        public init() {}
        public var contractId: String { "camera.captureVideo" }
        public func createInput(_ input: String) -> BinaryValue { .string(input) }
        public func parseResult(_ value: BinaryValue) -> Bool { value == .bool(true) }
    }
    /// The input is the MIME types that can be chosen.
    public struct OpenDocument: ActivityResultContract {
        public init() {}
        public var contractId: String { "document.open" }
        public func createInput(_ input: [String]) -> BinaryValue { .list(input.map { .string($0) }) }
        public func parseResult(_ value: BinaryValue) -> String? { text(value) }
    }
    /// The input is the suggested name of the new file.
    public struct CreateDocument: ActivityResultContract {
        let mimeType: String
        public init(mimeType: String) { self.mimeType = mimeType }
        public var contractId: String { "document.create" }
        public func createInput(_ input: String) -> BinaryValue { .map(["name": .string(input), "mimeType": .string(mimeType)]) }
        public func parseResult(_ value: BinaryValue) -> String? { text(value) }
    }
}

public struct PlatformDocument: Equatable, Sendable {
    public let name: String, mimeType: String
    public let size: Int64
    public let bytes: [UInt8]
}

public struct Connectivity: Equatable, Sendable {
    public let isConnected: Bool, isMetered: Bool
    public init(isConnected: Bool, isMetered: Bool) { self.isConnected = isConnected; self.isMetered = isMetered }
}

public extension PlatformBridge {
    /// What a content uri holds; no more than `maxBytes` of it.
    func readDocument(_ uri: String, maxBytes: Int = 1 << 20) async throws -> PlatformDocument {
        let value = try await capabilities.invoke("content.read", .map(["uri": .string(uri), "maxBytes": .int(Int64(maxBytes))]))
        guard case let .map(map) = value, case let .bytes(bytes)? = map["bytes"] else {
            throw PlatformError(code: "protocol", message: "No bytes")
        }
        var size = Int64(bytes.count)
        if case let .int(n)? = map["size"] { size = n }
        return PlatformDocument(name: text(map["name"]) ?? "", mimeType: text(map["mimeType"]) ?? "", size: size, bytes: bytes)
    }
    func writeDocument(_ uri: String, _ bytes: [UInt8]) async throws {
        _ = try await capabilities.invoke("content.write", .map(["uri": .string(uri), "bytes": .bytes(bytes)]))
    }
    /// Whether this platform can do it, by the id of the capability or contract: "share.text", "media.pick", …
    /// (Apple TV has no share sheet, no pickers and no notification banners.)
    func isAvailable(_ capabilityId: String) async -> Bool {
        (try? await capabilities.invoke("platform.isAvailable", .string(capabilityId))) == .bool(true)
    }
    /// The uri of a new, empty place of the app's own, to hand to `TakePicture` or `CaptureVideo`.
    func createFile(_ name: String) async throws -> String {
        guard case let .string(uri) = try await capabilities.invoke("content.createFile", .string(name)) else {
            throw PlatformError(code: "protocol", message: "No uri")
        }
        return uri
    }
    /// The system's share sheet.
    func share(text body: String, subject: String = "") async throws {
        _ = try await capabilities.invoke("share.text", .map(["text": .string(body), "subject": .string(subject)]))
    }
    /// In a tab over the app where the browser has them, else in the browser.
    func openLink(_ url: String) async throws {
        _ = try await capabilities.invoke("link.open", .string(url))
    }
    func createNotificationChannel(id: String, name: String, high: Bool = false) async throws {
        _ = try await capabilities.invoke("notifications.channel", .map(["id": .string(id), "name": .string(name), "high": .bool(high)]))
    }
    /// Needs the `.notifications` permission. The same `id` replaces the one before. With `delaySeconds` it comes later,
    /// also when the app has been closed by then.
    func postNotification(id: Int, channel: String, title: String, text body: String, delaySeconds: Int = 0) async throws {
        _ = try await capabilities.invoke("notifications.post", .map(["id": .int(Int64(id)), "channel": .string(channel),
                                                                     "title": .string(title), "text": .string(body),
                                                                     "delay": .int(Int64(delaySeconds))]))
    }
    func cancelNotification(id: Int) async throws {
        _ = try await capabilities.invoke("notifications.cancel", .int(Int64(id)))
    }
    /// The ids of the app's notifications that the user taps; also one tapped before this was read.
    var notificationTaps: AsyncStream<Int> {
        let events = streams.stream("notifications.tap")
        return AsyncStream { continuation in
            let task = Task {
                for await event in events { if case let .int(id) = event { continuation.yield(Int(id)) } }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    func keepScreenOn(_ on: Bool) async throws {
        _ = try await capabilities.invoke("screen.keepOn", .bool(on))
    }
}

/// nil until the platform has said.
public func rememberConnectivity(bridge: PlatformBridge = .shared, file: StaticString = #fileID, line: UInt = #line,
                                 column: UInt = #column) -> Connectivity? {
    rememberPlatformStream("connectivity", initial: Connectivity?.none, bridge: bridge, file: file, line: line, column: column) { value in
        guard case let .map(map) = value, case let .bool(connected)? = map["connected"], case let .bool(metered)? = map["metered"] else {
            return nil
        }
        return Connectivity(isConnected: connected, isMetered: metered)
    }.value
}

/// Runs `action` for each tap on one of the app's notifications while this is in the composition, on every platform.
public func NotificationTapEffect(bridge: PlatformBridge = .shared, file: StaticString = #fileID, line: UInt = #line,
                                  column: UInt = #column, action: @escaping @MainActor (Int) -> Void) {
    // The newest closure: it may capture what has changed since the effect started.
    let latest = rememberUpdatedState(action, file: file, line: line, column: column &+ 1)
    DisposableEffect(ObjectIdentifier(bridge), file: file, line: line, column: column) {
        let taps = bridge.notificationTaps
        let task = Task { @MainActor in for await id in taps { latest.value(id) } }
        return { task.cancel() }
    }
}

extension PlatformBridge {
    /// The platform is told of the first holder and of the last one: two pages overlap while one replaces the other.
    @MainActor fileprivate func holdScreen(_ change: Int) async {
        let was = screenHolders > 0
        screenHolders += change
        if was != (screenHolders > 0) { try? await keepScreenOn(!was) }
    }
}

/// The screen does not turn off while this is in the composition.
public func KeepScreenOn(bridge: PlatformBridge = .shared, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    DisposableEffect(ObjectIdentifier(bridge), file: file, line: line, column: column) {
        Task { @MainActor in await bridge.holdScreen(1) }
        return { Task { @MainActor in await bridge.holdScreen(-1) } }
    }
}
