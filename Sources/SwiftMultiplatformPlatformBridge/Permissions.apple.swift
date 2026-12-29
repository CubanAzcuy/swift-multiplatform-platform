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
import CoreBluetooth
import CoreLocation
import Photos
import UserNotifications
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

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

    static func status(of capture: AVAuthorizationStatus) -> PermissionStatus {
        switch capture {
        case .authorized: return .granted
        case .notDetermined: return .denied
        default: return .permanentlyDenied
        }
    }

    private func hasDevice(_ type: AVMediaType) -> Bool {
        #if os(tvOS)
        // Apple TV's camera and microphone are those of an iPhone or iPad that is connected when it is wanted (tvOS 17).
        return true
        #else
        return AVCaptureDevice.default(for: type) != nil
        #endif
    }

    @MainActor func status(_ name: String) async -> PermissionStatus {
        switch AppPermission(rawValue: name) {
        case .camera:
            return hasDevice(.video) ? Self.status(of: AVCaptureDevice.authorizationStatus(for: .video)) : .unavailable
        case .microphone:
            return hasDevice(.audio) ? Self.status(of: AVCaptureDevice.authorizationStatus(for: .audio)) : .unavailable
        case .notifications:
            guard let center = notificationCenter else { return .unavailable }
            switch await center.notificationSettings().authorizationStatus {
            case .notDetermined: return .denied
            case .denied: return .permanentlyDenied
            default: return .granted      // provisional and ephemeral notifications arrive too
            }
        case .photosRead:
            switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
            case .authorized: return .granted
            case .limited: return .limited
            case .notDetermined: return .denied
            default: return .permanentlyDenied
            }
        case .locationWhenInUse, .locationAlways:
            let always = name == AppPermission.locationAlways.rawValue
            #if os(tvOS)
            if always { return .unavailable }
            #endif
            let status = Self.status(of: locationManager.manager.authorizationStatus, always: always)
            // Asked for "always" once and kept "while in use": only Settings can change it now.
            if always, status == .denied, locationManager.manager.authorizationStatus != .notDetermined,     // so: while in use
               UserDefaults.standard.bool(forKey: Self.askedAlways) { return .permanentlyDenied }
            return status
        case .bluetooth:
            switch CBManager.authorization {
            case .allowedAlways: return .granted
            case .notDetermined: return .denied
            default: return .permanentlyDenied
            }
        case nil:
            return .unavailable
        }
    }

    private static let askedAlways = "dev.swiftmultiplatform.platform.askedAlways"

    static func status(of location: CLAuthorizationStatus, always: Bool) -> PermissionStatus {
        switch location {
        case .authorizedAlways: return .granted
        case .notDetermined: return .denied
        case .denied, .restricted: return .permanentlyDenied
        default: return always ? .denied : .granted      // while in use
        }
    }

    @MainActor func request(_ name: String) async throws -> PermissionStatus {
        // Asked for already, or nothing to ask.
        let before = await status(name)
        if before != .denied { return before }
        switch AppPermission(rawValue: name) {
        case .camera:
            try requireUsageText("NSCameraUsageDescription")
            _ = await AVCaptureDevice.requestAccess(for: .video)
        case .microphone:
            try requireUsageText("NSMicrophoneUsageDescription")
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .notifications:
            #if os(tvOS)
            _ = try await notificationCenter?.requestAuthorization(options: [.badge])
            #else
            _ = try await notificationCenter?.requestAuthorization(options: [.alert, .sound, .badge])
            #endif
        case .photosRead:
            try requireUsageText("NSPhotoLibraryUsageDescription")
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        case .locationWhenInUse:
            try requireUsageText("NSLocationWhenInUseUsageDescription")
            await locationManager.request(always: false)
        case .locationAlways:
            try requireUsageText("NSLocationWhenInUseUsageDescription", "NSLocationAlwaysAndWhenInUseUsageDescription")
            // iOS offers the step from "while in use" once: remember that it was asked.
            if locationManager.manager.authorizationStatus != .notDetermined { UserDefaults.standard.set(true, forKey: Self.askedAlways) }
            await locationManager.request(always: true)
        case .bluetooth:
            try requireUsageText("NSBluetoothAlwaysUsageDescription")
            await bluetoothAsker.request()
        case nil:
            break
        }
        return await status(name)
    }

    @MainActor private var locationManager: LocationAsker {
        if let made = location as? LocationAsker { return made }
        let made = LocationAsker()
        location = made
        return made
    }
    @MainActor private var bluetoothAsker: BluetoothAsker {
        if let made = bluetooth as? BluetoothAsker { return made }
        let made = BluetoothAsker()
        bluetooth = made
        return made
    }
}

@MainActor private final class LocationAsker: NSObject, CLLocationManagerDelegate {
    let manager = CLLocationManager()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var before = CLAuthorizationStatus.notDetermined

    override init() {
        super.init()
        manager.delegate = self
    }
    func request(always: Bool) async {
        before = manager.authorizationStatus
        await withCheckedContinuation { continuation in
            waiting.append(continuation)
            #if os(tvOS)
            manager.requestWhenInUseAuthorization()
            #else
            if always { manager.requestAlwaysAuthorization() } else { manager.requestWhenInUseAuthorization() }
            // The step from "while in use" to "always" may show nothing and say nothing.
            if always && before != .notDetermined {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    #if canImport(UIKit)
                    while UIApplication.shared.applicationState != .active { try? await Task.sleep(nanoseconds: 200_000_000) }
                    #endif
                    self?.finish()
                }
            }
            #endif
        }
    }
    private func finish() {
        let done = waiting
        waiting = []
        done.forEach { $0.resume() }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        // It also says how things are when it is made.
        if status != .notDetermined { MainActor.assumeIsolated { if status != before { finish() } } }
    }
}

/// Making a central manager is what asks.
@MainActor private final class BluetoothAsker: NSObject, CBCentralManagerDelegate {
    private var manager: CBCentralManager?
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func request() async {
        await withCheckedContinuation { continuation in
            waiting.append(continuation)
            if manager == nil { manager = CBCentralManager(delegate: self, queue: .main) }
        }
    }
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            guard CBManager.authorization != .notDetermined else { return }
            let done = waiting
            waiting = []
            done.forEach { $0.resume() }
        }
    }
}
#endif
