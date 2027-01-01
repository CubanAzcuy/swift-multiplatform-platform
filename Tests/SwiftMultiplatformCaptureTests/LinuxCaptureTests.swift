/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Linux's pictures and recordings against a desktop and a media library that write down what they were asked: no camera, no
// bus and no GStreamer. Also run on a Mac.
#if os(Linux) || os(macOS)
#if os(Linux)
import SwiftMultiplatformFoundation
#else
import Foundation
#endif
import XCTest
import SwiftMultiplatformRuntime
@testable import SwiftMultiplatformCapture
@testable import SwiftMultiplatformPlatformBridge
#if os(Linux)
private typealias NSLock = SwiftMultiplatformFoundation.NSLock      // XCTest brings Foundation's too
#endif

private final class FakeMedia: MediaEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var made: [String] = [], did: [String] = []
    // Set before the transport is made.
    var elements: Set<String> = ["pipewiresrc", "pulsesrc", "videoconvert", "filesink", "jpegenc", "pngenc", "wavenc",
                                 "webmmux", "vp8enc", "opusenc"]
    var samples: [UInt8] = []
    var broken = false

    var descriptions: [String] { lock.lock(); defer { lock.unlock() }; return made }
    var events: [String] { lock.lock(); defer { lock.unlock() }; return did }
    func note(_ event: String) { lock.lock(); did.append(event); lock.unlock() }
    func has(_ element: String) -> Bool { elements.contains(element) }
    func start(_ description: String) throws -> any MediaPipeline {
        lock.lock(); made.append(description); lock.unlock()
        return FakePipeline(self, recording: description.contains("name=mux") || description.contains("wavenc"))
    }
}

private final class FakePipeline: MediaPipeline {
    private let media: FakeMedia, recording: Bool
    private var ended = false, given = false
    init(_ media: FakeMedia, recording: Bool) { self.media = media; self.recording = recording }

    /// A picture ends by itself, a recording only when asked to.
    func wait(milliseconds: Int) throws -> Bool {
        if media.broken { throw PlatformError(code: "failed", message: "Broken") }
        if !recording && media.samples.isEmpty { return true }
        if ended { return true }
        Thread.sleep(forTimeInterval: Double(min(milliseconds, 5)) / 1000)
        return false
    }
    func end() { ended = true; media.note("end") }
    func samples(waiting milliseconds: Int) -> [UInt8] {
        if given { Thread.sleep(forTimeInterval: 0.005); return [] }
        given = true
        return media.samples
    }
    func stop() { media.note("stop") }
}

private final class CameraDesktop: PortalConnection {
    private var inbox: [PortalSignal] = []
    func call(_ call: PortalCall) throws -> [DBusValue] {
        switch call.method {
        case "Get": return [.bool(true)]
        case "OpenPipeWireRemote": return [.fd(-1)]      // no descriptor to close
        default:
            inbox.append(PortalSignal(path: "/request/1", interface: "org.freedesktop.portal.Request", member: "Response",
                                      arguments: [.uint32(0), .array([])]))
            return [.path("/request/1")]
        }
    }
    func signals(waiting milliseconds: Int32) throws -> [PortalSignal] {
        defer { inbox = [] }
        return inbox
    }
}

final class LinuxCaptureTests: XCTestCase {
    private func bridge(_ media: FakeMedia) -> PlatformBridge {
        _ = LinuxRecording.added
        let bridge = PlatformBridge(transport: nil)
        let services = LinuxServices(connect: { CameraDesktop() }, choose: { _ in nil }, notify: { _, _, _ in }, media: media)
        bridge.transport = LinuxPlatformTransport(bridge: bridge, services: services)
        return bridge
    }
    /// Launches `contract` for `input`; the task's value is its answer.
    @MainActor private func launch(_ contract: String, _ input: String, _ bridge: PlatformBridge) -> Task<BinaryValue, Error> {
        Task { @MainActor in
            let payload: [UInt8] = await withCheckedContinuation { continuation in
                var token = 0
                token = bridge.launchers.register(key: contract, contractId: contract) { payload in
                    bridge.launchers.unregister(key: contract, token: token)
                    continuation.resume(returning: payload)
                }
                bridge.transport?.launchExternal(key: contract, contractId: contract, inputPayload: BinaryValue.string(input).encoded())
            }
            return try platformAnswer(payload).get()
        }
    }
    private func started(_ media: FakeMedia) async {
        for _ in 0..<400 where media.descriptions.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    @MainActor func testAPictureIsOneFrameInTheFormatOfItsName() async throws {
        let media = FakeMedia()
        let bridge = self.bridge(media)
        let taken = try await launch("camera.takePicture", "file:///tmp/a.png", bridge).value
        XCTAssertEqual(taken, .bool(true))
        XCTAssertEqual(media.descriptions, ["pipewiresrc fd=-1 do-timestamp=true ! videoconvert ! pngenc snapshot=true ! filesink location=\"/tmp/a.png\""])
        XCTAssertEqual(media.events, ["stop"])
        _ = try await launch("camera.takePicture", "file:///tmp/a.jpg", bridge).value
        XCTAssertTrue(media.descriptions.last?.contains("jpegenc") == true)
    }

    func testAPathWithQuotesStaysOneValue() {
        XCTAssertEqual(LinuxPipelines.file("/a \"b\"\\c"), "filesink location=\"/a \\\"b\\\"\\\\c\"")
    }

    @MainActor func testAFilmHasSoundAndRunsUntilItIsStopped() async throws {
        let media = FakeMedia()
        let bridge = self.bridge(media)
        let film = launch("camera.captureVideo", "file:///tmp/a.webm", bridge)
        await started(media)
        let description = try XCTUnwrap(media.descriptions.first)
        for part in ["vp8enc", "pulsesrc", "opusenc", "webmmux name=mux"] { XCTAssertTrue(description.contains(part), part) }
        XCTAssertEqual(media.events, [])
        do { _ = try await launch("microphone.recordSound", "file:///tmp/b.wav", bridge).value; XCTFail() } catch {
            XCTAssertEqual((error as? PlatformError)?.code, "failed")     // one at a time
        }
        _ = try await bridge.capabilities.invoke("capture.stop")
        let answer = try await film.value
        XCTAssertEqual(answer, .bool(true))
        XCTAssertEqual(media.events, ["end", "stop"])
    }

    func testAFilmTakesTheMuxerThatIsThere() {
        let media = FakeMedia()
        XCTAssertEqual(LinuxRecording.container("/a.mp4", media)?.0.muxer, "webmmux")     // no mp4 encoders here
        media.elements.formUnion(["mp4mux", "x264enc", "voaacenc"])
        XCTAssertEqual(LinuxRecording.container("/a.mp4", media)?.0.muxer, "mp4mux")
        XCTAssertEqual(LinuxRecording.container("/a.mp4", media)?.sound, "voaacenc")
        XCTAssertEqual(LinuxRecording.container("/a.webm", media)?.0.muxer, "webmmux")
    }

    @MainActor func testWhatIsMissingIsUnavailable() async throws {
        let media = FakeMedia()
        media.elements = ["pipewiresrc", "videoconvert", "filesink", "jpegenc"]
        let bridge = self.bridge(media)
        let picture = await bridge.isAvailable("camera.takePicture")
        XCTAssertTrue(picture)
        let film = await bridge.isAvailable("camera.captureVideo")
        XCTAssertFalse(film)
        do { _ = try await launch("camera.captureVideo", "file:///tmp/a.webm", bridge).value; XCTFail() } catch {
            XCTAssertEqual((error as? PlatformError)?.code, "unavailable")
        }
        media.elements = []
        let microphone = try await bridge.capabilities.invoke("permissions.status", .string("microphone"))
        XCTAssertEqual(microphone, .string("unavailable"))
        do { _ = try await launch("camera.takePicture", "file:///tmp/a.jpg", bridge).value; XCTFail() } catch {
            XCTAssertEqual((error as? PlatformError)?.code, "unavailable")
        }
        XCTAssertEqual(media.descriptions, [])
    }

    @MainActor func testTheMicrophoneIsNotAskedFor() async throws {
        let bridge = self.bridge(FakeMedia())
        let status = try await bridge.capabilities.invoke("permissions.status", .string("microphone"))
        XCTAssertEqual(status, .string("granted"))
    }

    @MainActor func testAFailedPipelineIsAnError() async throws {
        let media = FakeMedia()
        media.broken = true
        let bridge = self.bridge(media)
        do { _ = try await launch("camera.takePicture", "file:///tmp/a.jpg", bridge).value; XCTFail() } catch {
            XCTAssertEqual((error as? PlatformError)?.code, "failed")
        }
        XCTAssertEqual(media.events, ["stop"])
    }

    func testTheLevelIsTheRootMeanSquare() {
        XCTAssertEqual(LinuxRecording.level([]), 0)
        XCTAssertEqual(LinuxRecording.level([0, 0, 0, 0]), 0)
        XCTAssertEqual(LinuxRecording.level([0x00, 0x40, 0x00, 0xC0]), 0.5, accuracy: 0.0001)     // 16384 and -16384
    }

    @MainActor func testTheLevelComesFromTheSoundsSamples() async throws {
        let media = FakeMedia()
        media.samples = Array(repeating: [0x00, 0x40], count: LinuxRecording.window / 2).flatMap { $0 }
        let bridge = self.bridge(media)
        var levels: [BinaryValue] = []
        let reading = Task { @MainActor in for await level in bridge.streams.stream("microphone.level") { levels.append(level) } }
        for _ in 0..<400 where levels.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(levels, [.int(500)])
        reading.cancel()
        for _ in 0..<400 where media.events.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(media.events, ["stop"])     // no longer read
    }
}
#endif
