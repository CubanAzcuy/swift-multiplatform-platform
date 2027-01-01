/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Linux's microphone, films, sound alone and the sound's level, on the bridge's pipelines.
#if os(Linux) || os(macOS)     // macOS only for the tests
import SwiftMultiplatformPlatformBridge
import SwiftMultiplatformRuntime

enum LinuxRecording {
    static let added: Void = register()
    private static func register() {
        LinuxExtensions.add(LinuxMicrophonePermission(), as: "microphone")
        LinuxExtensions.add(contract: "camera.captureVideo", film)
        LinuxExtensions.add(contract: "microphone.recordSound", sound)
        LinuxExtensions.add(stream: "microphone.level") { media, stop, deliver in try meter(media, stop, deliver) }
    }

    /// PipeWire's sound, through its PulseAudio server where that plugin is there: it links to the microphone more surely.
    static func source(_ media: any MediaEngine) -> String? { ["pulsesrc", "pipewiresrc"].first(where: media.has) }
    private static func present(_ media: any MediaEngine) throws -> String {
        guard let source = source(media) else {
            throw PlatformError(code: "unavailable", message: "Sound needs GStreamer with its PulseAudio or PipeWire plugin")
        }
        return source
    }
    private static func element(_ encoder: String) -> String { encoder.split(separator: " ").first.map { String($0) } ?? encoder }

    /// A muxer with the encoders it takes.
    struct Container: Sendable {
        let endings: [String], muxer: String, video: String, sound: [String]
    }
    static let containers = [
        Container(endings: ["mp4", "m4v", "mov"], muxer: "mp4mux", video: "x264enc tune=zerolatency",
                  sound: ["avenc_aac", "fdkaacenc", "voaacenc"]),
        Container(endings: ["webm"], muxer: "webmmux", video: "vp8enc deadline=1", sound: ["opusenc", "vorbisenc"]),
    ]
    /// The one of the file's ending, else another that can be made here; nil without any, and then there are no films.
    static func container(_ path: String, _ media: any MediaEngine) -> (Container, sound: String)? {
        let ending = LinuxPipelines.ending(path)
        let named = containers.filter { $0.endings.contains(ending) }, other = containers.filter { !$0.endings.contains(ending) }
        for container in named + other where media.has(container.muxer) && media.has(element(container.video)) {
            if let sound = container.sound.first(where: media.has) { return (container, sound) }
        }
        return nil
    }

    static func filmPipeline(_ path: String, camera: Int32, media: any MediaEngine) throws -> String {
        let source = try present(media)
        guard let found = container(path, media) else {
            throw PlatformError(code: "unavailable", message: "GStreamer has no muxer and encoders for films")
        }
        let (container, sound) = found
        return "\(LinuxPipelines.camera(camera)) ! queue ! videoconvert ! video/x-raw,format=I420 ! \(container.video) ! queue ! mux. "
            + "\(source) ! queue ! audioconvert ! audioresample ! \(sound) ! queue ! mux. "
            + "\(container.muxer) name=mux ! \(LinuxPipelines.file(path))"
    }
    static func filmsPossible(_ media: any MediaEngine) -> Bool {
        media.has("pipewiresrc") && source(media) != nil && container("", media) != nil
    }

    /// WAV unless the name's ending is one of another format.
    static func soundPipeline(_ path: String, media: any MediaEngine) throws -> String {
        let source = try present(media)
        let encoders: [String]
        switch LinuxPipelines.ending(path) {
        case "ogg", "oga": encoders = ["opusenc", "oggmux"]
        case "webm": encoders = ["opusenc", "webmmux"]
        case "flac": encoders = ["flacenc"]
        case "m4a": encoders = [["avenc_aac", "fdkaacenc", "voaacenc"].first(where: media.has) ?? "avenc_aac", "mp4mux"]
        default: encoders = ["wavenc"]
        }
        if let missing = encoders.first(where: { !media.has($0) }) {
            throw PlatformError(code: "unavailable", message: "GStreamer has no \(missing)")
        }
        return "\(source) ! audioconvert ! audioresample ! \(encoders.joined(separator: " ! ")) ! \(LinuxPipelines.file(path))"
    }

    private static let film = LinuxContract(available: { LinuxRecording.filmsPossible($0) }) { host, input in
        guard case let .string(uri) = input else { throw PlatformError(code: "failed", message: "No file") }
        let media = host.media
        // Before the camera is asked for.
        guard LinuxRecording.filmsPossible(media) else { throw PlatformError(code: "unavailable", message: "Films need GStreamer with a muxer") }
        return .bool(try await host.capture(to: uri, camera: true, untilStopped: true) { path, camera in
            try LinuxRecording.filmPipeline(path, camera: camera ?? -1, media: media)
        })
    }
    private static let sound = LinuxContract(available: { LinuxRecording.source($0) != nil && $0.has("wavenc") }) { host, input in
        guard case let .string(uri) = input else { throw PlatformError(code: "failed", message: "No file") }
        let media = host.media
        return .bool(try await host.capture(to: uri, camera: false, untilStopped: true) { path, _ in
            try LinuxRecording.soundPipeline(path, media: media)
        })
    }

    /// A tenth of a second of samples: 16 000 a second, two bytes each.
    static let window = 3200
    /// The root mean square of signed 16 bit little endian samples, from 0 to 1.
    static func level(_ bytes: [UInt8]) -> Double {
        let count = bytes.count / 2
        if count == 0 { return 0 }
        var sum = 0.0
        for i in 0..<count {
            let sample = Double(Int16(bitPattern: UInt16(bytes[2 * i]) | UInt16(bytes[2 * i + 1]) << 8)) / 32768
            sum += sample * sample
        }
        return (sum / Double(count)).squareRoot()
    }
    /// Delivers the level in thousandths, ten times a second.
    static func meter(_ media: any MediaEngine, _ stop: LinuxStop, _ deliver: (BinaryValue) -> Void) throws {
        let source = try present(media)
        let pipeline = try media.start("\(source) ! audioconvert ! audioresample ! "
                                       + "audio/x-raw,format=S16LE,channels=1,rate=16000 ! fdsink fd=@samples sync=false")
        defer { pipeline.stop() }
        var kept: [UInt8] = []
        while !stop.isStopped {
            if try pipeline.wait(milliseconds: 0) { return }
            kept += pipeline.samples(waiting: 100)
            while kept.count >= window {
                deliver(.int(Int64(level(Array(kept.prefix(window))) * 1000)))
                kept.removeFirst(window)
            }
        }
    }
}

/// The desktop asks nothing of a program that is not sandboxed: it is there when sound can be read.
struct LinuxMicrophonePermission: LinuxPermission {
    func isThere(_ portals: any PortalConnection) throws -> Bool { true }
    func ask(_ portals: any PortalConnection) throws -> UInt32 { 0 }
    func unasked(_ media: any MediaEngine) -> PermissionStatus? { LinuxRecording.source(media) == nil ? .unavailable : .granted }
}

#if os(Linux)
public extension ActivityResultContracts {
    /// Linux only. Records sound into the file of the input uri, until `stopCapture()`. True when it was written.
    struct RecordSound: ActivityResultContract {
        public init() { _ = LinuxRecording.added }
        public var contractId: String { "microphone.recordSound" }
        public func createInput(_ input: String) -> BinaryValue { .string(input) }
        public func parseResult(_ value: BinaryValue) -> Bool { value == .bool(true) }
    }
}

public extension PlatformBridge {
    /// Linux only, where there is no camera screen: ends the film or the sound recording that runs, and its launcher is answered.
    func stopCapture() async throws {
        _ = try await capabilities.invoke("capture.stop")
    }
    /// Linux only. The microphone's loudness from 0 to 1, ten times a second until the task that reads it is
    /// cancelled. Ends where there is no microphone.
    var soundLevels: AsyncStream<Double> {
        _ = LinuxRecording.added
        let events = streams.stream("microphone.level")
        return AsyncStream { continuation in
            let task = Task {
                for await event in events { if case let .int(level) = event { continuation.yield(Double(level) / 1000) } }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#endif
#endif
