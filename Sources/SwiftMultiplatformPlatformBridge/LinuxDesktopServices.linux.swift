/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// What the core library already does on Linux, used as it is: its file dialogs and its notifications.
#if os(Linux)
import SwiftMultiplatform

extension LinuxServices {
    static let desktop = LinuxServices(
        connect: { try DBusConnection() },
        choose: { choice in
            await withCheckedContinuation { continuation in
                let filters = choice.extensions.isEmpty ? [] : [LinuxFileFilter("Files", choice.extensions)]
                if choice.save {
                    LinuxDesktop.shared.saveFile(filters: filters, startingAt: choice.location) { continuation.resume(returning: $0) }
                } else {
                    LinuxDesktop.shared.openFiles(filters: filters, multiple: choice.multiple, startingAt: choice.location) {
                        continuation.resume(returning: $0)
                    }
                }
            }
        },
        notify: { LinuxDesktop.shared.notify(id: $0, title: $1, body: $2) },
        media: GStreamerEngine())
}
#endif
