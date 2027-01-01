/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
#if canImport(Darwin)
import Foundation
import XCTest
@testable import SwiftMultiplatformPlatformBridge
@testable import SwiftMultiplatformBluetooth

final class BluetoothTests: XCTestCase {
    @MainActor func testAMissingUsageTextIsAnErrorThatNamesTheKey() async throws {
        let bridge = PlatformBridge(transport: nil)
        let transport = ApplePlatformTransport(bridge: bridge, info: { _ in nil })
        let name = AppPermission.bluetooth.rawValue      // naming it adds it
        guard await transport.status(name) == .denied else { throw XCTSkip("Bluetooth was answered before here") }
        do {
            // A machine with the service off answers while the test runs: then there is nothing left to ask.
            let after = try await transport.request(name)
            if after != .denied { throw XCTSkip("Bluetooth was answered by the system meanwhile: \(after)") }
            XCTFail("the request did not throw")
        } catch let error as PlatformError {
            XCTAssertEqual(error.code, "missingUsageText")
            XCTAssertTrue(error.message.contains("NSBluetoothAlwaysUsageDescription"))
        }
    }
}
#endif
