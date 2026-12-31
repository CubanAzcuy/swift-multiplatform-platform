/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// An app that links only the bridge must not be asked for usage texts of what it never uses. Reads the sources, so on a Mac only.
#if os(macOS)
import Foundation
import XCTest

final class CoreLinksNothingProtectedTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized

    func testTheBridgeRefersToNoLocationBluetoothOrSoundRecording() throws {
        let folder = root.appendingPathComponent("Sources/SwiftMultiplatformPlatformBridge")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        let banned = ["import CoreLocation", "import CoreBluetooth", "CLLocationManager", "CBCentralManager", "AVAudioSession",
                      "AVAudioRecorder", "AVAudioEngine", "for: .audio", "AVMediaType.audio", "AVCaptureAudio"]
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for word in banned { XCTAssertFalse(source.contains(word), "\(file.lastPathComponent): \(word)") }
        }
    }

    /// An app's manifest gets no permission from the library: it declares what it asks for.
    func testTheAndroidLibraryDeclaresNoPermission() throws {
        let manifest = try String(contentsOf: root.appendingPathComponent("Android/src/main/AndroidManifest.xml"), encoding: .utf8)
        XCTAssertFalse(manifest.contains("uses-permission"))
    }
}
#endif
