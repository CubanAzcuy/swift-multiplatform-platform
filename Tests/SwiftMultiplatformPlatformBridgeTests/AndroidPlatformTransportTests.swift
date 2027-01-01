/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// The calls of ApplePlatformTransportTests against Android's transport and its Kotlin half. They need an app around them: the test app
// of swift-multiplatform runs them (TestApp/uitests-android, UITESTS_PACKAGES=platform).
#if os(Android)
import Android
import SwiftMultiplatformFoundation
import SwiftMultiplatformRuntime
import XCTest
@testable import SwiftMultiplatformPlatformBridge

final class AndroidPlatformTransportTests: XCTestCase {
    @MainActor private func bridge() throws -> PlatformBridge {
        guard PlatformBridge.shared.transport != nil else { throw XCTSkip("no app around the test") }
        return PlatformBridge.shared
    }
    private func code(_ call: () async throws -> Void) async -> String? {
        do { try await call(); return nil } catch { return (error as? PlatformError)?.code ?? "\(error)" }
    }
    @MainActor private func wait(_ what: String, until done: () -> Bool) async {
        for _ in 0 ..< 500 { if done() { return }; usleep(1000); try? await Task.sleep(nanoseconds: 9_000_000) }
        XCTFail(what)
    }

    @MainActor func testAnUnknownCallIsUnsupported() async throws {
        let bridge = try bridge()
        let failed = await code { _ = try await bridge.capabilities.invoke("no.such") }
        XCTAssertEqual(failed, "unsupported")
    }

    @MainActor func testAnUnknownLauncherAnswersUnsupported() async throws {
        let bridge = try bridge()
        var payload: [UInt8]?
        let registration = bridge.launchers.register(key: "test-unknown", contractId: "no.such") { payload = $0 }
        bridge.transport?.launchExternal(key: "test-unknown", contractId: "no.such", inputPayload: BinaryValue.null.encoded())
        await wait("no answer") { payload != nil }
        guard case let .failure(error) = platformAnswer(payload ?? []) else { return XCTFail("no failure") }
        XCTAssertEqual(error.code, "unsupported")
        _ = registration
    }

    @MainActor func testAFileIsWrittenAndRead() async throws {
        let bridge = try bridge(), path = NSTemporaryDirectory() + "note.txt", uri = "file://" + path
        defer { unlink(path) }
        try await bridge.writeDocument(uri, Array("hello world".utf8))
        let document = try await bridge.readDocument(uri, maxBytes: 5)
        XCTAssertEqual(document.name, "note.txt")
        XCTAssertEqual(String(decoding: document.bytes, as: UTF8.self), "hello", "no more than was asked for")
        try await bridge.writeDocument(uri, Array("bye".utf8))
        let shorter = try await bridge.readDocument(uri)
        XCTAssertEqual(String(decoding: shorter.bytes, as: UTF8.self), "bye", "nothing is left of the longer text")
    }

    @MainActor func testAFilmsPlaceIsAnMp4() async throws {
        let bridge = try bridge(), uri = try await bridge.createFile("film.mov")
        try await bridge.writeDocument(uri, [1])
        let document = try await bridge.readDocument(uri)
        XCTAssertEqual(document.name, "film.mp4")
        XCTAssertEqual(document.mimeType, "video/mp4")
    }

    @MainActor func testADocumentThatIsNotThereFailsToRead() async throws {
        let bridge = try bridge()
        let file = await code { _ = try await bridge.readDocument("file:///no/such/file") }
        XCTAssertEqual(file, "read")
        let content = await code { _ = try await bridge.readDocument("content://no.such.provider/1") }
        XCTAssertEqual(content, "read")
    }

    @MainActor func testTheStatusOfAnUnknownPermissionIsUnavailable() async throws {
        let value = try await bridge().capabilities.invoke("permissions.status", .string("telepathy"))
        XCTAssertEqual(permissionStatus(value), .unavailable)
    }

    @MainActor func testTheNetworkIsReported() async throws {
        let bridge = try bridge()
        var first: BinaryValue?
        for await event in bridge.streams.stream("connectivity") { first = event; break }
        guard case let .map(map)? = first, case .bool? = map["connected"], case .bool? = map["metered"] else { return XCTFail("\(String(describing: first))") }
    }

    /// The window is that of an androidx activity; in the test app, whose activity is a plain one, the answer says so.
    @MainActor func testTheScreenIsKeptOnOrThereIsNoActivity() async throws {
        let bridge = try bridge(), on = await code { try await bridge.keepScreenOn(true) }, off = await code { try await bridge.keepScreenOn(false) }
        XCTAssertTrue(on == nil || on == "noActivity", on ?? ""); XCTAssertEqual(off, on)
    }

    /// A cancelled call throws in Swift, and what Kotlin still answers to it goes nowhere.
    @MainActor func testACancelledCallThrowsAndTheNextOneWorks() async throws {
        let bridge = try bridge(), path = NSTemporaryDirectory() + "cancelled.txt"
        defer { unlink(path) }
        let task = Task { @MainActor in try await bridge.writeDocument("file://" + path, [UInt8](repeating: 1, count: 1 << 20)) }
        task.cancel()
        let result = await task.result
        if case .success = result { XCTFail("a cancelled call went through") }
        try await bridge.writeDocument("file://" + path, [1, 2, 3])
        let read = try await bridge.readDocument("file://" + path)
        XCTAssertEqual(read.bytes, [1, 2, 3])
    }
}
#endif
