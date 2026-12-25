/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// TakePicture and CaptureVideo: the system's camera on iPhone and iPad, a capture screen on Mac and on Apple TV (with an iPhone
// or iPad as the camera). The answer says whether the file of the given uri was written.
#if canImport(Darwin)
import Foundation
import SwiftMultiplatformRuntime
#if canImport(UIKit)
import AVFoundation
import UIKit
import UniformTypeIdentifiers
#if os(tvOS)
import AVKit
#endif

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
private final class CaptureScreen: UIViewController, AVCapturePhotoCaptureDelegate {
    private let session = AVCaptureSession()
    private let photo = AVCapturePhotoOutput()
    private let file: URL
    private let done: (Result<Bool, Error>) -> Void
    private var answered = false
    // One queue, so that a stop never overtakes the start and leaves the camera on.
    private let queue = DispatchQueue(label: "dev.swiftmultiplatform.platform.capture", qos: .userInitiated)
    #if !os(tvOS)
    private let movie = AVCaptureMovieFileOutput()
    private let video: Bool
    #endif
    private let shutter = UIButton(type: .system)
    private var preview: AVCaptureVideoPreviewLayer?

    init(file: URL, video: Bool, device: AVCaptureDevice, done: @escaping (Result<Bool, Error>) -> Void) throws {
        self.file = file
        self.done = done
        #if !os(tvOS)
        self.video = video
        #endif
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        session.addInput(try AVCaptureDeviceInput(device: device))
        #if os(tvOS)
        session.addOutput(photo)
        #else
        if video {
            if let microphone = AVCaptureDevice.default(for: .audio) { session.addInput(try AVCaptureDeviceInput(device: microphone)) }
            session.addOutput(movie)
        } else {
            session.addOutput(photo)
        }
        #endif
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspect
        view.layer.addSublayer(preview)
        self.preview = preview
        #if os(tvOS)
        shutter.setTitle("Take picture", for: .normal)
        #else
        shutter.setTitle(video ? "Record" : "Take picture", for: .normal)
        #endif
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
        #if !os(tvOS)
        if video {
            if movie.isRecording {
                movie.stopRecording()
            } else {
                try? FileManager.default.removeItem(at: file)
                movie.startRecording(to: file, recordingDelegate: self)
                shutter.setTitle("Stop", for: .normal)
            }
            return
        }
        #endif
        photo.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
    }
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto picture: AVCapturePhoto, error: Error?) {
        let data = picture.fileDataRepresentation()
        DispatchQueue.main.async { [self] in
            close(Result {
                guard let data, error == nil else { throw PlatformError(code: "failed", message: error?.localizedDescription ?? "No picture") }
                try data.write(to: file)
                return true
            })
        }
    }
}
#if !os(tvOS)
extension CaptureScreen: AVCaptureFileOutputRecordingDelegate {
    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                                from connections: [AVCaptureConnection], error: Error?) {
        DispatchQueue.main.async { [self] in
            close(error == nil ? .success(true) : .failure(PlatformError(code: "failed", message: error?.localizedDescription ?? "")))
        }
    }
}
#endif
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
#endif

extension ApplePlatformTransport {
    func addCamera() {
        #if canImport(UIKit)
        contracts["camera.takePicture"] = { [unowned self] input in .bool(try await capture(to: input.appleString ?? "", video: false)) }
        #if !os(tvOS)     // tvOS has no way to record a film
        contracts["camera.captureVideo"] = { [unowned self] input in .bool(try await capture(to: input.appleString ?? "", video: true)) }
        #endif
        #endif
    }

    #if canImport(UIKit)
    @MainActor private func capture(to uri: String, video: Bool) async throws -> Bool {
        guard let file = URL(string: uri), file.isFileURL else { throw PlatformError(code: "failed", message: "Not a file uri: \(uri)") }
        try requireUsageText("NSCameraUsageDescription")
        if video { try requireUsageText("NSMicrophoneUsageDescription") }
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
        camera.mediaTypes = [video ? UTType.movie.identifier : UTType.image.identifier]
        camera.delegate = waiter
        return try await waiter.present(camera)
        #else
        if video { _ = try await request(AppPermission.microphone.rawValue) }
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
        let top = try presentingController()
        return try await withCheckedThrowingContinuation { continuation in
            do {
                top.present(try CaptureScreen(file: file, video: video, device: device) { continuation.resume(with: $0) }, animated: true)
            } catch { continuation.resume(throwing: error) }
        }
        #endif
    }
    #endif
}
#endif
