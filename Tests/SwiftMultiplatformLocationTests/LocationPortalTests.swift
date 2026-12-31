/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Also run on a Mac: no bus is needed.
#if os(Linux) || os(macOS)
import XCTest
@testable import SwiftMultiplatformPlatformBridge
@testable import SwiftMultiplatformLocation

private final class FakeLocationPortal: PortalConnection {
    var calls: [PortalCall] = []
    private var inbox: [PortalSignal] = []

    func call(_ call: PortalCall) throws -> [DBusValue] {
        calls.append(call)
        if call.method == "CreateSession" { return [.path("/session/1")] }
        if call.method != "Start" { return [] }
        inbox = [PortalSignal(path: "/request/1", interface: "org.freedesktop.portal.Request", member: "Response",
                              arguments: [.uint32(1), .array([])])]
        return [.path("/request/1")]
    }
    func signals(waiting milliseconds: Int32) throws -> [PortalSignal] {
        defer { inbox = [] }
        return inbox
    }
}

final class LocationPortalTests: XCTestCase {
    func testASessionIsStartedToAskAndClosedAgain() throws {
        let portal = FakeLocationPortal()
        XCTAssertEqual(try LocationPortalPermission().ask(portal), 1)
        XCTAssertEqual(portal.calls.map(\.method), ["CreateSession", "Start", "Close"])
        XCTAssertEqual(portal.calls[1].arguments.first, .path("/session/1"))
        XCTAssertEqual(portal.calls[2].path, "/session/1")
    }
}
#endif
