/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// The Bluetooth permission on CoreBluetooth.
#if canImport(Darwin)
import CoreBluetooth
import SwiftMultiplatformPlatformBridge

struct BluetoothPermission: ApplePermission {
    static let added: Void = AppleExtensions.add(BluetoothPermission(), as: "bluetooth")
    @MainActor private static var made: BluetoothAsker?

    @MainActor func status(_ host: any AppleHost) -> PermissionStatus {
        switch CBManager.authorization {
        case .allowedAlways: return .granted
        case .notDetermined: return .denied
        default: return .permanentlyDenied
        }
    }

    @MainActor func request(_ host: any AppleHost) async throws {
        try host.requireUsageText("NSBluetoothAlwaysUsageDescription")
        let asker = Self.made ?? BluetoothAsker()
        Self.made = asker
        await asker.request()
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
