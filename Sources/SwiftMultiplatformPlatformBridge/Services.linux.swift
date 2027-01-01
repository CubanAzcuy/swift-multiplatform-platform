/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Links, share, notifications and the camera, each through its portal.
#if os(Linux) || os(macOS)     // macOS only for the tests
#if os(Linux)
import Glibc
import SwiftMultiplatformFoundation
#else
import Darwin
import Foundation
#endif
import SwiftMultiplatformRuntime

/// The calls themselves. "" is the parent window: the dialogs are not tied to the app's.
enum PortalCalls {
    static func openUri(_ uri: String, token: String) -> PortalCall {
        PortalCall("OpenURI", "OpenURI", [.string(""), .string(uri), .dict(["handle_token": .string(token)])])
    }
    /// The portal refuses file uris: a file goes over as its descriptor.
    static func openFile(_ descriptor: Int32, token: String) -> PortalCall {
        PortalCall("OpenURI", "OpenFile", [.string(""), .fd(descriptor), .dict(["handle_token": .string(token)])])
    }
    static func composeEmail(subject: String, body: String, token: String) -> PortalCall {
        PortalCall("Email", "ComposeEmail", [.string(""), .dict(["handle_token": .string(token), "subject": .string(subject),
                                                                 "body": .string(body)])])
    }
    static func mailto(subject: String, body: String) -> String {
        "mailto:?subject=" + encoded(subject) + "&body=" + encoded(body)
    }
    private static func encoded(_ text: String) -> String {
        let plain = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)
        let digits = Array("0123456789ABCDEF".utf8)
        var out: [UInt8] = []
        for b in text.utf8 { if plain.contains(b) { out.append(b) } else { out += [37, digits[Int(b >> 4)], digits[Int(b & 15)]] } }
        return String(decoding: out, as: UTF8.self)
    }
    static let notificationPrefix = "dev.swiftmultiplatform."
    static func addNotification(id: Int, title: String, body: String, high: Bool) -> PortalCall {
        PortalCall("Notification", "AddNotification", [.string(notificationPrefix + String(id)), .dict([
            "title": .string(title), "body": .string(body), "priority": .string(high ? "high" : "normal"),
            "default-action": .string("open")])])
    }
    static func removeNotification(id: Int) -> PortalCall {
        PortalCall("Notification", "RemoveNotification", [.string(notificationPrefix + String(id))])
    }
    /// The id of the app's notification that was tapped.
    static func tap(_ signal: PortalSignal) -> Int? {
        guard signal.interface == "org.freedesktop.portal.Notification", signal.member == "ActionInvoked",
              case let .string(name)? = signal.arguments.first, name.hasPrefix(notificationPrefix) else { return nil }
        return Int(name.dropFirst(notificationPrefix.count))
    }
}

/// The notifications' own connection: the portal tells a tap to the connection that posted, so this one stays and listens.
final class LinuxNotifier: @unchecked Sendable {
    private let connect: @Sendable () throws -> any PortalConnection
    /// Set before the first post.
    var tapped: @Sendable (Int) -> Void = { _ in }
    private let queue = DispatchQueue(label: "swiftmultiplatform.platform.notifications")
    // Used on the queue only.
    private var connection: (any PortalConnection)?
    private var listening = false

    init(connect: @escaping @Sendable () throws -> any PortalConnection) { self.connect = connect }

    /// Sends on the queue, and waits for the portal's reply.
    func send(_ call: PortalCall) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                continuation.resume(with: Result {
                    let open = try connection ?? connect()
                    connection = open
                    _ = try open.call(call)
                    if !listening {
                        listening = true
                        listen()
                    }
                })
            }
        }
    }
    private func listen() {
        queue.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
            guard let self, let connection = self.connection else { return }
            do {
                for signal in try connection.signals(waiting: 0) {
                    if let id = PortalCalls.tap(signal) { self.tapped(id) }
                }
                self.listen()
            } catch {
                self.connection = nil      // the next post connects again
                self.listening = false
            }
        }
    }
}

extension LinuxPlatformTransport {
    private func open(_ link: String) async throws {
        guard let url = URL(string: link), url.scheme != nil else { throw PlatformError(code: "failed", message: "Not a link") }
        let response: PortalResponse
        if url.isFileURL {
            let path = url.path
            response = try await portals { portals in
                let file = fopen(path, "rb")
                guard let file else { throw LinuxFiles.failure("failed", path) }
                defer { fclose(file) }
                return try portals.request(PortalCalls.openFile(fileno(file), token: PortalCall.token()))
            }
        } else {
            let uri = url.absoluteString
            response = try await portals { try $0.request(PortalCalls.openUri(uri, token: PortalCall.token())) }
        }
        // 1: the user closed the desktop's choice of an app.
        if response.code > 1 { throw PlatformError(code: "failed", message: "Nothing opens \(link)") }
    }

    /// There is no share sheet: the text goes into a new mail.
    private func share(_ body: String, subject: String) async throws {
        let response = try? await portals { try $0.request(PortalCalls.composeEmail(subject: subject, body: body, token: PortalCall.token())) }
        if let response, response.code <= 1 { return }
        try await open(PortalCalls.mailto(subject: subject, body: body))
    }

    private func post(id: Int, title: String, body: String, high: Bool) async {
        do { try await notifier.send(PortalCalls.addNotification(id: id, title: title, body: body, high: high)) }
        catch { services.notify(PortalCalls.notificationPrefix + String(id), title, body) }
    }

    func addServices() {
        capabilities["link.open"] = { [unowned self] input in
            try await open(input.portalString ?? "")
            return .null
        }
        capabilities["share.text"] = { [unowned self] input in
            try await share(input[portal: "text"].portalString ?? "", subject: input[portal: "subject"].portalString ?? "")
            return .null
        }
        capabilities["notifications.channel"] = { [unowned self] input in
            guard let id = input[portal: "id"].portalString else { return .null }
            if case .bool(true) = input[portal: "high"] { important.insert(id) } else { important.remove(id) }
            return .null
        }
        // The portal has no later time: a delayed one is posted by the app, if it still runs then.
        capabilities["notifications.post"] = { [unowned self] input in
            let id = input[portal: "id"].portalInt ?? 0, delay = input[portal: "delay"].portalInt ?? 0
            let title = input[portal: "title"].portalString ?? "", body = input[portal: "text"].portalString ?? ""
            let high = important.contains(input[portal: "channel"].portalString ?? "")
            later.removeValue(forKey: id)?.cancel()
            if delay <= 0 {
                await post(id: id, title: title, body: body, high: high)
            } else {
                later[id] = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
                    if !Task.isCancelled { await self?.post(id: id, title: title, body: body, high: high) }
                }
            }
            return .null
        }
        capabilities["notifications.cancel"] = { [unowned self] input in
            let id = input.portalInt ?? 0
            later.removeValue(forKey: id)?.cancel()
            try? await notifier.send(PortalCalls.removeNotification(id: id))
            return .null
        }
        capabilities["camera.pipeWireRemote"] = { [unowned self] _ in .int(Int64(try await cameraRemote())) }
    }

    /// Asks for the camera, then gives a descriptor of the PipeWire connection that shows the cameras.
    @MainActor func cameraRemote() async throws -> Int32 {
        let descriptor: Int32 = try await portals { portals in
            guard try CameraPortalPermission().ask(portals) == 0 else { throw PlatformError(code: "denied", message: "The camera was refused") }
            guard case let .fd(descriptor)? = try portals.call(CameraPortalPermission.remote).first else {
                throw PlatformError(code: "protocol", message: "No PipeWire remote")
            }
            return descriptor
        }
        answered["camera"] = .granted
        return descriptor
    }
}

#if os(Linux)
public extension PlatformBridge {
    /// Linux only. Asks for the camera, then gives a descriptor of the PipeWire connection that shows the cameras, for a
    /// PipeWire client such as GStreamer's `pipewiresrc fd=`. The caller closes it.
    func openCameraRemote() async throws -> Int32 {
        guard case let .int(descriptor) = try await capabilities.invoke("camera.pipeWireRemote") else {
            throw PlatformError(code: "protocol", message: "No descriptor")
        }
        return Int32(descriptor)
    }
}
#endif
#endif
