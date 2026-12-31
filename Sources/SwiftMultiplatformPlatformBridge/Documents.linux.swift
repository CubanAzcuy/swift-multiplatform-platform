/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// The desktop's file dialogs, and the files they give. Results are file uris, which `readDocument` and `writeDocument` take.
#if os(Linux) || os(macOS)     // macOS only for the tests
#if os(Linux)
import Glibc
import SwiftMultiplatformFoundation
#else
import Darwin
import Foundation
#endif
import SwiftMultiplatformRuntime

/// The dialogs filter by the ends of file names, and there is no table of MIME types to ask: these are the usual ones.
enum FileTypes {
    static let known: [(mime: String, extensions: [String])] = [
        ("image/jpeg", ["jpg", "jpeg"]), ("image/png", ["png"]), ("image/gif", ["gif"]), ("image/webp", ["webp"]),
        ("image/heic", ["heic"]), ("image/svg+xml", ["svg"]),
        ("video/mp4", ["mp4", "m4v"]), ("video/webm", ["webm"]), ("video/quicktime", ["mov"]), ("video/x-matroska", ["mkv"]),
        ("audio/mpeg", ["mp3"]), ("audio/ogg", ["ogg", "oga"]), ("audio/wav", ["wav"]), ("audio/flac", ["flac"]), ("audio/mp4", ["m4a"]),
        ("text/plain", ["txt"]), ("text/html", ["html", "htm"]), ("text/csv", ["csv"]), ("text/markdown", ["md"]),
        ("application/pdf", ["pdf"]), ("application/json", ["json"]), ("application/zip", ["zip"]), ("application/xml", ["xml"]),
    ]
    /// None, for every file, when one of the types is not a known one.
    static func extensions(_ types: [String]) -> [String] {
        var out: [String] = []
        for type in types {
            let found = known.filter { type.hasSuffix("/*") ? $0.mime.hasPrefix(String(type.dropLast())) : $0.mime == type }.flatMap { $0.extensions }
            if found.isEmpty { return [] }
            out += found
        }
        return out
    }
    static func mimeType(_ name: String) -> String {
        let end = name.split(separator: ".").last.map { $0.lowercased() } ?? ""
        return known.first { $0.extensions.contains(end) }?.mime ?? "application/octet-stream"
    }
}

/// The files of the app's own, and reading and writing of any.
enum LinuxFiles {
    static func environment(_ name: String) -> String { getenv(name).map { String(cString: $0) } ?? "" }
    static func lastName(_ name: String) -> String {
        let last = name.split(separator: "/").last.map { String($0) } ?? ""
        return last.isEmpty || last == "." || last == ".." ? "file" : last
    }
    /// The user's cache, in a folder of the program's.
    static var folder: String {
        let cache = environment("XDG_CACHE_HOME")
        let program = lastName(CommandLine.arguments.first ?? "app")
        return (cache.isEmpty ? environment("HOME") + "/.cache" : cache) + "/" + program + "/ComposeShared"
    }
    static func uri(_ path: String) -> String { URL(fileURLWithPath: path).absoluteString }
    static func path(_ uri: String, failing code: String) throws -> String {
        guard let url = URL(string: uri), url.isFileURL else { throw PlatformError(code: code, message: "Not a file uri: \(uri)") }
        return url.path
    }
    static func failure(_ code: String, _ path: String) -> PlatformError {
        PlatformError(code: code, message: "\(path): \(String(cString: strerror(errno)))")
    }
    /// A place for a file of this name, in a folder of its own so that two of the same name stay apart.
    static func place(_ name: String, in folder: String) throws -> String {
        let own = folder + "/" + UUID().uuidString
        var made = own.hasPrefix("/") ? "" : "."
        for part in own.split(separator: "/") {
            made += "/" + part
            if mkdir(made, 0o700) != 0 && errno != EEXIST { throw failure("write", made) }
        }
        return own + "/" + lastName(name)
    }
    static func read(_ path: String, maxBytes: Int) throws -> (bytes: [UInt8], size: Int) {
        guard let file = fopen(path, "rb") else { throw failure("read", path) }
        defer { fclose(file) }
        var out: [UInt8] = [], buffer = [UInt8](repeating: 0, count: 65536)
        while out.count < maxBytes {
            let n = fread(&buffer, 1, Swift.min(buffer.count, maxBytes - out.count), file)
            if n <= 0 { break }
            out += buffer[0..<Int(n)]
        }
        if ferror(file) != 0 { throw failure("read", path) }
        var size = out.count
        if fseek(file, 0, SEEK_END) == 0 { size = Swift.max(ftell(file), out.count) }
        return (out, size)
    }
    /// `keeping`: only makes the file where there is none.
    static func write(_ path: String, _ bytes: [UInt8], keeping: Bool = false) throws {
        guard let file = fopen(path, keeping ? "ab" : "wb") else { throw failure("write", path) }
        let written = bytes.isEmpty ? 0 : bytes.withUnsafeBufferPointer { Int(fwrite($0.baseAddress, 1, $0.count, file)) }
        if fclose(file) != 0 || written != bytes.count { throw failure("write", path) }
    }
}

extension LinuxPlatformTransport {
    /// The chosen uris; none when the user closed the dialog.
    @MainActor private func chosen(_ choice: LinuxChoice) async throws -> [String] {
        guard let paths = await services.choose(choice) else {
            throw PlatformError(code: "noActivity", message: "No file dialog: no window, or neither the portal nor zenity")
        }
        return paths.map { LinuxFiles.uri($0) }
    }

    func addDocuments() {
        for (id, multiple) in [("media.pick", false), ("media.pickMultiple", true)] {
            contracts[id] = { [unowned self] input in
                let kind = input[portal: "type"].portalString
                let types = kind == "imageOnly" ? ["image/*"] : kind == "videoOnly" ? ["video/*"] : ["image/*", "video/*"]
                let uris = try await chosen(LinuxChoice(multiple: multiple, extensions: FileTypes.extensions(types)))
                return .list(uris.prefix(input[portal: "max"].portalInt ?? 1).map { .string($0) })
            }
        }
        contracts["document.open"] = { [unowned self] input in
            let uris = try await chosen(LinuxChoice(extensions: FileTypes.extensions(input.portalStrings)))
            return uris.first.map { BinaryValue.string($0) } ?? .null
        }
        contracts["document.create"] = { [unowned self] input in
            let name = LinuxFiles.lastName(input[portal: "name"].portalString ?? "")
            let choice = LinuxChoice(save: true, extensions: FileTypes.extensions([input[portal: "mimeType"].portalString ?? ""]),
                                     location: LinuxFiles.environment("HOME") + "/" + name)
            guard let uri = try await chosen(choice).first else { return .null }
            // As on Android, the document is there once it was chosen.
            try LinuxFiles.write(LinuxFiles.path(uri, failing: "write"), [], keeping: true)
            return .string(uri)
        }
        capabilities["content.createFile"] = { input in
            .string(LinuxFiles.uri(try LinuxFiles.place(input.portalString ?? "file", in: LinuxFiles.folder)))
        }
        capabilities["content.read"] = { input in
            let uri = input[portal: "uri"].portalString ?? "", max = input[portal: "maxBytes"].portalInt ?? 0
            return try await Self.background {
                let path = try LinuxFiles.path(uri, failing: "read")
                let (bytes, size) = try LinuxFiles.read(path, maxBytes: Swift.max(max, 0))
                return BinaryValue.map(["name": .string(LinuxFiles.lastName(path)), "mimeType": .string(FileTypes.mimeType(path)),
                                        "size": .int(Int64(size)), "bytes": .bytes(bytes)])
            }
        }
        capabilities["content.write"] = { input in
            let uri = input[portal: "uri"].portalString ?? ""
            guard case let .bytes(bytes) = input[portal: "bytes"] else { throw PlatformError(code: "write", message: "No bytes") }
            try await Self.background { try LinuxFiles.write(LinuxFiles.path(uri, failing: "write"), bytes) }
            return .null
        }
    }
}
#endif
