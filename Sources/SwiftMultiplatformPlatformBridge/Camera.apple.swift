/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// TakePicture: the system's camera on iPhone and iPad, a capture screen on a Mac and on Apple TV (with an iPhone or iPad as the
// camera). The answer says whether the file of the given uri was written. Nothing here records sound: films, on the same screens,
// are SwiftMultiplatformCapture's.
#if canImport(Darwin)
import AVFoundation
import Foundation
import SwiftMultiplatformRuntime
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
#if os(tvOS)
import AVKit
#endif

/// What a capture screen makes: a picture here, a film in SwiftMultiplatformCapture.
@MainActor package protocol CaptureKind: AnyObject {
    /// The shutter's.
    var title: String { get }
    /// What the system's camera screen is asked for (a UTType's identifier).
    var mediaType: String { get }
    /// What Info.plist has to say beyond the camera's text.
    var usageKeys: [String] { get }
    /// Asks for more than the camera, before a screen of our own.
    func prepare(_ host: any AppleHost) async throws
    /// Adds what it records with, after the camera.
    func attach(to session: AVCaptureSession) throws
    /// The shutter was pressed. Returns its new title, if it has one.
    func press(_ file: URL, _ done: @escaping @MainActor (Result<Bool, Error>) -> Void) -> String?
}

@MainActor final class PictureKind: NSObject, CaptureKind, AVCapturePhotoCaptureDelegate {
    private let output = AVCapturePhotoOutput()
    private var file: URL?
    private var done: (@MainActor (Result<Bool, Error>) -> Void)?
    let title = "Take picture", mediaType = UTType.image.identifier, usageKeys: [String] = []

    func prepare(_ host: any AppleHost) async throws {}
    func attach(to session: AVCaptureSession) throws { session.addOutput(output) }
    func press(_ file: URL, _ done: @escaping @MainActor (Result<Bool, Error>) -> Void) -> String? {
        self.file = file
        self.done = done
        output.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
        return nil
    }
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto picture: AVCapturePhoto, error: Error?) {
        let data = picture.fileDataRepresentation()
        DispatchQueue.main.async { [self] in
            guard let file else { return }
            done?(Result {
                guard let data, error == nil else { throw PlatformError(code: "failed", message: error?.localizedDescription ?? "No picture") }
                try data.write(to: file)
                return true
            })
        }
    }
}

#if canImport(UIKit)

#if os(iOS) && !targetEnvironment(macCatalyst)
private final class SystemCamera: PickerWaiter<Bool>, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    var file: URL!
    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        finish(Result {
            try? FileManager.default.removeItem(at: file)
            if let movie = info[.mediaURL] as? URL {
                try FileManager.default.moveItem(at: movie, to: file)
            } else if let jpeg = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.95) {
                try jpeg.write(to: file)
            } else {
                return false
            }
            return true
        })
    }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
        cancel()
    }
}
#endif

#if targetEnvironment(macCatalyst) || os(tvOS)
/// A preview, a shutter and a cancel button: where there is no camera screen of the system's.
private final class CaptureScreen: UIViewController {
    private let session = AVCaptureSession()
    private let kind: any CaptureKind
    private let file: URL
    private let done: (Result<Bool, Error>) -> Void
    private var answered = false
    // One queue, so that a stop never overtakes the start and leaves the camera on.
    private let queue = DispatchQueue(label: "dev.swiftmultiplatform.platform.capture", qos: .userInitiated)
    private let shutter = UIButton(type: .system)
    private var preview: AVCaptureVideoPreviewLayer?

    init(file: URL, kind: any CaptureKind, device: AVCaptureDevice, done: @escaping (Result<Bool, Error>) -> Void) throws {
        self.file = file
        self.done = done
        self.kind = kind
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        session.addInput(try AVCaptureDeviceInput(device: device))
        try kind.attach(to: session)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspect
        view.layer.addSublayer(preview)
        self.preview = preview
        shutter.setTitle(kind.title, for: .normal)
        shutter.addTarget(self, action: #selector(take), for: .primaryActionTriggered)
        let cancel = UIButton(type: .system)
        cancel.setTitle("Cancel", for: .normal)
        cancel.addTarget(self, action: #selector(giveUp), for: .primaryActionTriggered)
        let bar = UIStackView(arrangedSubviews: [cancel, shutter])
        bar.spacing = 48
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        NSLayoutConstraint.activate([bar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                                     bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24)])
        // No picture without a running session: that raises an exception.
        shutter.isEnabled = false
        queue.async { [session, weak self] in
            session.startRunning()
            DispatchQueue.main.async { self?.shutter.isEnabled = true }
        }
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        finish(.success(false))     // closed by someone else
        queue.async { [session] in session.stopRunning() }
    }
    private func finish(_ result: Result<Bool, Error>) {
        guard !answered else { return }
        answered = true
        done(result)
    }
    private func close(_ result: Result<Bool, Error>) {
        finish(result)
        dismiss(animated: true)
    }
    @objc private func giveUp() { close(.success(false)) }
    @objc private func take() {
        if let title = kind.press(file, { [weak self] result in self?.close(result) }) { shutter.setTitle(title, for: .normal) }
    }
}
#endif

#if os(tvOS)
/// Apple TV's own screen for connecting an iPhone or iPad as the camera.
private final class ContinuityCameraPick: NSObject, AVContinuityDevicePickerViewControllerDelegate {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var held: ContinuityCameraPick?     // the picker's delegate is weak
    @MainActor static func run() async throws -> Bool {
        let top = try presentingController()
        let pick = ContinuityCameraPick()
        let picker = AVContinuityDevicePickerViewController()
        picker.delegate = pick
        return await withCheckedContinuation { continuation in
            pick.continuation = continuation
            pick.held = pick
            top.present(picker, animated: true)
        }
    }
    private func finish(_ connected: Bool) { continuation?.resume(returning: connected); continuation = nil; held = nil }
    func continuityDevicePicker(_ pickerViewController: AVContinuityDevicePickerViewController, didConnect device: AVContinuityDevice) { finish(true) }
    func continuityDevicePickerDidCancel(_ pickerViewController: AVContinuityDevicePickerViewController) { finish(false) }
}
#endif
#elseif canImport(AppKit)
/// The same screen for an app on AppKit: a sheet on the app's window, or a window of its own where there is none.
@MainActor final class CaptureWindow: NSObject, NSWindowDelegate {
    private static var open: Set<CaptureWindow> = []      // a window holds its delegate weakly
    private let session = AVCaptureSession()
    private let kind: any CaptureKind
    // One queue, so that a stop never overtakes the start and leaves the camera on.
    private let queue = DispatchQueue(label: "dev.swiftmultiplatform.platform.capture", qos: .userInitiated)
    private let file: URL
    private var done: ((Result<Bool, Error>) -> Void)?
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 520), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    let shutter = NSButton(title: "", target: nil, action: nil), cancel = NSButton(title: "Cancel", target: nil, action: nil)

    /// Without a device nothing is captured: for tests.
    init(file: URL, kind: any CaptureKind, device: AVCaptureDevice?, done: @escaping (Result<Bool, Error>) -> Void) throws {
        self.file = file
        self.kind = kind
        self.done = done
        super.init()
        if let device {
            session.addInput(try AVCaptureDeviceInput(device: device))
            try kind.attach(to: session)
        }
        let content = NSView(), picture = NSView()
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspect
        preview.backgroundColor = .black
        picture.layer = preview
        picture.wantsLayer = true
        shutter.title = kind.title
        shutter.keyEquivalent = "\r"
        shutter.target = self
        shutter.action = #selector(take)
        shutter.isEnabled = false             // no picture without a running session: that raises an exception
        cancel.keyEquivalent = "\u{1b}"
        cancel.target = self
        cancel.action = #selector(giveUp)
        let bar = NSStackView(views: [cancel, shutter])
        bar.spacing = 12
        for v in [picture, bar] { v.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(v) }
        NSLayoutConstraint.activate([picture.topAnchor.constraint(equalTo: content.topAnchor), picture.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                                     picture.trailingAnchor.constraint(equalTo: content.trailingAnchor), picture.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -16),
                                     bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20), bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)])
        window.contentView = content
        window.contentMinSize = NSSize(width: 360, height: 280)
        window.title = shutter.title
        window.isReleasedWhenClosed = false
        window.delegate = self
    }
    func show() {
        Self.open.insert(self)
        if let parent = NSApplication.shared.keyWindow { parent.beginSheet(window) } else { window.center(); window.makeKeyAndOrderFront(nil) }
        queue.async { [session, weak self] in
            session.startRunning()
            DispatchQueue.main.async { self?.shutter.isEnabled = true }
        }
    }
    private func close(_ result: Result<Bool, Error>) {
        guard let answer = done else { return }
        done = nil
        if let parent = window.sheetParent { parent.endSheet(window) }
        window.orderOut(nil)
        queue.async { [session] in session.stopRunning() }
        Self.open.remove(self)
        answer(result)
    }
    func windowWillClose(_ notification: Notification) { close(.success(false)) }
    @objc private func giveUp() { close(.success(false)) }
    @objc private func take() {
        if let title = kind.press(file, { [weak self] result in self?.close(result) }) { shutter.title = title }
    }
}
#endif

extension ApplePlatformTransport {
    func addCamera() {
        #if canImport(UIKit) || canImport(AppKit)
        contracts["camera.takePicture"] = { [unowned self] input in .bool(try await capture(to: input.appleString ?? "", PictureKind())) }
        #endif
    }

    @MainActor func capture(to uri: String, _ kind: any CaptureKind) async throws -> Bool {
        #if canImport(UIKit) || canImport(AppKit)
        guard let file = URL(string: uri), file.isFileURL else { throw PlatformError(code: "failed", message: "Not a file uri: \(uri)") }
        try requireUsageText("NSCameraUsageDescription")
        for key in kind.usageKeys { try requireUsageText(key) }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            throw PlatformError(code: "unavailable", message: "This device has no camera")
        }
        #endif
        switch try await request(AppPermission.camera.rawValue) {
        case .granted: break
        case .unavailable: throw PlatformError(code: "unavailable", message: "This device has no camera")
        default: throw PlatformError(code: "denied", message: "No camera permission")
        }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        let waiter = SystemCamera(nothing: false)
        waiter.file = file
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.mediaTypes = [kind.mediaType]
        camera.delegate = waiter
        return try await waiter.present(camera)
        #else
        try await kind.prepare(self)
        var device = AVCaptureDevice.default(for: .video)
        #if os(tvOS)
        if device == nil {
            guard AVContinuityDevicePickerViewController.isSupported else {
                throw PlatformError(code: "unavailable", message: "This Apple TV cannot use an iPhone as a camera")
            }
            if try await !ContinuityCameraPick.run() { return false }
            device = AVCaptureDevice.default(for: .video)
        }
        #endif
        guard let device else { throw PlatformError(code: "unavailable", message: "No camera") }
        #if canImport(UIKit)
        let top = try presentingController()
        #endif
        return try await withCheckedThrowingContinuation { continuation in
            do {
                #if canImport(UIKit)
                top.present(try CaptureScreen(file: file, kind: kind, device: device) { continuation.resume(with: $0) }, animated: true)
                #else
                try CaptureWindow(file: file, kind: kind, device: device) { continuation.resume(with: $0) }.show()
                #endif
            } catch { continuation.resume(throwing: error) }
        }
        #endif
        #else
        throw PlatformError.unsupported
        #endif
    }
}
#endif
