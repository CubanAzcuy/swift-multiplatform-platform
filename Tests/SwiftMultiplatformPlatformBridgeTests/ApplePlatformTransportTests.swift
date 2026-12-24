/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// The same calls as against the fake, against Apple's transport, as far as a test process without a screen goes.
#if canImport(Darwin)
import Foundation
import XCTest
import SwiftMultiplatformRuntime
@testable import SwiftMultiplatformPlatformBridge

final class ApplePlatformTransportTests: XCTestCase {
    private func made(info: @escaping (String) -> Any? = { _ in nil }) -> (PlatformBridge, ApplePlatformTransport) {
        let bridge = PlatformBridge(transport: nil)
        let transport = ApplePlatformTransport(bridge: bridge, info: info)
        bridge.transport = transport
        return (bridge, transport)
    }
    private func code(_ call: () async throws -> Void) async -> String? {
        do { try await call(); return nil } catch { return (error as? PlatformError)?.code ?? "\(error)" }
    }

    @MainActor func testAnUnknownCallIsUnsupported() async {
        let (bridge, transport) = made()
        let failed = await code { _ = try await bridge.capabilities.invoke("no.such") }
        XCTAssertEqual(failed, "unsupported")
        _ = transport
    }

    @MainActor func testAnUnknownLauncherAnswersUnsupported() async {
        let (bridge, transport) = made()
        let answered = expectation(description: "answered")
        var payload: [UInt8] = []
        _ = bridge.launchers.register(key: "k", contractId: "no.such") { payload = $0; answered.fulfill() }
        bridge.transport?.launchExternal(key: "k", contractId: "no.such", inputPayload: BinaryValue.null.encoded())
        await fulfillment(of: [answered], timeout: 5)
        guard case let .failure(error) = platformAnswer(payload) else { return XCTFail() }
        XCTAssertEqual(error.code, "unsupported")
        _ = transport
    }

    @MainActor func testAMadeFileIsWrittenAndRead() async throws {
        let (bridge, transport) = made()
        let uri = try await bridge.createFile("note.txt")
        XCTAssertTrue(uri.hasPrefix("file://"))
        try await bridge.writeDocument(uri, Array("hello world".utf8))
        let document = try await bridge.readDocument(uri, maxBytes: 5)
        XCTAssertEqual(document, PlatformDocument(name: "note.txt", mimeType: "text/plain", size: 11, bytes: Array("hello".utf8)))
        let failed = await code { _ = try await bridge.readDocument("content://elsewhere") }
        XCTAssertEqual(failed, "read")
        _ = transport
    }

    @MainActor func testAMissingUsageTextIsAnErrorThatNamesTheKey() async throws {
        let (bridge, transport) = made()
        guard await transport.status("locationWhenInUse") == .denied else { throw XCTSkip("Location was answered before here") }
        do { _ = try await transport.request("locationWhenInUse"); XCTFail() } catch let error as PlatformError {
            XCTAssertEqual(error.code, "missingUsageText")
            XCTAssertTrue(error.message.contains("NSLocationWhenInUseUsageDescription"))
        }
        _ = bridge
    }

    @MainActor func testTheStatusOfAnUnknownPermissionIsUnavailable() async throws {
        let (bridge, transport) = made()
        let value = try await bridge.capabilities.invoke("permissions.status", .string("telepathy"))
        XCTAssertEqual(permissionStatus(value), .unavailable)
        _ = transport
    }

    @MainActor func testTheNetworkIsReportedAndTheScreenKeptOn() async throws {
        let (bridge, transport) = made()
        var first: BinaryValue?
        for await event in bridge.streams.stream("connectivity") { first = event; break }
        guard case let .map(map)? = first, case .bool? = map["connected"], case .bool? = map["metered"] else { return XCTFail("\(String(describing: first))") }
        try await bridge.keepScreenOn(true)
        try await bridge.keepScreenOn(false)
        _ = transport
    }

    @MainActor func testTapsBeforeAListenerWaitForIt() {
        var got: [Int] = []
        AppleNotificationDelegate.shared.tapped(7)
        let stop = AppleNotificationDelegate.shared.listen { got.append($0) }
        AppleNotificationDelegate.shared.tapped(8)
        stop()
        XCTAssertEqual(got, [7, 8])
        XCTAssertEqual(AppleNotificationDelegate.id("dev.swiftmultiplatform.12"), 12)
        XCTAssertNil(AppleNotificationDelegate.id("someone.else"))
    }

    func testMimeTypesBecomeContentTypes() {
        XCTAssertEqual(contentTypes(["text/*", "application/pdf"]).map(\.identifier), ["public.text", "com.adobe.pdf"])
        XCTAssertEqual(contentTypes([]).map(\.identifier), ["public.item"])
    }
}
#endif
