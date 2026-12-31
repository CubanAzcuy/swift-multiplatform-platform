/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Bluetooth. Naming the permission is what adds it, and CoreBluetooth with it, to the app.
@_exported import SwiftMultiplatformPlatformBridge

public extension AppPermission {
    static var bluetooth: AppPermission {
        #if canImport(Darwin)
        _ = BluetoothPermission.added
        #endif
        return AppPermission(name: "bluetooth")
    }
}
