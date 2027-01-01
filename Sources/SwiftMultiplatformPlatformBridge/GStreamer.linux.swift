/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// GStreamer, loaded when first needed so that nothing has to be there to build or to start. It reads the camera and the sound
// from PipeWire, and encodes and muxes, each as far as its plugins are installed.
#if os(Linux)
import Glibc
import SwiftMultiplatformFoundation

/// The functions of libgstreamer-1.0 that are used. Its objects are opaque here.
struct LibGStreamer: @unchecked Sendable {
    typealias Pointer = OpaquePointer
    typealias Text = UnsafePointer<CChar>
    typealias Failure = UnsafeMutablePointer<UnsafeMutableRawPointer?>      // GError **

    var initCheck: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Failure?) -> Int32
    var factoryFind: @convention(c) (Text) -> Pointer?
    var parseLaunch: @convention(c) (Text, Failure?) -> Pointer?
    var setState: @convention(c) (Pointer, Int32) -> Int32
    var getBus: @convention(c) (Pointer) -> Pointer?
    var pop: @convention(c) (Pointer, UInt64, Int32) -> Pointer?
    var parseError: @convention(c) (Pointer, Failure?, UnsafeMutableRawPointer?) -> Void
    var newEos: @convention(c) () -> Pointer?
    var sendEvent: @convention(c) (Pointer, Pointer) -> Int32
    var objectUnref: @convention(c) (Pointer) -> Void
    var messageUnref: @convention(c) (Pointer) -> Void
    var errorFree: @convention(c) (UnsafeMutableRawPointer) -> Void

    /// nil where there is no GStreamer.
    static let shared: LibGStreamer? = LibGStreamer()

    private static func symbol<T>(_ library: UnsafeMutableRawPointer, _ name: String, _ found: inout Bool) -> T {
        let address = dlsym(library, name)
        if address == nil { found = false }
        return unsafeBitCast(address, to: T.self)
    }

    private init?() {
        guard let library = dlopen("libgstreamer-1.0.so.0", RTLD_NOW) else { return nil }
        var found = true
        initCheck = Self.symbol(library, "gst_init_check", &found)
        factoryFind = Self.symbol(library, "gst_element_factory_find", &found)
        parseLaunch = Self.symbol(library, "gst_parse_launch", &found)
        setState = Self.symbol(library, "gst_element_set_state", &found)
        getBus = Self.symbol(library, "gst_element_get_bus", &found)
        pop = Self.symbol(library, "gst_bus_timed_pop_filtered", &found)
        parseError = Self.symbol(library, "gst_message_parse_error", &found)
        newEos = Self.symbol(library, "gst_event_new_eos", &found)
        sendEvent = Self.symbol(library, "gst_element_send_event", &found)
        objectUnref = Self.symbol(library, "gst_object_unref", &found)
        messageUnref = Self.symbol(library, "gst_mini_object_unref", &found)
        errorFree = Self.symbol(library, "g_error_free", &found)     // GLib's, which comes with it
        guard found, initCheck(nil, nil, nil) != 0 else { return nil }
    }

    /// The words of a GError (its domain and code, then its message), which is freed.
    func message(_ error: UnsafeMutableRawPointer?, _ otherwise: String) -> String {
        guard let error else { return otherwise }
        defer { errorFree(error) }
        return error.load(fromByteOffset: 8, as: Text?.self).map { String(cString: $0) } ?? otherwise
    }
}

struct GStreamerEngine: MediaEngine {
    func has(_ element: String) -> Bool {
        guard let gst = LibGStreamer.shared, let factory = gst.factoryFind(element) else { return false }
        gst.objectUnref(factory)
        return true
    }

    func start(_ description: String) throws -> any MediaPipeline {
        guard let gst = LibGStreamer.shared else { throw PlatformError(code: "unavailable", message: "No libgstreamer-1.0.so.0") }
        var description = description
        var ends: [Int32] = [-1, -1]
        if let at = description.firstRange(of: "@samples") {
            guard pipe(&ends) == 0 else { throw PlatformError(code: "failed", message: "No pipe") }
            description.replaceSubrange(at, with: String(ends[1]))
        }
        var error: UnsafeMutableRawPointer?
        let made = gst.parseLaunch(description, &error)
        guard let made, error == nil, let bus = gst.getBus(made) else {
            if let made { gst.objectUnref(made) }
            for end in ends where end >= 0 { _ = close(end) }
            throw PlatformError(code: "failed", message: gst.message(error, "No pipeline"))
        }
        let pipeline = GStreamerPipeline(gst, made, bus, ends)
        guard gst.setState(made, 4) != 0 else {     // 4: playing; 0: failure
            defer { pipeline.stop() }
            _ = try pipeline.wait(milliseconds: 0)     // throws what the bus says
            throw PlatformError(code: "failed", message: "The pipeline did not start")
        }
        return pipeline
    }
}

private final class GStreamerPipeline: MediaPipeline {
    private let gst: LibGStreamer
    private let pipeline: LibGStreamer.Pointer, bus: LibGStreamer.Pointer
    /// The pipe of the samples, -1 without one.
    private var ends: [Int32]
    private var stopped = false

    init(_ gst: LibGStreamer, _ pipeline: LibGStreamer.Pointer, _ bus: LibGStreamer.Pointer, _ ends: [Int32]) {
        self.gst = gst; self.pipeline = pipeline; self.bus = bus; self.ends = ends
    }
    deinit { stop() }

    func wait(milliseconds: Int) throws -> Bool {
        if let message = gst.pop(bus, UInt64(milliseconds) * 1_000_000, 2) {     // 2: an error
            defer { gst.messageUnref(message) }
            var error: UnsafeMutableRawPointer?
            gst.parseError(message, &error, nil)
            throw PlatformError(code: "failed", message: gst.message(error, "The pipeline failed"))
        }
        guard let message = gst.pop(bus, 0, 1) else { return false }     // 1: the end
        gst.messageUnref(message)
        return true
    }
    func end() {
        if let event = gst.newEos() { _ = gst.sendEvent(pipeline, event) }     // takes the event
    }
    func samples(waiting milliseconds: Int) -> [UInt8] {
        var poller = pollfd(fd: ends[0], events: Int16(POLLIN), revents: 0)
        guard poll(&poller, 1, Int32(milliseconds)) > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = read(ends[0], &buffer, buffer.count)
        return n > 0 ? Array(buffer[0..<n]) : []
    }
    func stop() {
        if stopped { return }
        stopped = true
        _ = gst.setState(pipeline, 1)     // 1: null. Before the pipe is closed, so that nothing writes into a closed one.
        gst.objectUnref(bus)
        gst.objectUnref(pipeline)
        for end in ends where end >= 0 { _ = close(end) }
    }
}
#endif
