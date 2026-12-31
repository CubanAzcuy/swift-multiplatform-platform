/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// The microphone's permission, and films on the bridge's camera screens.
#if canImport(Darwin)
import AVFoundation
import Foundation
import SwiftMultiplatformPlatformBridge
import UniformTypeIdentifiers

enum Recording {
    static let added: Void = register()
    private static func register() {
        AppleExtensions.add(MicrophonePermission(), as: "microphone")
        #if !os(tvOS) && (canImport(UIKit) || canImport(AppKit))     // tvOS has no way to record a film
        AppleExtensions.add(contract: "camera.captureVideo") { host, input in
            var uri = ""
            if case let .string(text) = input { uri = text }
            return .bool(try await host.capture(to: uri, FilmKind()))
        }
        #endif
    }
}

struct MicrophonePermission: ApplePermission {
    @MainActor func status(_ host: any AppleHost) -> PermissionStatus {
        #if !os(tvOS)     // Apple TV's microphone is an iPhone's or iPad's that is connected when it is wanted (tvOS 17)
        guard AVCaptureDevice.default(for: .audio) != nil else { return .unavailable }
        #endif
        return PermissionStatus(capture: AVCaptureDevice.authorizationStatus(for: .audio))
    }

    @MainActor func request(_ host: any AppleHost) async throws {
        try host.requireUsageText("NSMicrophoneUsageDescription")
        _ = await AVCaptureDevice.requestAccess(for: .audio)
    }
}

#if !os(tvOS)
/// The shutter starts the film, and then stops it.
@MainActor final class FilmKind: NSObject, CaptureKind, AVCaptureFileOutputRecordingDelegate {
    private let output = AVCaptureMovieFileOutput()
    private var done: (@MainActor (Result<Bool, Error>) -> Void)?
    let title = "Record", mediaType = UTType.movie.identifier, usageKeys = ["NSMicrophoneUsageDescription"]

    func prepare(_ host: any AppleHost) async throws { _ = try await host.request("microphone") }
    /// Without the permission or a microphone the film is silent.
    func attach(to session: AVCaptureSession) throws {
        if let microphone = AVCaptureDevice.default(for: .audio) { session.addInput(try AVCaptureDeviceInput(device: microphone)) }
        session.addOutput(output)
    }
    func press(_ file: URL, _ done: @escaping @MainActor (Result<Bool, Error>) -> Void) -> String? {
        if output.isRecording { output.stopRecording(); return nil }
        self.done = done
        try? FileManager.default.removeItem(at: file)
        output.startRecording(to: file, recordingDelegate: self)
        return "Stop"
    }
    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        DispatchQueue.main.async { [self] in
            done?(error == nil ? .success(true) : .failure(PlatformError(code: "failed", message: error?.localizedDescription ?? "")))
        }
    }
}
#endif
#endif
