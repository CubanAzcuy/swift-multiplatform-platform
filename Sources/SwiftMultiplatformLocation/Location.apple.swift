/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// The location permissions on CoreLocation.
#if canImport(Darwin)
import CoreLocation
import Foundation
import SwiftMultiplatformPlatformBridge
#if canImport(UIKit)
import UIKit
#endif

struct LocationPermission: ApplePermission {
    let always: Bool

    static let added: Void = register()
    private static func register() {
        AppleExtensions.add(LocationPermission(always: false), as: "locationWhenInUse")
        AppleExtensions.add(LocationPermission(always: true), as: "locationAlways")
    }
    private static let askedAlways = "dev.swiftmultiplatform.platform.askedAlways"
    @MainActor private static var made: LocationAsker?
    @MainActor private static var asker: LocationAsker {
        if let made { return made }
        let new = LocationAsker()
        made = new
        return new
    }

    static func status(of location: CLAuthorizationStatus, always: Bool) -> PermissionStatus {
        switch location {
        case .authorizedAlways: return .granted
        case .notDetermined: return .denied
        case .denied, .restricted: return .permanentlyDenied
        default: return always ? .denied : .granted      // while in use
        }
    }

    @MainActor func status(_ host: any AppleHost) -> PermissionStatus {
        #if os(tvOS)
        if always { return .unavailable }
        #endif
        let system = Self.asker.manager.authorizationStatus
        let status = Self.status(of: system, always: always)
        // Asked for "always" once and kept "while in use": only Settings can change it now.
        if always, status == .denied, system != .notDetermined,     // so: while in use
           UserDefaults.standard.bool(forKey: Self.askedAlways) { return .permanentlyDenied }
        return status
    }

    @MainActor func request(_ host: any AppleHost) async throws {
        if always {
            try host.requireUsageText("NSLocationWhenInUseUsageDescription", "NSLocationAlwaysAndWhenInUseUsageDescription")
            // iOS offers the step from "while in use" once: remember that it was asked.
            if Self.asker.manager.authorizationStatus != .notDetermined { UserDefaults.standard.set(true, forKey: Self.askedAlways) }
        } else {
            try host.requireUsageText("NSLocationWhenInUseUsageDescription")
        }
        await Self.asker.request(always: always)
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
#endif
