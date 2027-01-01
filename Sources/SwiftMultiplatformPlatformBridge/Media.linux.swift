/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Pictures and recordings on Linux: a media pipeline reads PipeWire and writes the file. There is no camera screen: a picture
// is taken at once, and a recording runs from its launch until the app stops it.
#if os(Linux) || os(macOS)     // macOS only for the tests
#if os(Linux)
import Glibc
import SwiftMultiplatformFoundation
#else
import Darwin
import Foundation
#endif
import SwiftMultiplatformRuntime

/// The media library, as far as it is used. Pipelines are written as gst-launch writes them. Tests give their own.
package protocol MediaEngine: Sendable {
    /// Whether there is an element of this name; false without the library.
    func has(_ element: String) -> Bool
    /// Starts a pipeline. "@samples" in it becomes a descriptor that `samples(waiting:)` reads.
    func start(_ description: String) throws -> any MediaPipeline
}

/// A running pipeline, for one thread at a time.
package protocol MediaPipeline: AnyObject {
    /// Waits up to `milliseconds` for the end: true when it has come. Throws what went wrong.
    func wait(milliseconds: Int) throws -> Bool
    /// Asks it to end: the sources stop and the file is finished.
    func end()
    func samples(waiting milliseconds: Int) -> [UInt8]
    func stop()
}

struct NoMedia: MediaEngine {
    func has(_ element: String) -> Bool { false }
    func start(_ description: String) throws -> any MediaPipeline { throw PlatformError(code: "unavailable", message: "No GStreamer") }
}

/// Set from one thread, read from another.
package final class LinuxStop: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    package init() {}
    package var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    package func stop() { lock.lock(); stopped = true; lock.unlock() }
}

/// What the transport offers to a contract.
package protocol LinuxHost: AnyObject {
    var media: any MediaEngine { get }
    /// Writes the file of `uri` with the pipeline that `describe` gives for the file's path and, with `camera`, the camera's
    /// descriptor. With `untilStopped` it runs until the app stops it, else until it ends by itself. True when it was written.
    @MainActor func capture(to uri: String, camera: Bool, untilStopped: Bool,
                            _ describe: @MainActor (String, Int32?) throws -> String) async throws -> Bool
}

/// A launcher's contract.
package struct LinuxContract: Sendable {
    package let available: @Sendable (any MediaEngine) -> Bool
    package let run: @MainActor @Sendable (any LinuxHost, BinaryValue) async throws -> BinaryValue
    package init(available: @escaping @Sendable (any MediaEngine) -> Bool,
                 run: @escaping @MainActor @Sendable (any LinuxHost, BinaryValue) async throws -> BinaryValue) {
        self.available = available; self.run = run
    }
}

/// Parts of pipeline descriptions.
package enum LinuxPipelines {
    package static func camera(_ descriptor: Int32) -> String { "pipewiresrc fd=\(descriptor) do-timestamp=true" }
    package static func file(_ path: String) -> String {
        var quoted = ""
        for c in path {
            if c == "\"" || c == "\\" { quoted.append("\\") }
            quoted.append(c)
        }
        return "filesink location=\"" + quoted + "\""
    }
    package static func ending(_ path: String) -> String { path.split(separator: ".").last.map { $0.lowercased() } ?? "" }

    static let pictureElements = ["pipewiresrc", "videoconvert", "filesink"]
    /// PNG for a name that ends so, else JPEG.
    static func picture(_ path: String, camera descriptor: Int32, media: any MediaEngine) throws -> String {
        let encoder = ending(path) == "png" ? "pngenc" : "jpegenc"
        guard media.has(encoder) else { throw PlatformError(code: "unavailable", message: "GStreamer has no \(encoder)") }
        return "\(camera(descriptor)) ! videoconvert ! \(encoder) snapshot=true ! \(file(path))"
    }
}

extension LinuxContract {
    static let takePicture = LinuxContract(
        available: { media in LinuxPipelines.pictureElements.allSatisfy(media.has) && (media.has("jpegenc") || media.has("pngenc")) },
        run: { host, input in
            let media = host.media
            guard LinuxPipelines.pictureElements.allSatisfy(media.has) else {
                throw PlatformError(code: "unavailable", message: "Pictures need GStreamer with PipeWire's plugin")
            }
            return .bool(try await host.capture(to: input.portalString ?? "", camera: true, untilStopped: false) { path, camera in
                try LinuxPipelines.picture(path, camera: camera ?? -1, media: media)
            })
        })
}

extension LinuxPlatformTransport: LinuxHost {
    var media: any MediaEngine { services.media }

    /// How long a pipeline may take to end: a camera that gives no picture, a file that is not finished.
    private static let patience = 15_000

    /// Runs the pipeline to its end. Called off the main thread.
    private static func run(_ pipeline: any MediaPipeline, until stop: LinuxStop?) throws {
        defer { pipeline.stop() }
        if let stop {
            while !stop.isStopped { if try pipeline.wait(milliseconds: 100) { return } }
            pipeline.end()
        }
        if try !pipeline.wait(milliseconds: patience) { throw PlatformError(code: "failed", message: "The recording did not end") }
    }

    @MainActor func capture(to uri: String, camera: Bool, untilStopped: Bool,
                            _ describe: @MainActor (String, Int32?) throws -> String) async throws -> Bool {
        let path = try LinuxFiles.path(uri, failing: "failed")
        var stop: LinuxStop?
        if untilStopped {
            guard recording == nil else { throw PlatformError(code: "failed", message: "Already recording") }
            stop = LinuxStop()
            recording = stop
        }
        defer { if stop != nil { recording = nil } }
        var descriptor: Int32?
        // The pipeline takes a copy of the descriptor.
        defer { if let descriptor { _ = close(descriptor) } }
        if camera { descriptor = try await cameraRemote() }
        if stop?.isStopped == true { return false }     // stopped while the desktop was asking
        let description = try describe(path, descriptor)
        let media = self.media
        do {
            try await Self.background { [stop] in try Self.run(media.start(description), until: stop) }
        } catch {
            _ = remove(path)
            throw error
        }
        return true
    }
}
#endif
