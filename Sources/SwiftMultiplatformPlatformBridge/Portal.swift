/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// The words of xdg-desktop-portal: what is asked and what comes back. Plain values, so that tests need no desktop.
#if os(Linux) || os(macOS)     // macOS only for the tests
#if os(Linux)
import SwiftMultiplatformFoundation
#else
import Foundation
#endif

/// A value of D-Bus, as far as the portals use it. A variant is read and written as what it holds.
package indirect enum DBusValue: Equatable, Sendable {
    case bool(Bool), uint32(UInt32), int(Int64), string(String), path(String)
    /// A file descriptor. One that was read belongs to the reader.
    case fd(Int32)
    /// a{sv}
    case dict([String: DBusValue])
    /// Read only.
    case array([DBusValue])
}

/// One method call to the portal's service.
package struct PortalCall: Equatable, Sendable {
    package static let desktop = "/org/freedesktop/portal/desktop"
    package let interface: String, method: String, arguments: [DBusValue], path: String

    package init(interface: String, method: String, arguments: [DBusValue], path: String = PortalCall.desktop) {
        self.interface = interface; self.method = method; self.arguments = arguments; self.path = path
    }
    /// A method of org.freedesktop.portal.<portal>.
    package init(_ portal: String, _ method: String, _ arguments: [DBusValue], path: String = PortalCall.desktop) {
        self.init(interface: "org.freedesktop.portal." + portal, method: method, arguments: arguments, path: path)
    }
    package static func property(_ portal: String, _ name: String) -> PortalCall {
        PortalCall(interface: "org.freedesktop.DBus.Properties", method: "Get",
                   arguments: [.string("org.freedesktop.portal." + portal), .string(name)])
    }
    /// A name for a request or a session that no other has: letters, digits and "_".
    package static func token() -> String { "swiftmultiplatform_" + UUID().uuidString.filter { $0 != "-" } }
}

package struct PortalSignal: Equatable, Sendable {
    package let path: String, interface: String, member: String, arguments: [DBusValue]
    package init(path: String, interface: String, member: String, arguments: [DBusValue]) {
        self.path = path; self.interface = interface; self.member = member; self.arguments = arguments
    }
}

/// How a request ended. `code`: 0 done, 1 the user said no, 2 ended some other way.
package struct PortalResponse: Equatable, Sendable {
    package let code: UInt32, results: [String: DBusValue]
    package init(code: UInt32, results: [String: DBusValue] = [:]) { self.code = code; self.results = results }
    /// nil when the signal is not the answer to the request at `handle`.
    package init?(_ signal: PortalSignal, handle: String) {
        guard signal.path == handle, signal.interface == "org.freedesktop.portal.Request", signal.member == "Response",
              case let .uint32(code)? = signal.arguments.first else { return nil }
        self.code = code
        if signal.arguments.count > 1, case let .dict(results) = signal.arguments[1] { self.results = results } else { results = [:] }
    }
}

/// One connection to the session bus, for one thread at a time. Closing it ends the sessions made on it.
package protocol PortalConnection: AnyObject {
    /// The reply's values.
    func call(_ call: PortalCall) throws -> [DBusValue]
    /// The signals that have come for this connection, after waiting up to `milliseconds` for one.
    func signals(waiting milliseconds: Int32) throws -> [PortalSignal]
}

package extension PortalConnection {
    /// Calls a method that answers through a request object, and waits for that answer: as long as its dialog is up.
    func request(_ call: PortalCall) throws -> PortalResponse {
        guard case let .path(handle)? = try self.call(call).first else {
            throw PlatformError(code: "protocol", message: "\(call.method) gave no request")
        }
        while true {
            for signal in try signals(waiting: 200) {
                if let response = PortalResponse(signal, handle: handle) { return response }
            }
        }
    }
}
#endif
