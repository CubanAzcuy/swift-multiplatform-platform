/*
 * Copyright 2026 The Android Open Source Project
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
// Runtime permissions, one shape on every platform.
#if os(Android) || os(Linux)
import SwiftMultiplatformFoundation
#else
import Foundation
#endif
import SwiftMultiplatformRuntime

/// A permission by its name. Those of location, Bluetooth and the microphone are named by their own products
/// (SwiftMultiplatformLocation, SwiftMultiplatformBluetooth, SwiftMultiplatformCapture): an app links only what it asks for.
public struct AppPermission: RawRepresentable, Codable, Hashable, Sendable, CaseIterable {
    public let rawValue: String
    private static let names = ["camera", "microphone", "notifications", "locationWhenInUse", "locationAlways", "photosRead", "bluetooth"]

    /// Apple knows a permission of another product only once the app has named it there (`.locationWhenInUse`, not this).
    public init?(rawValue: String) {
        guard Self.names.contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }
    package init(name: String) { rawValue = name }

    public static var camera: AppPermission { AppPermission(name: "camera") }
    public static var notifications: AppPermission { AppPermission(name: "notifications") }
    public static var photosRead: AppPermission { AppPermission(name: "photosRead") }
    public static var allCases: [AppPermission] { names.map { AppPermission(name: $0) } }
}

public enum PermissionStatus: String, Codable, Equatable, Sendable {
    case granted
    case limited               // part of the photo library
    case denied                // can still ask
    case shouldShowRationale   // Android: refused once, explain before asking again
    case permanentlyDenied     // only the system's settings can change it
    case unavailable           // no such thing on this device
}

/// Android's RequestMultiplePermissions, asking for one `AppPermission`.
public struct RequestPermission: ActivityResultContract {
    public init() {}
    public var contractId: String { "permissions.request" }
    public func createInput(_ input: AppPermission) -> BinaryValue { .string(input.rawValue) }
    public func parseResult(_ value: BinaryValue) -> PermissionStatus { permissionStatus(value) }
}

func permissionStatus(_ value: BinaryValue) -> PermissionStatus {
    if case let .string(name) = value, let status = PermissionStatus(rawValue: name) { return status }
    return .unavailable
}

/// accompanist's `PermissionState`, with `AppPermission`.
public struct PermissionState {
    public let permission: AppPermission
    /// nil until the platform has said.
    public let status: PermissionStatus?
    private let request: () -> Void, settings: () -> Void

    init(permission: AppPermission, status: PermissionStatus?, request: @escaping () -> Void, settings: @escaping () -> Void) {
        self.permission = permission; self.status = status; self.request = request; self.settings = settings
    }
    public var isGranted: Bool { status == .granted || status == .limited }
    public func launchPermissionRequest() { request() }
    public func openAppSettings() { settings() }
}

/// The permission's status, asked again each time the screen is resumed (the user may come back from the settings).
public func rememberPermissionState(_ permission: AppPermission, bridge: PlatformBridge = .shared,
                                    file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
                                    onPermissionResult: @escaping (PermissionStatus) -> Void = { _ in }) -> PermissionState {
    let status = remember(AnyHashable(permission), file: file, line: line, column: column) { mutableStateOf(PermissionStatus?.none) }
    let launcher = rememberPlatformLauncher(RequestPermission(), key: "permission.\(permission.rawValue)", bridge: bridge,
                                            file: file, line: line, column: column &+ 1) { result in
        status.value = result
        onPermissionResult(result)
    }
    let ask: () -> Void = {
        guard bridge.transport != nil else {
            #if os(Android)
            status.value = .unavailable          // the bridge didn't attach: nothing was asked
            #else
            status.value = .granted              // desktops ask when the thing is first used, if at all
            #endif
            return
        }
        Task { @MainActor in
            if let value = try? await bridge.capabilities.invoke("permissions.status", .string(permission.rawValue)) {
                status.value = permissionStatus(value)
            }
        }
    }
    LifecycleResumeEffect(AnyHashable(permission), file: file, line: line, column: column &+ 2) {
        ask()
        return {}
    }
    return PermissionState(permission: permission, status: status.value, request: {
        // Where there is nothing to ask, the answer is what stands.
        if bridge.transport == nil, let now = status.value { onPermissionResult(now) } else { launcher.launch(permission) }
    }, settings: {
        Task { _ = try? await bridge.capabilities.invoke("permissions.openSettings") }
    })
}
