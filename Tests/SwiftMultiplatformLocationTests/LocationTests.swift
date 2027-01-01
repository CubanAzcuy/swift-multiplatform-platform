/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
#if canImport(Darwin)
import CoreLocation
import Foundation
import XCTest
@testable import SwiftMultiplatformPlatformBridge
@testable import SwiftMultiplatformLocation

final class LocationTests: XCTestCase {
    func testEveryAnswerOfTheSystemHasItsStatus() {
        for always in [false, true] {
            XCTAssertEqual(LocationPermission.status(of: .authorizedAlways, always: always), .granted)
            XCTAssertEqual(LocationPermission.status(of: .notDetermined, always: always), .denied)
            XCTAssertEqual(LocationPermission.status(of: .denied, always: always), .permanentlyDenied)
            XCTAssertEqual(LocationPermission.status(of: .restricted, always: always), .permanentlyDenied)
        }
    }

    @MainActor func testAMissingUsageTextIsAnErrorThatNamesTheKey() async throws {
        let bridge = PlatformBridge(transport: nil)
        let transport = ApplePlatformTransport(bridge: bridge, info: { _ in nil })
        let name = AppPermission.locationWhenInUse.rawValue      // naming it adds it
        guard await transport.status(name) == .denied else { throw XCTSkip("Location was answered before here") }
        do {
            // A machine with the service off answers while the test runs: then there is nothing left to ask.
            let after = try await transport.request(name)
            if after != .denied { throw XCTSkip("Location was answered by the system meanwhile: \(after)") }
            XCTFail("the request did not throw")
        } catch let error as PlatformError {
            XCTAssertEqual(error.code, "missingUsageText")
            XCTAssertTrue(error.message.contains("NSLocationWhenInUseUsageDescription"))
        }
    }
}
#endif
