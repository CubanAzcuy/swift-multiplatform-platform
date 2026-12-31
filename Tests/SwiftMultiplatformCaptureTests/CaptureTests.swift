/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
#if canImport(Darwin)
import Foundation
import SwiftMultiplatformRuntime
import XCTest
@testable import SwiftMultiplatformCapture
@testable import SwiftMultiplatformPlatformBridge

final class CaptureTests: XCTestCase {
    @MainActor func testTheMicrophonesMissingUsageTextIsNamed() async throws {
        let bridge = PlatformBridge(transport: nil)
        let transport = ApplePlatformTransport(bridge: bridge, info: { _ in nil })
        let name = AppPermission.microphone.rawValue      // naming it adds it
        guard await transport.status(name) == .denied else { throw XCTSkip("No microphone, or it was answered before here") }
        do { _ = try await transport.request(name); XCTFail() } catch let error as PlatformError {
            XCTAssertEqual(error.code, "missingUsageText")
            XCTAssertTrue(error.message.contains("NSMicrophoneUsageDescription"))
        }
    }

    #if !os(tvOS)
    @MainActor func testMakingTheContractAddsFilmsToTheTransport() async throws {
        let bridge = PlatformBridge(transport: nil)
        let transport = ApplePlatformTransport(bridge: bridge, info: { _ in nil })
        bridge.transport = transport
        let id = ActivityResultContracts.CaptureVideo().contractId
        let there = try await bridge.capabilities.invoke("platform.isAvailable", .string(id))
        XCTAssertEqual(there, .bool(true))
        XCTAssertEqual(FilmKind().title, "Record")
        _ = transport
    }
    #endif
}
#endif
