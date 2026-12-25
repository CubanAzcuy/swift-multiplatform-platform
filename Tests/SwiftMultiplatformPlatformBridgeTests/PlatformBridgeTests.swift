/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
#if os(Android) || os(Linux)
import SwiftMultiplatformFoundation
#else
import Foundation
#endif
import XCTest
import SwiftMultiplatformRuntime
@testable import SwiftMultiplatformPlatformBridge
#if os(Android) || os(Linux)
private typealias NSObject = SwiftMultiplatformFoundation.NSObject
#endif

private typealias Fake = FakePlatformBridgeTransport

final class PlatformBridgeTests: XCTestCase {
    /// Waits for what tasks on the main actor do.
    @MainActor private func wait(_ what: String = "the platform was not called", until done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(done(), what)
    }
    private func requests(_ fake: Fake) -> [(Int64, String, BinaryValue)] {
        fake.calls.compactMap { if case let .invoke(id, name, value) = $0 { return (id, name, value) }; return nil }
    }

    @MainActor func testTheScreenStaysOnWhileOnePageStillAsksForIt() async {
        let fake = Fake(), bridge = PlatformBridge(transport: Fake())
        bridge.transport = fake
        let first = mutableStateOf(true), second = mutableStateOf(true)
        let recomposer = Recomposer()
        let composition = Composition(rootNode: NSObject(), applier: NoOpApplier(), recomposer: recomposer)
        composition.setContent {
            if first.value { key("first") { KeepScreenOn(bridge: bridge) } }
            if second.value { key("second") { KeepScreenOn(bridge: bridge) } }
        }
        await wait { bridge.screenHolders == 2 }
        first.value = false
        Snapshot.sendApplyNotifications()
        composition.recompose()
        await wait { bridge.screenHolders == 1 }
        XCTAssertEqual(requests(fake).map(\.2), [.bool(true)])
        composition.dispose()
        await wait { requests(fake).count == 2 }
        XCTAssertEqual(requests(fake).map(\.2), [.bool(true), .bool(false)])
    }

    @MainActor func testALauncherIsRegisteredLaunchedAndGetsItsResult() {
        let fake = Fake(), bridge = PlatformBridge(transport: Fake())
        bridge.transport = fake
        var picked: [String?] = []
        var launcher: ManagedActivityResultLauncher<ActivityResultContracts.OpenDocument>!
        let shown = mutableStateOf(true)
        let recomposer = Recomposer()       // the composition holds it weakly
        let composition = Composition(rootNode: NSObject(), applier: NoOpApplier(), recomposer: recomposer)
        composition.setContent {
            if shown.value {
                key("launcher") {      // a group, as @Composable code has around an `if`
                    launcher = rememberPlatformLauncher(ActivityResultContracts.OpenDocument(), key: "open", bridge: bridge) { picked.append($0) }
                }
            }
        }
        XCTAssertEqual(fake.calls, [.register("document.open::open", "document.open")])
        launcher.launch(["text/plain"])
        XCTAssertEqual(fake.calls.last, .launch("document.open::open", "document.open", .list([.string("text/plain")])))
        bridge.launchers.deliver(key: launcher.key, payload: Fake.answer(.string("content://a")))
        bridge.launchers.deliver(key: launcher.key, payload: Fake.answer(.null))
        XCTAssertEqual(picked, ["content://a", nil])
        shown.value = false
        Snapshot.sendApplyNotifications()
        composition.recompose()
        XCTAssertEqual(fake.calls.last, .unregister("document.open::open"))
        composition.dispose()
        _ = recomposer
    }

    @MainActor func testALauncherThatFailsSaysSo() {
        let fake = Fake(), bridge = PlatformBridge(transport: nil)
        var errors: [PlatformError] = []
        var launcher: ManagedActivityResultLauncher<ActivityResultContracts.OpenDocument>!
        let recomposer = Recomposer()
        let composition = Composition(rootNode: NSObject(), applier: NoOpApplier(), recomposer: recomposer)
        composition.setContent {
            launcher = rememberPlatformLauncher(ActivityResultContracts.OpenDocument(), key: "open", bridge: bridge, onError: { errors.append($0) }) { _ in XCTFail() }
        }
        launcher.launch(["text/plain"])                     // no platform to ask
        XCTAssertEqual(errors, [.unsupported])
        bridge.transport = fake
        bridge.launchers.deliver(key: launcher.key, payload: Fake.failure("denied", "no"))
        XCTAssertEqual(errors.last, PlatformError(code: "denied", message: "no"))
        composition.dispose()
        _ = recomposer
    }

    @MainActor func testAStreamIsDroppedBelowStartedAndTakenAgain() async {
        let fake = Fake(), bridge = PlatformBridge(transport: Fake())
        bridge.transport = fake
        let lifecycle = Lifecycle(initial: .resumed), recomposer = Recomposer()
        let composition = Composition(rootNode: NSObject(), applier: NoOpApplier(), recomposer: recomposer)
        composition.setContent {
            CompositionLocalProvider(LocalLifecycle.provides(lifecycle)) {
                _ = rememberPlatformStream("ticks", initial: 0, bridge: bridge) { _ in 1 }
            }
        }
        await wait { fake.calls.contains(.subscribe(1, "ticks")) }
        lifecycle.moveTo(.created)
        await wait("still subscribed") { fake.calls.contains(.unsubscribe(1)) }
        lifecycle.moveTo(.started)
        await wait("not subscribed again") { fake.calls.contains(.subscribe(2, "ticks")) }
        composition.dispose()
        _ = recomposer
    }

    @MainActor func testAResultThatCameFirstWaitsForItsLauncher() {
        let bridge = PlatformBridge(transport: Fake())
        bridge.launchers.deliver(key: "media.pick::avatar", payload: Fake.answer(.list([.string("content://p")])))
        XCTAssertEqual(Array(bridge.launchers.pendingResults.keys), ["media.pick::avatar"])
        var picked: String?
        let composition = Composition(rootNode: NSObject(), applier: NoOpApplier(), recomposer: Recomposer())
        composition.setContent {
            _ = rememberPlatformLauncher(ActivityResultContracts.PickVisualMedia(), key: "avatar", bridge: bridge) { picked = $0 }
        }
        XCTAssertEqual(picked, "content://p")
        XCTAssertTrue(bridge.launchers.pendingResults.isEmpty)
        composition.dispose()
    }

    @MainActor func testACallIsAnsweredFailsOrIsCancelled() async {
        let fake = Fake(), bridge = PlatformBridge(transport: nil)
        do { _ = try await bridge.capabilities.invoke("x"); XCTFail() } catch { XCTAssertEqual(error as? PlatformError, .unsupported) }
        bridge.transport = fake

        let answered = Task { try await bridge.capabilities.invoke("echo", .string("in")) }
        await wait { requests(fake).count == 1 }
        XCTAssertEqual(requests(fake)[0].2, .string("in"))
        bridge.capabilities.deliver(requestId: requests(fake)[0].0, payload: Fake.answer(.string("out")))
        let value = try? await answered.value
        XCTAssertEqual(value, .string("out"))

        let failed = Task { try await bridge.capabilities.invoke("echo") }
        await wait { requests(fake).count == 2 }
        bridge.capabilities.deliver(requestId: requests(fake)[1].0, payload: Fake.failure("denied", "no"))
        do { _ = try await failed.value; XCTFail() } catch { XCTAssertEqual(error as? PlatformError, PlatformError(code: "denied", message: "no")) }

        let cancelled = Task { try await bridge.capabilities.invoke("slow") }
        await wait { requests(fake).count == 3 }
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(fake.calls.last, .cancel(requests(fake)[2].0))
        bridge.capabilities.deliver(requestId: requests(fake)[2].0, payload: Fake.answer(.null))     // late: dropped
    }

    @MainActor func testAStreamIsUnsubscribedWhenItIsNoLongerRead() async {
        let fake = Fake(), bridge = PlatformBridge(transport: Fake())
        bridge.transport = fake
        var events: [BinaryValue] = []
        let task = Task { @MainActor in for await event in bridge.streams.stream("ticks") { events.append(event) } }
        await wait { fake.calls.contains(.subscribe(1, "ticks")) }
        bridge.streams.deliver(subscriptionId: 1, payload: Fake.answer(.int(1)))
        bridge.streams.deliver(subscriptionId: 1, payload: Fake.answer(.int(2)))
        await wait("no events") { events.count == 2 }
        XCTAssertEqual(events, [.int(1), .int(2)])
        task.cancel()
        await wait("not unsubscribed") { fake.calls.contains(.unsubscribe(1)) }
    }

    @MainActor func testThePermissionStateAsksAndFollowsTheAnswer() async {
        let fake = Fake(), bridge = PlatformBridge(transport: Fake())
        bridge.transport = fake
        var state: PermissionState!
        var results: [PermissionStatus] = []
        let recomposer = Recomposer()
        let composition = Composition(rootNode: NSObject(), applier: NoOpApplier(), recomposer: recomposer)
        composition.setContent {
            state = rememberPermissionState(.camera, bridge: bridge) { results.append($0) }
        }
        func recompose() { Snapshot.sendApplyNotifications(); composition.recompose() }
        await wait { requests(fake).count == 1 }
        XCTAssertNil(state.status)
        bridge.capabilities.deliver(requestId: requests(fake)[0].0, payload: Fake.answer(.string("denied")))
        await wait("status not set") { recompose(); return state.status == .denied }
        state.launchPermissionRequest()
        XCTAssertEqual(fake.calls.last, .launch("permissions.request::permission.camera", "permissions.request", .string("camera")))
        bridge.launchers.deliver(key: "permissions.request::permission.camera", payload: Fake.answer(.string("granted")))
        recompose()
        XCTAssertTrue(state.isGranted)
        XCTAssertEqual(results, [.granted])
        composition.dispose()
    }
}
