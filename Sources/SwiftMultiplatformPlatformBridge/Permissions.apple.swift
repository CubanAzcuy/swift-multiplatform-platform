/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// `AppPermission` on Apple's frameworks. "denied": the system can still ask; "permanentlyDenied": only its settings can change it.
#if canImport(Darwin)
import Foundation
import SwiftMultiplatformRuntime
import AVFoundation
import Photos
import UserNotifications
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

package extension PermissionStatus {
    init(capture: AVAuthorizationStatus) {
        switch capture {
        case .authorized: self = .granted
        case .notDetermined: self = .denied
        default: self = .permanentlyDenied
        }
    }
}

extension ApplePlatformTransport {
    func addPermissions() {
        capabilities["permissions.status"] = { [unowned self] input in .string(await status(input.appleString ?? "").rawValue) }
        contracts["permissions.request"] = { [unowned self] input in .string(try await request(input.appleString ?? "").rawValue) }
        capabilities["permissions.openSettings"] = { _ in
            #if canImport(UIKit)
            if let url = URL(string: UIApplication.openSettingsURLString), await UIApplication.shared.open(url) { return .null }
            #elseif canImport(AppKit)
            // Privacy & Security, where the app's own permissions are.
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy"), NSWorkspace.shared.open(url) { return .null }
            #endif
            throw PlatformError(code: "failed", message: "The settings did not open")
        }
    }

    @MainActor func status(_ name: String) async -> PermissionStatus {
        switch name {
        case "camera":
            #if !os(tvOS)     // Apple TV's camera is an iPhone's or iPad's that is connected when it is wanted (tvOS 17)
            guard AVCaptureDevice.default(for: .video) != nil else { return .unavailable }
            #endif
            return PermissionStatus(capture: AVCaptureDevice.authorizationStatus(for: .video))
        case "notifications":
            guard let center = notificationCenter else { return .unavailable }
            switch await center.notificationSettings().authorizationStatus {
            case .notDetermined: return .denied
            case .denied: return .permanentlyDenied
            default: return .granted      // provisional and ephemeral notifications arrive too
            }
        case "photosRead":
            switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
            case .authorized: return .granted
            case .limited: return .limited
            case .notDetermined: return .denied
            default: return .permanentlyDenied
            }
        default:
            // Of another product, or of none.
            return AppleExtensions.permission(name)?.status(self) ?? .unavailable
        }
    }

    @MainActor func request(_ name: String) async throws -> PermissionStatus {
        // Asked for already, or nothing to ask.
        let before = await status(name)
        if before != .denied { return before }
        switch name {
        case "camera":
            try requireUsageText("NSCameraUsageDescription")
            _ = await AVCaptureDevice.requestAccess(for: .video)
        case "notifications":
            #if os(tvOS)
            _ = try await notificationCenter?.requestAuthorization(options: [.badge])
            #else
            _ = try await notificationCenter?.requestAuthorization(options: [.alert, .sound, .badge])
            #endif
        case "photosRead":
            try requireUsageText("NSPhotoLibraryUsageDescription")
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        default:
            try await AppleExtensions.permission(name)?.request(self)
        }
        return await status(name)
    }
}
#endif
