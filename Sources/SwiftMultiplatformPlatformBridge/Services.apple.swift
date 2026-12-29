/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Content, share, links, the screen and the network.
#if canImport(Darwin)
import Foundation
import SwiftMultiplatformRuntime
import Network
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
#if canImport(SafariServices) && os(iOS)
import SafariServices
#endif

/// The files the bridge makes and copies for the app. In Caches, so the system may free them when the app is not running.
enum SharedFiles {
    static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ComposeShared", isDirectory: true)
    }
    /// A place for a file of this name, in a folder of its own so that two of the same name stay apart.
    static func place(_ name: String) throws -> URL {
        let own = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let last = (name as NSString).lastPathComponent
        return own.appendingPathComponent(last.isEmpty || last == "/" || last == ".." ? "file" : last)
    }
    private static let bookmarks = "dev.swiftmultiplatform.platform.bookmarks"
    /// A file outside the app, chosen in a document picker: kept, so that it can be read and written later too.
    static func keep(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let bookmark = try? url.bookmarkData() else { return }
        var all = UserDefaults.standard.dictionary(forKey: bookmarks) ?? [:]
        all[url.absoluteString] = bookmark
        UserDefaults.standard.set(all, forKey: bookmarks)
    }
    /// Runs `work` with the file of `uri`.
    static func open<T>(_ uri: String, failing code: String = "read", _ work: (URL) throws -> T) throws -> T {
        guard var url = URL(string: uri), url.isFileURL else { throw PlatformError(code: "read", message: "Not a file uri: \(uri)") }
        if let bookmark = UserDefaults.standard.dictionary(forKey: bookmarks)?[uri] as? Data {
            var stale = false
            url = (try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)) ?? url
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Android's codes: what the file system refuses is "read" or "write".
        do { return try work(url) }
        catch let error as PlatformError { throw error }
        catch { throw PlatformError(code: code, message: error.localizedDescription) }
    }
    static func mimeType(_ url: URL) -> String {
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }
}

#if canImport(UIKit)
/// The view controller to present on: the top one of the app's window.
@MainActor func presentingController() throws -> UIViewController {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let windows = (scenes.filter { $0.activationState == .foregroundActive } + scenes).flatMap(\.windows)
    var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
    while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
    guard let top else { throw PlatformError(code: "noActivity", message: "No window to present on") }
    return top
}
#endif

extension ApplePlatformTransport {
    func addServices() {
        capabilities["content.createFile"] = { input in .string(try SharedFiles.place(input.appleString ?? "file").absoluteString) }
        capabilities["content.read"] = { input in
            let uri = input[apple: "uri"].appleString ?? "", max = input[apple: "maxBytes"].appleInt ?? 0
            return try await Task.detached {
                try SharedFiles.open(uri) { url in
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let bytes = [UInt8](try handle.read(upToCount: Swift.max(max, 0)) ?? Data())
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? bytes.count
                    return BinaryValue.map(["name": .string(url.lastPathComponent), "mimeType": .string(SharedFiles.mimeType(url)),
                                            "size": .int(Int64(size)), "bytes": .bytes(bytes)])
                }
            }.value
        }
        capabilities["content.write"] = { input in
            let uri = input[apple: "uri"].appleString ?? ""
            guard case let .bytes(bytes) = input[apple: "bytes"] else { throw PlatformError(code: "write", message: "No bytes") }
            try await Task.detached { try SharedFiles.open(uri, failing: "write") { try Data(bytes).write(to: $0) } }.value
            return .null
        }

        capabilities["share.text"] = { input in
            #if canImport(UIKit) && !os(tvOS)
            let sheet = UIActivityViewController(activityItems: [input[apple: "text"].appleString ?? ""], applicationActivities: nil)
            if let subject = input[apple: "subject"].appleString, !subject.isEmpty { sheet.setValue(subject, forKey: "subject") }
            let top = try presentingController()
            // iPad and Mac show it as a popover, which needs a place.
            sheet.popoverPresentationController?.sourceView = top.view
            sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
            sheet.popoverPresentationController?.permittedArrowDirections = []
            top.present(sheet, animated: true)
            return .null
            #elseif canImport(AppKit)
            guard let view = (NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first(where: \.isVisible))?.contentView else {
                throw PlatformError(code: "noActivity", message: "No window to present on")
            }
            let sheet = NSSharingServicePicker(items: [input[apple: "text"].appleString ?? ""])
            sheet.show(relativeTo: CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1), of: view, preferredEdge: .minY)
            return .null
            #else
            throw PlatformError.unsupported
            #endif
        }
        capabilities["link.open"] = { input in
            guard let url = URL(string: input.appleString ?? "") else { throw PlatformError(code: "failed", message: "Not a link") }
            #if canImport(UIKit)
            #if os(iOS) && !targetEnvironment(macCatalyst)
            // Over the app, as a custom tab is on Android.
            if url.scheme == "http" || url.scheme == "https" {
                try presentingController().present(SFSafariViewController(url: url), animated: true)
                return .null
            }
            #endif
            if await UIApplication.shared.open(url) { return .null }
            #elseif canImport(AppKit)
            // A text without a scheme is no link, though NSWorkspace would look for a file of that name.
            if url.scheme != nil, NSWorkspace.shared.open(url) { return .null }
            #endif
            throw PlatformError(code: "failed", message: "Nothing opens \(url.absoluteString)")
        }

        var activity: NSObjectProtocol?
        capabilities["screen.keepOn"] = { input in
            #if targetEnvironment(macCatalyst) || !canImport(UIKit)
            // A Mac has no idle timer of the app's; it is asked to leave the display on.
            if input.appleBool, activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Keep the screen on")
            } else if !input.appleBool, let held = activity {
                ProcessInfo.processInfo.endActivity(held)
                activity = nil
            }
            #else
            UIApplication.shared.isIdleTimerDisabled = input.appleBool
            #endif
            return .null
        }

        events["connectivity"] = { _, emit in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                let value = BinaryValue.map(["connected": .bool(path.status == .satisfied), "metered": .bool(path.isExpensive)])
                DispatchQueue.main.async { MainActor.assumeIsolated { emit(value) } }
            }
            monitor.start(queue: DispatchQueue(label: "dev.swiftmultiplatform.platform.connectivity"))
            return { monitor.cancel() }
        }
    }
}
#endif
