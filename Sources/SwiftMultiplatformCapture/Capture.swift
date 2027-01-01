/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Films and the microphone. Naming one of these is what adds it, and sound recording with it, to the app.
@_exported import SwiftMultiplatformPlatformBridge
import SwiftMultiplatformRuntime

public extension AppPermission {
    static var microphone: AppPermission {
        #if canImport(Darwin)
        _ = Recording.added
        #elseif os(Linux)
        _ = LinuxRecording.added
        #endif
        return AppPermission(name: "microphone")
    }
}

public extension ActivityResultContracts {
    /// `TakePicture` for a film, with its sound.
    struct CaptureVideo: ActivityResultContract {
        public init() {
            #if canImport(Darwin)
            _ = Recording.added
            #elseif os(Linux)
            _ = LinuxRecording.added
            #endif
        }
        public var contractId: String { "camera.captureVideo" }
        public func createInput(_ input: String) -> BinaryValue { .string(input) }
        public func parseResult(_ value: BinaryValue) -> Bool { value == .bool(true) }
    }
}
