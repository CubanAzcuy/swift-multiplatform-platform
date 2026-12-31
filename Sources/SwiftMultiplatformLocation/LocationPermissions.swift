/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Location. Naming one of these is what adds it, and on Apple CoreLocation with it, to the app.
@_exported import SwiftMultiplatformPlatformBridge

public extension AppPermission {
    static var locationWhenInUse: AppPermission {
        #if canImport(Darwin)
        _ = LocationPermission.added
        #elseif os(Linux)
        _ = LocationPortalPermission.added
        #endif
        return AppPermission(name: "locationWhenInUse")
    }
    static var locationAlways: AppPermission {
        #if canImport(Darwin)
        _ = LocationPermission.added
        #elseif os(Linux)
        _ = LocationPortalPermission.added
        #endif
        return AppPermission(name: "locationAlways")
    }
}
