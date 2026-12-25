/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Local notifications. Apple has no channels: what a channel says about importance is kept and put on each notification.
#if canImport(Darwin)
import Foundation
import SwiftMultiplatformRuntime
import UserNotifications

/// Takes the taps, and shows notifications while the app is in front. The app may have set a delegate of its own before: what
/// is not the bridge's goes to it.
final class AppleNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = AppleNotificationDelegate()
    static let prefix = "dev.swiftmultiplatform."
    private weak var other: UNUserNotificationCenterDelegate?
    // On the main thread only.
    private var listeners: [Int: @MainActor (Int) -> Void] = [:]
    private var waiting: [Int] = []
    private var next = 0

    func install(on center: UNUserNotificationCenter) {
        if center.delegate === self { return }
        other = center.delegate
        center.delegate = self
    }
    /// Taps made before anyone listened are handed to the first one: the tap may be what started the app.
    @MainActor func listen(_ listener: @escaping @MainActor (Int) -> Void) -> @MainActor () -> Void {
        next += 1
        let token = next
        listeners[token] = listener
        let early = waiting
        waiting = []
        early.forEach(listener)
        return { self.listeners[token] = nil }
    }
    @MainActor func tapped(_ id: Int) {
        if listeners.isEmpty { waiting.append(id) } else { listeners.values.forEach { $0(id) } }
    }
    static func id(_ identifier: String) -> Int? {
        identifier.hasPrefix(prefix) ? Int(identifier.dropFirst(prefix.count)) : nil
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Another's notification is as without the bridge: the earlier delegate's answer, else not shown in the foreground.
        if Self.id(notification.request.identifier) == nil {
            if let other, other.responds(to: #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:willPresent:withCompletionHandler:))) {
                other.userNotificationCenter?(center, willPresent: notification, withCompletionHandler: completionHandler)
            } else { completionHandler([]) }
            return
        }
        #if os(tvOS)
        completionHandler([.badge])
        #else
        completionHandler([.banner, .list, .sound])
        #endif
    }
    #if !os(tvOS)
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        guard let id = Self.id(response.notification.request.identifier) else {
            if let other, other.responds(to: #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:didReceive:withCompletionHandler:))) {
                other.userNotificationCenter?(center, didReceive: response, withCompletionHandler: completionHandler)
            } else { completionHandler() }
            return
        }
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.tapped(id) } }
        }
        completionHandler()
    }
    #endif
}

extension ApplePlatformTransport {
    /// nil in a process that is not an app (a test runner of the command line), where asking for the center ends the process.
    var notificationCenter: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" ? UNUserNotificationCenter.current() : nil
    }

    func addNotifications() {
        notificationCenter.map { AppleNotificationDelegate.shared.install(on: $0) }
        var important: Set<String> = []
        capabilities["notifications.channel"] = { input in
            guard let id = input[apple: "id"].appleString else { return .null }
            if input[apple: "high"].appleBool { important.insert(id) } else { important.remove(id) }
            return .null
        }
        capabilities["notifications.post"] = { [unowned self] input in
            #if os(tvOS)
            throw PlatformError(code: "unsupported", message: "Apple TV shows no notifications, only a badge on the app's icon")
            #else
            guard let center = notificationCenter, await status(AppPermission.notifications.rawValue) == .granted else {
                throw PlatformError(code: "denied", message: "Notifications are off")
            }
            let content = UNMutableNotificationContent()
            content.title = input[apple: "title"].appleString ?? ""
            content.body = input[apple: "text"].appleString ?? ""
            content.sound = .default
            let channel = input[apple: "channel"].appleString ?? ""
            content.threadIdentifier = channel
            if important.contains(channel) { content.interruptionLevel = .timeSensitive }
            let delay = input[apple: "delay"].appleInt ?? 0
            let trigger = delay > 0 ? UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(delay), repeats: false) : nil
            let identifier = AppleNotificationDelegate.prefix + String(input[apple: "id"].appleInt ?? 0)
            try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
            return .null
            #endif
        }
        capabilities["notifications.cancel"] = { [unowned self] input in
            let identifiers = [AppleNotificationDelegate.prefix + String(input.appleInt ?? 0)]
            notificationCenter?.removePendingNotificationRequests(withIdentifiers: identifiers)
            #if !os(tvOS)
            notificationCenter?.removeDeliveredNotifications(withIdentifiers: identifiers)
            #endif
            return .null
        }
        events["notifications.tap"] = { _, emit in
            AppleNotificationDelegate.shared.listen { emit(.int(Int64($0))) }
        }
    }
}
#endif
