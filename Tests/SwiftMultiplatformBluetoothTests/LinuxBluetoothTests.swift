/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
#if os(Linux)
import XCTest
@testable import SwiftMultiplatformPlatformBridge
@testable import SwiftMultiplatformBluetooth

final class LinuxBluetoothTests: XCTestCase {
    /// There is no Bluetooth on Linux yet: nothing is asked for it.
    @MainActor func testBluetoothIsUnavailable() async throws {
        let bridge = PlatformBridge(transport: nil)
        let services = LinuxServices(connect: { throw PlatformError.unsupported }, choose: { _ in nil }, notify: { _, _, _ in })
        let transport = LinuxPlatformTransport(bridge: bridge, services: services)
        let status = await transport.status(AppPermission.bluetooth.rawValue)
        XCTAssertEqual(status, .unavailable)
    }
}
#endif
