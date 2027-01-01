# Swift Multiplatform Platform

[![License: Apache 2.0](https://img.shields.io/badge/license-Apache_2.0-blue)](LICENSE)
![State: experimental](https://img.shields.io/badge/state-experimental-orange)

What a phone offers its apps, in one API for [Swift Multiplatform](https://github.com/CubanAzcuy/swift-multiplatform): permissions, the system's pickers and camera,
sharing, links, notifications and the state of the network.

> [!WARNING]
> **Vibe coded and highly experimental.** Almost all of this code was written by AI, directed by one person. It is not ready for real products:
> expect bugs, missing parts and changes that break your code without notice.

```swift
import SwiftMultiplatformPlatformBridge

@Composable
func CameraButton() {
    let picture = rememberPlatformLauncher(
        ActivityResultContracts.TakePicture(),
        onError: { print($0) }
    ) {
        print("Taken:", $0)
    }
    let camera = rememberPermissionState(.camera)

    BasicText(
        camera.isGranted
            ? "The camera is allowed"
            : "The camera is not allowed yet"
    )
}
```

- **Android's shape:** launchers and contracts as in `ActivityResultContracts`, permissions as in accompanist. On Apple they use the system's own screens.
- **Results survive.** On Android a result reaches the app even if the system stopped it meanwhile.
- **Open to more:** an SDK of your own can add launchers, calls and streams.
- **Linux** goes through xdg-desktop-portal: see [On Linux](#on-linux).

## Add it to an app

```swift
.package(url: "https://github.com/CubanAzcuy/swift-multiplatform-platform.git", branch: "main")
```

Link what the app uses, and nothing more: Apple's upload check asks for a usage text for every protected API an app refers to.

| Product | What it has | Info.plist, when asked for |
|---|---|---|
| `SwiftMultiplatformPlatformBridge` | permissions, pickers, camera stills, sharing, links, notifications | `NSCameraUsageDescription`, `NSPhotoLibraryUsageDescription` |
| `SwiftMultiplatformLocation` | `.locationWhenInUse`, `.locationAlways` | `NSLocationWhenInUseUsageDescription`, `NSLocationAlwaysAndWhenInUseUsageDescription` |
| `SwiftMultiplatformBluetooth` | `.bluetooth` | `NSBluetoothAlwaysUsageDescription` |
| `SwiftMultiplatformCapture` | `.microphone`, `ActivityResultContracts.CaptureVideo` | `NSMicrophoneUsageDescription` |

The last three bring the first one along, so their import stands in for its. On Android the Kotlin half comes along, joins every
activity by itself and declares no permission: the app's manifest lists what it asks for.


## On Linux

The bridge is there from its first use, as on Apple. It needs `libdbus-1.so.3` and a desktop with xdg-desktop-portal, and uses the file
dialogs and notifications of the core library, so it builds where the core's Linux window does.

| What | On Linux |
|---|---|
| Open and create documents, pick pictures and videos | the file chooser; filtered by the ends of file names |
| `openLink` | the OpenURI portal |
| `share` | a new mail (Email portal, else a `mailto:` link): there is no share sheet |
| Notifications | the Notification portal; a tap is heard while the app runs, and a delayed one is only posted if it still runs |
| `.camera` | the Camera portal; `openCameraRemote()` gives the PipeWire connection |
| `TakePicture` | one frame, taken at once (there is no camera screen): PNG for a `.png` name, else JPEG |
| `.locationWhenInUse`, `.locationAlways` | the Location portal; both ask the same |
| `.notifications`, `.photosRead` | granted: the desktop asks nothing |
| `CaptureVideo` | records with sound from its launch until `stopCapture()`: MP4 or WebM, as far as GStreamer can make them |
| `.microphone` | PipeWire's sound; granted, the desktop asks nothing. Linux also has `RecordSound` (until `stopCapture()`) and `soundLevels` |
| `.bluetooth` | unavailable |
| `keepScreenOn`, connectivity, app settings | not there yet |

Pictures, films and sound need GStreamer 1.x with PipeWire's plugin, loaded when first used: nothing is needed to build. Films also
need a muxer and encoders (`webmmux`, `vp8enc`, `opusenc`, or `mp4mux`, `x264enc` and an AAC encoder); without what it needs, each is
"unavailable". A film of a name whose format cannot be made here gets another one.

A portal does not say what was answered before without asking, so a permission reads `denied` (can ask) until the app has asked in this run.

## Test

```sh
swift test -j 3
```

To work on several of these repos at once, put them side by side under their own names and set `SWIFT_MULTIPLATFORM_LOCAL` to that folder. Without it the
neighbours come from GitHub.

## License

[Apache License 2.0](LICENSE).

Parts are translated from the Android Open Source Project, under the Apache License 2.0. [NOTICE](NOTICE) says what comes from where; the license texts are in [LICENSES](LICENSES).

Want to help? See [Contributing](CONTRIBUTING.md).
