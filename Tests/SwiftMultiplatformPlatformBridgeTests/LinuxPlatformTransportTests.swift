/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Linux's transport against a desktop that writes down what it was asked: no bus and no window. Also run on a Mac.
#if os(Linux) || os(macOS)
#if os(Linux)
import SwiftMultiplatformFoundation
#else
import Foundation
#endif
import XCTest
import SwiftMultiplatformRuntime
@testable import SwiftMultiplatformPlatformBridge
#if os(Linux)
private typealias NSLock = SwiftMultiplatformFoundation.NSLock      // XCTest brings Foundation's too
#endif

/// The desktop of these tests.
private final class FakeDesktop: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [PortalCall] = [], asked: [LinuxChoice] = [], plain: [String] = [], taps: [PortalSignal] = []
    // Set before the transport is made.
    /// The methods that the portal does not have.
    var missing: Set<String> = []
    /// The response code of a method's request; 0 where none is given.
    var codes: [String: UInt32] = [:]
    var paths: [String]? = []

    var calls: [PortalCall] { lock.lock(); defer { lock.unlock() }; return made }
    var methods: [String] { calls.map(\.method) }
    var choices: [LinuxChoice] { lock.lock(); defer { lock.unlock() }; return asked }
    var notified: [String] { lock.lock(); defer { lock.unlock() }; return plain }
    func record(_ call: PortalCall) { lock.lock(); made.append(call); lock.unlock() }
    func tap(_ signal: PortalSignal) { lock.lock(); taps.append(signal); lock.unlock() }
    func takeTaps() -> [PortalSignal] { lock.lock(); defer { taps = []; lock.unlock() }; return taps }
    func choose(_ choice: LinuxChoice) -> [String]? { lock.lock(); defer { lock.unlock() }; asked.append(choice); return paths }
    func notify(_ text: String) { lock.lock(); plain.append(text); lock.unlock() }

    var services: LinuxServices {
        LinuxServices(connect: { FakeConnection(self) }, choose: { self.choose($0) }, notify: { self.notify("\($0) \($1) \($2)") })
    }
}

private final class FakeConnection: PortalConnection {
    private let desktop: FakeDesktop
    private var inbox: [PortalSignal] = []
    private var requests = 0, posted = false
    init(_ desktop: FakeDesktop) { self.desktop = desktop }

    func call(_ call: PortalCall) throws -> [DBusValue] {
        desktop.record(call)
        if desktop.missing.contains(call.method) { throw PlatformError(code: "failed", message: "No such method") }
        switch call.method {
        case "Get": return [call.arguments.last == .string("IsCameraPresent") ? .bool(true) : .uint32(1)]
        case "CreateSession": return [.path("/session/1")]
        case "OpenPipeWireRemote": return [.fd(7)]
        case "AddNotification": posted = true; return []
        case "RemoveNotification", "Close": return []
        default:
            requests += 1
            let handle = "/request/\(requests)"
            inbox.append(PortalSignal(path: handle, interface: "org.freedesktop.portal.Request", member: "Response",
                                      arguments: [.uint32(desktop.codes[call.method] ?? 0), .array([])]))
            return [.path(handle)]
        }
    }
    func signals(waiting milliseconds: Int32) throws -> [PortalSignal] {
        defer { inbox = [] }
        return posted ? inbox + desktop.takeTaps() : inbox
    }
}

final class LinuxPlatformTransportTests: XCTestCase {
    private func bridge(_ desktop: FakeDesktop) -> PlatformBridge {
        let bridge = PlatformBridge(transport: nil)
        bridge.transport = LinuxPlatformTransport(bridge: bridge, services: desktop.services)
        return bridge
    }
    /// What a launcher of `contract` gets for `input`.
    @MainActor private func launch<Contract: ActivityResultContract>(_ contract: Contract, _ input: Contract.Input,
                                                                    _ bridge: PlatformBridge) async throws -> Contract.Output {
        let key = contract.contractId
        let payload: [UInt8] = await withCheckedContinuation { continuation in
            var token = 0
            token = bridge.launchers.register(key: key, contractId: key) { payload in
                bridge.launchers.unregister(key: key, token: token)
                continuation.resume(returning: payload)
            }
            bridge.transport?.launchExternal(key: key, contractId: key, inputPayload: contract.createInput(input).encoded())
        }
        return contract.parseResult(try platformAnswer(payload).get())
    }

    func testARequestIsAnsweredByItsOwnResponseOnly() {
        let response = PortalSignal(path: "/request/1", interface: "org.freedesktop.portal.Request", member: "Response",
                                    arguments: [.uint32(1), .dict(["a": .bool(true)])])
        XCTAssertEqual(PortalResponse(response, handle: "/request/1"), PortalResponse(code: 1, results: ["a": .bool(true)]))
        XCTAssertNil(PortalResponse(response, handle: "/request/2"))
        XCTAssertNil(PortalResponse(PortalSignal(path: "/request/1", interface: "org.freedesktop.portal.Session", member: "Closed",
                                                 arguments: []), handle: "/request/1"))
    }

    func testTheCallsAreWhatThePortalsTake() {
        XCTAssertEqual(PortalCalls.openUri("https://a.example", token: "t"),
                       PortalCall(interface: "org.freedesktop.portal.OpenURI", method: "OpenURI",
                                  arguments: [.string(""), .string("https://a.example"), .dict(["handle_token": .string("t")])]))
        XCTAssertEqual(CameraPortalPermission.presence,
                       PortalCall(interface: "org.freedesktop.DBus.Properties", method: "Get",
                                  arguments: [.string("org.freedesktop.portal.Camera"), .string("IsCameraPresent")]))
        XCTAssertEqual(PortalCalls.mailto(subject: "a b", body: "x&y=1\n"), "mailto:?subject=a%20b&body=x%26y%3D1%0A")
        XCTAssertTrue(PortalCall.token().allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
    }

    func testDialogsFilterByTheEndsOfNames() {
        XCTAssertEqual(FileTypes.extensions(["image/png", "text/plain"]), ["png", "txt"])
        XCTAssertTrue(FileTypes.extensions(["image/*"]).contains("jpg"))
        XCTAssertEqual(FileTypes.extensions(["image/png", "*/*"]), [])
        XCTAssertEqual(FileTypes.mimeType("/a/B.JPG"), "image/jpeg")
        XCTAssertEqual(FileTypes.mimeType("/a/b"), "application/octet-stream")
    }

    @MainActor func testADocumentIsChosenWrittenAndRead() async throws {
        let desktop = FakeDesktop()
        let path = try LinuxFiles.place("a note.txt", in: "/tmp/swiftmultiplatform-tests")
        desktop.paths = [path]
        let bridge = self.bridge(desktop)
        let made = try await launch(ActivityResultContracts.CreateDocument(mimeType: "text/plain"), "a note.txt", bridge)
        let uri = try XCTUnwrap(made)
        XCTAssertEqual(uri, LinuxFiles.uri(path))
        XCTAssertEqual(desktop.choices.last?.save, true)
        XCTAssertEqual(desktop.choices.last?.extensions, ["txt"])
        try await bridge.writeDocument(uri, Array("hello".utf8))
        let read = try await bridge.readDocument(uri, maxBytes: 4)
        XCTAssertEqual(read, PlatformDocument(name: "a note.txt", mimeType: "text/plain", size: 5, bytes: Array("hell".utf8)))
        do { _ = try await bridge.readDocument("https://a.example"); XCTFail() } catch {
            XCTAssertEqual((error as? PlatformError)?.code, "read")
        }
    }

    @MainActor func testAClosedDialogGivesNothingAndNoDialogIsAnError() async throws {
        let closed = FakeDesktop()
        let picked = try await launch(ActivityResultContracts.OpenDocument(), ["image/png"], bridge(closed))
        XCTAssertNil(picked)
        let none = FakeDesktop()
        none.paths = nil
        do { _ = try await launch(ActivityResultContracts.OpenDocument(), [], bridge(none)); XCTFail() } catch {
            XCTAssertEqual((error as? PlatformError)?.code, "noActivity")
        }
    }

    @MainActor func testTheCameraIsAskedForThroughItsPortal() async throws {
        let desktop = FakeDesktop()
        let bridge = self.bridge(desktop)
        let before = try await bridge.capabilities.invoke("permissions.status", .string("camera"))
        XCTAssertEqual(before, .string("denied"))
        let after = try await launch(RequestPermission(), .camera, bridge)
        XCTAssertEqual(after, .granted)
        XCTAssertEqual(desktop.methods.last, "AccessCamera")
        let kept = try await bridge.capabilities.invoke("permissions.status", .string("camera"))
        XCTAssertEqual(kept, .string("granted"))
        let remote = try await bridge.capabilities.invoke("camera.pipeWireRemote")
        XCTAssertEqual(remote, .int(7))
    }

    @MainActor func testARefusalIsKeptAndWhatIsNotThereIsUnavailable() async throws {
        let desktop = FakeDesktop()
        desktop.codes["AccessCamera"] = 1
        let bridge = self.bridge(desktop)
        let refused = try await launch(RequestPermission(), .camera, bridge)
        XCTAssertEqual(refused, .permanentlyDenied)
        let free = try await bridge.capabilities.invoke("permissions.status", .string("notifications"))
        XCTAssertEqual(free, .string("granted"))
        for id in ["camera.takePicture", "screen.keepOn"] {
            let there = await bridge.isAvailable(id)
            XCTAssertFalse(there, id)
        }
        let dialogs = await bridge.isAvailable("document.open")
        XCTAssertTrue(dialogs)
        let without = FakeDesktop()
        without.missing = ["Get"]
        // Held while it answers: its capabilities hold it unowned, as an app's bridge lives as long as the app.
        let bare = self.bridge(without)
        let none = try await bare.capabilities.invoke("permissions.status", .string("camera"))
        XCTAssertEqual(none, .string("unavailable"))
    }

    @MainActor func testALinkIsOpenedAndShareFallsBackToAMailLink() async throws {
        let desktop = FakeDesktop()
        desktop.missing = ["ComposeEmail"]
        let bridge = self.bridge(desktop)
        try await bridge.share(text: "hi", subject: "s")
        XCTAssertEqual(desktop.methods, ["ComposeEmail", "OpenURI"])
        XCTAssertEqual(desktop.calls.last?.arguments[1], .string("mailto:?subject=s&body=hi"))
        do { try await bridge.openLink("no scheme"); XCTFail() } catch { XCTAssertEqual((error as? PlatformError)?.code, "failed") }
    }

    @MainActor func testANotificationIsPostedTappedAndTakenBack() async throws {
        let desktop = FakeDesktop()
        let bridge = self.bridge(desktop)
        var taps: [Int] = []
        let listening = Task { @MainActor in for await id in bridge.notificationTaps { taps.append(id) } }
        try await bridge.createNotificationChannel(id: "c", name: "C", high: true)
        try await bridge.postNotification(id: 3, channel: "c", title: "t", text: "b")
        XCTAssertEqual(desktop.calls.last, PortalCalls.addNotification(id: 3, title: "t", body: "b", high: true))
        desktop.tap(PortalSignal(path: PortalCall.desktop, interface: "org.freedesktop.portal.Notification", member: "ActionInvoked",
                                 arguments: [.string("dev.swiftmultiplatform.3"), .string("open"), .array([])]))
        for _ in 0..<200 where taps.isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(taps, [3])
        try await bridge.cancelNotification(id: 3)
        XCTAssertEqual(desktop.calls.last, PortalCalls.removeNotification(id: 3))
        listening.cancel()
    }

    @MainActor func testWithoutThePortalANotificationStillShows() async throws {
        let desktop = FakeDesktop()
        desktop.missing = ["AddNotification"]
        try await bridge(desktop).postNotification(id: 4, channel: "c", title: "t", text: "b")
        XCTAssertEqual(desktop.notified, ["dev.swiftmultiplatform.4 t b"])
    }

    #if os(Linux)
    /// libdbus writes a message and reads it back; no bus is needed.
    func testAMessageReadsAsItWasWritten() throws {
        guard let dbus = LibDBus.shared else { throw XCTSkip("No libdbus") }
        let call = PortalCall("Location", "Start", [.path("/session/1"), .string("é"), .dict([
            "handle_token": .string("t"), "accuracy": .uint32(5), "modal": .bool(true)])])
        let message = try XCTUnwrap(dbus.message(call))
        defer { dbus.messageUnref(message) }
        XCTAssertEqual(dbus.values(message), call.arguments)
    }
    #endif
}
#endif
