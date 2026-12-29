/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// The photo picker (PHPicker: its own process, so it needs no permission) and the document pickers. Results are file uris of the
// app's own copies, or of a new document; `readDocument` and `writeDocument` take them as they take Android's content uris.
#if canImport(Darwin)
import Foundation
import SwiftMultiplatformRuntime
import UniformTypeIdentifiers
#if canImport(UIKit) && !os(tvOS)
import PhotosUI
import UIKit

/// Lives until the screen it was made for has answered, once.
@MainActor class PickerWaiter<T>: NSObject, UIAdaptivePresentationControllerDelegate {
    private var continuation: CheckedContinuation<T, Error>?
    private var held: PickerWaiter<T>?
    private let nothing: T
    init(nothing: T) { self.nothing = nothing }

    func present(_ controller: UIViewController) async throws -> T {
        let top = try presentingController()
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            held = self
            controller.presentationController?.delegate = self
            top.present(controller, animated: true)
            // Refused (the screen on top is just leaving): no delegate is ever called. A picker of another process is not
            // presented at once, so it is watched for a while.
            Task { @MainActor [weak self, weak controller] in
                for _ in 0..<20 {
                    if controller?.presentingViewController != nil { return }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                self?.finish(.failure(PlatformError(code: "noActivity", message: "The screen could not be presented")))
            }
        }
    }
    func finish(_ result: Result<T, Error>) {
        continuation?.resume(with: result)
        continuation = nil
        held = nil
    }
    func finish(_ value: T) { finish(.success(value)) }
    func cancel() { finish(nothing) }
    // Swiped away.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { cancel() }
}

private final class MediaPick: PickerWaiter<[String]>, PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        Task { @MainActor in
            do {
                var uris: [String] = []
                for result in results { uris.append(try await Self.copy(result.itemProvider)) }
                finish(uris)
            } catch { finish(.failure(PlatformError(code: "read", message: error.localizedDescription))) }
        }
    }
    /// The picker's file is gone when this returns, so the app gets a copy.
    private static func copy(_ provider: NSItemProvider) async throws -> String {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        guard let type = types.first(where: { $0.conforms(to: .image) || $0.conforms(to: .movie) }) ?? types.first else {
            throw PlatformError(code: "read", message: "The item has no file")
        }
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                do {
                    guard let url else { throw error ?? PlatformError(code: "read", message: "The item has no file") }
                    let copy = try SharedFiles.place(url.lastPathComponent)
                    try FileManager.default.copyItem(at: url, to: copy)
                    continuation.resume(returning: copy.absoluteString)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}

private final class DocumentPick: PickerWaiter<BinaryValue>, UIDocumentPickerDelegate {
    var chosen: (URL) throws -> String = { $0.absoluteString }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return cancel() }
        finish(Result { .string(try chosen(url)) })
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { cancel() }
}
#elseif !canImport(UIKit) && canImport(AppKit)
import AppKit

/// An open or save panel: a sheet on the app's window, or a window of its own where there is none. False: cancelled.
@MainActor private func choose(_ panel: NSSavePanel) async -> Bool {
    if let window = NSApplication.shared.keyWindow { return await panel.beginSheetModal(for: window) == .OK }
    return await panel.begin() == .OK
}
/// The app's own copies of the files, which stay readable.
private func copies(_ urls: [URL]) async throws -> [String] {
    try await Task.detached {
        try urls.map { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let copy = try SharedFiles.place(url.lastPathComponent)
                try FileManager.default.copyItem(at: url, to: copy)
                return copy.absoluteString
            } catch { throw PlatformError(code: "read", message: error.localizedDescription) }
        }
    }.value
}
#endif

/// Android asks for documents by MIME type, with `*` for any.
func contentTypes(_ mimeTypes: [String]) -> [UTType] {
    let types = mimeTypes.compactMap { mime -> UTType? in
        switch mime {
        case "*/*": return .item
        case "image/*": return .image
        case "video/*": return .movie
        case "audio/*": return .audio
        case "text/*": return .text
        default: return UTType(mimeType: mime)
        }
    }
    return types.isEmpty ? [.item] : types
}

extension ApplePlatformTransport {
    func addPickers() {
        #if canImport(UIKit) && !os(tvOS)
        let media: Call = { input in
            var configuration = PHPickerConfiguration()
            configuration.selectionLimit = input[apple: "max"].appleInt ?? 1
            configuration.preferredAssetRepresentationMode = .compatible
            switch input[apple: "type"].appleString {
            case "videoOnly": configuration.filter = .videos
            case "imageAndVideo": configuration.filter = .any(of: [.images, .videos])
            default: configuration.filter = .images
            }
            let waiter = MediaPick(nothing: [])
            let picker = PHPickerViewController(configuration: configuration)
            picker.delegate = waiter
            return .list(try await waiter.present(picker).map { .string($0) })
        }
        contracts["media.pick"] = media
        contracts["media.pickMultiple"] = media
        contracts["document.open"] = { input in
            let waiter = DocumentPick(nothing: .null)
            // A copy of the app's own: it stays readable.
            waiter.chosen = { url in
                let copy = try SharedFiles.place(url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: copy)
                return copy.absoluteString
            }
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes(input.appleStrings), asCopy: true)
            picker.delegate = waiter
            return try await waiter.present(picker)
        }
        contracts["document.create"] = { input in
            // There is no picker that only asks for a place: an empty file is moved there, and written afterwards.
            let empty = try SharedFiles.place(input[apple: "name"].appleString ?? "file")
            try Data().write(to: empty)
            let waiter = DocumentPick(nothing: .null)
            waiter.chosen = { url in SharedFiles.keep(url); return url.absoluteString }
            let picker = UIDocumentPickerViewController(forExporting: [empty])
            picker.delegate = waiter
            return try await waiter.present(picker)
        }
        #elseif !canImport(UIKit) && canImport(AppKit)
        // The open panel lists the photo library too, beside the folders.
        let media: Call = { input in
            let panel = Self.mediaPanel(input)
            return .list(await choose(panel) ? try await copies(Array(panel.urls.prefix(Self.most(input)))).map { .string($0) } : [])
        }
        contracts["media.pick"] = media
        contracts["media.pickMultiple"] = media
        contracts["document.open"] = { input in
            let panel = NSOpenPanel()
            panel.allowedContentTypes = contentTypes(input.appleStrings)
            guard await choose(panel), let url = panel.url, let copy = try await copies([url]).first else { return .null }
            return .string(copy)
        }
        contracts["document.create"] = { input in
            let panel = NSSavePanel()
            panel.nameFieldStringValue = input[apple: "name"].appleString ?? "file"
            guard await choose(panel), let url = panel.url else { return .null }
            // An empty file, written afterwards.
            do { try Data().write(to: url) } catch { throw PlatformError(code: "write", message: error.localizedDescription) }
            SharedFiles.keep(url)
            return .string(url.absoluteString)
        }
        #endif
    }
    #if !canImport(UIKit) && canImport(AppKit)
    static func most(_ input: BinaryValue) -> Int {
        let max = input[apple: "max"].appleInt ?? 1
        return max > 0 ? max : .max
    }
    @MainActor static func mediaPanel(_ input: BinaryValue) -> NSOpenPanel {
        let panel = NSOpenPanel()
        switch input[apple: "type"].appleString {
        case "videoOnly": panel.allowedContentTypes = [.movie]
        case "imageAndVideo": panel.allowedContentTypes = [.image, .movie]
        default: panel.allowedContentTypes = [.image]
        }
        // 0 is any number, as in the photo picker.
        panel.allowsMultipleSelection = input[apple: "max"].appleInt ?? 1 != 1
        return panel
    }
    #endif
}
#endif
