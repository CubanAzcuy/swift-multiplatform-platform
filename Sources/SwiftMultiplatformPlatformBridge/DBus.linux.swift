/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// The session bus with libdbus, loaded when first needed so that nothing has to be there to build or to start. The programs
// the desktop's settings are read with can't do this: a portal answers the connection that asked, and no other.
#if os(Linux)
import Glibc
import SwiftMultiplatformFoundation

/// The functions of libdbus-1 that are used. A message and a connection are opaque; an iterator and an error are structures of
/// the caller's, here blocks of memory larger than they are.
struct LibDBus: @unchecked Sendable {
    typealias Pointer = OpaquePointer
    typealias Memory = UnsafeMutableRawPointer
    typealias Text = UnsafePointer<CChar>

    var errorInit: @convention(c) (Memory) -> Void
    var errorFree: @convention(c) (Memory) -> Void
    var busGet: @convention(c) (Int32, Memory) -> Pointer?
    var setExitOnDisconnect: @convention(c) (Pointer, UInt32) -> Void
    var close: @convention(c) (Pointer) -> Void
    var unref: @convention(c) (Pointer) -> Void
    var send: @convention(c) (Pointer, Pointer, Int32, Memory) -> Pointer?
    var readWrite: @convention(c) (Pointer, Int32) -> UInt32
    var pop: @convention(c) (Pointer) -> Pointer?
    var newCall: @convention(c) (Text, Text, Text, Text) -> Pointer?
    var messageUnref: @convention(c) (Pointer) -> Void
    var type: @convention(c) (Pointer) -> Int32
    var path: @convention(c) (Pointer) -> Text?
    var interface: @convention(c) (Pointer) -> Text?
    var member: @convention(c) (Pointer) -> Text?
    var initAppend: @convention(c) (Pointer, Memory) -> Void
    var appendBasic: @convention(c) (Memory, Int32, UnsafeRawPointer) -> UInt32
    var openContainer: @convention(c) (Memory, Int32, Text?, Memory) -> UInt32
    var closeContainer: @convention(c) (Memory, Memory) -> UInt32
    var iterInit: @convention(c) (Pointer, Memory) -> UInt32
    var argType: @convention(c) (Memory) -> Int32
    var getBasic: @convention(c) (Memory, Memory) -> Void
    var recurse: @convention(c) (Memory, Memory) -> Void
    var next: @convention(c) (Memory) -> UInt32

    /// nil where there is no libdbus.
    static let shared: LibDBus? = LibDBus()

    private static func symbol<T>(_ library: Memory, _ name: String, _ found: inout Bool) -> T {
        let address = dlsym(library, "dbus_" + name)
        if address == nil { found = false }
        return unsafeBitCast(address, to: T.self)
    }

    private init?() {
        guard let library = dlopen("libdbus-1.so.3", RTLD_NOW) else { return nil }
        var found = true
        let initThreads: (@convention(c) () -> UInt32)? = Self.symbol(library, "threads_init_default", &found)
        errorInit = Self.symbol(library, "error_init", &found)
        errorFree = Self.symbol(library, "error_free", &found)
        busGet = Self.symbol(library, "bus_get_private", &found)
        setExitOnDisconnect = Self.symbol(library, "connection_set_exit_on_disconnect", &found)
        close = Self.symbol(library, "connection_close", &found)
        unref = Self.symbol(library, "connection_unref", &found)
        send = Self.symbol(library, "connection_send_with_reply_and_block", &found)
        readWrite = Self.symbol(library, "connection_read_write", &found)
        pop = Self.symbol(library, "connection_pop_message", &found)
        newCall = Self.symbol(library, "message_new_method_call", &found)
        messageUnref = Self.symbol(library, "message_unref", &found)
        type = Self.symbol(library, "message_get_type", &found)
        path = Self.symbol(library, "message_get_path", &found)
        interface = Self.symbol(library, "message_get_interface", &found)
        member = Self.symbol(library, "message_get_member", &found)
        initAppend = Self.symbol(library, "message_iter_init_append", &found)
        appendBasic = Self.symbol(library, "message_iter_append_basic", &found)
        openContainer = Self.symbol(library, "message_iter_open_container", &found)
        closeContainer = Self.symbol(library, "message_iter_close_container", &found)
        iterInit = Self.symbol(library, "message_iter_init", &found)
        argType = Self.symbol(library, "message_iter_get_arg_type", &found)
        getBasic = Self.symbol(library, "message_iter_get_basic", &found)
        recurse = Self.symbol(library, "message_iter_recurse", &found)
        next = Self.symbol(library, "message_iter_next", &found)
        guard found, initThreads?() != 0 else { return nil }
    }

    /// Room for a DBusMessageIter or a DBusError, zeroed. The caller deallocates it.
    static func block() -> Memory {
        let memory = Memory.allocate(byteCount: 128, alignment: 16)
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: 128)
        return memory
    }

    // D-Bus's type codes are the letters of its signatures.
    private static func code(_ letter: Character) -> Int32 { Int32(letter.asciiValue!) }
    private static func signature(_ value: DBusValue) -> String {
        switch value {
        case .bool: return "b"
        case .uint32: return "u"
        case .int: return "x"
        case .string: return "s"
        case .path: return "o"
        case .fd: return "h"
        case .dict: return "a{sv}"
        case .array: return "av"
        }
    }

    /// The message of a call. The caller unrefs it.
    func message(_ call: PortalCall) -> Pointer? {
        guard let message = newCall("org.freedesktop.portal.Desktop", call.path, call.interface, call.method) else { return nil }
        let iterator = Self.block()
        defer { iterator.deallocate() }
        initAppend(message, iterator)
        for value in call.arguments { append(value, iterator) }
        return message
    }

    private func appendText(_ text: String, _ letter: Character, _ iterator: Memory) {
        text.withCString { start in
            var start: Text? = start
            _ = appendBasic(iterator, Self.code(letter), &start)
        }
    }
    private func container(_ letter: Character, _ signature: String?, _ iterator: Memory, _ fill: (Memory) -> Void) {
        let inner = Self.block()
        defer { inner.deallocate() }
        if let signature {
            signature.withCString { _ = openContainer(iterator, Self.code(letter), $0, inner) }
        } else {
            _ = openContainer(iterator, Self.code(letter), nil, inner)
        }
        fill(inner)
        _ = closeContainer(iterator, inner)
    }
    private func append(_ value: DBusValue, _ iterator: Memory) {
        switch value {
        case .bool(let b): var number: UInt32 = b ? 1 : 0; _ = appendBasic(iterator, Self.code("b"), &number)
        case .uint32(var n): _ = appendBasic(iterator, Self.code("u"), &n)
        case .int(var n): _ = appendBasic(iterator, Self.code("x"), &n)
        case .fd(var n): _ = appendBasic(iterator, Self.code("h"), &n)
        case .string(let s): appendText(s, "s", iterator)
        case .path(let s): appendText(s, "o", iterator)
        case .dict(let entries):
            container("a", "{sv}", iterator) { array in
                for (key, value) in entries.sorted(by: { $0.key < $1.key }) {
                    container("e", nil, array) { entry in
                        appendText(key, "s", entry)
                        container("v", Self.signature(value), entry) { append(value, $0) }
                    }
                }
            }
        case .array(let values):
            container("a", "v", iterator) { array in
                for value in values { container("v", Self.signature(value), array) { append(value, $0) } }
            }
        }
    }

    /// The values of a message.
    func values(_ message: Pointer) -> [DBusValue] {
        let iterator = Self.block()
        defer { iterator.deallocate() }
        guard iterInit(message, iterator) != 0 else { return [] }
        return read(iterator)
    }
    private func read(_ iterator: Memory) -> [DBusValue] {
        var out: [DBusValue] = []
        while argType(iterator) != 0 {
            if let value = readOne(iterator) { out.append(value) }
            _ = next(iterator)
        }
        return out
    }
    /// nil for a type the portals' answers have no use for here.
    private func readOne(_ iterator: Memory) -> DBusValue? {
        let type = Character(UnicodeScalar(UInt8(truncatingIfNeeded: argType(iterator))))
        if "vare".contains(type) {
            let inner = Self.block()
            defer { inner.deallocate() }
            recurse(iterator, inner)
            if type == "v" { return readOne(inner) }
            if type != "a" { return .array(read(inner)) }
            let items = read(inner)
            // An array of pairs with a text first is a dictionary.
            var entries: [String: DBusValue] = [:]
            for case let .array(pair) in items where pair.count == 2 {
                if case let .string(key) = pair[0] { entries[key] = pair[1] }
            }
            return !items.isEmpty && entries.count == items.count ? .dict(entries) : .array(items)
        }
        var raw: UInt64 = 0
        return withUnsafeMutableBytes(of: &raw) { bytes -> DBusValue? in
            let at = bytes.baseAddress!
            getBasic(iterator, at)
            switch type {
            case "b": return .bool(at.load(as: UInt32.self) != 0)
            case "u": return .uint32(at.load(as: UInt32.self))
            case "i": return .int(Int64(at.load(as: Int32.self)))
            case "x": return .int(at.load(as: Int64.self))
            case "h": return .fd(at.load(as: Int32.self))
            case "s": return .string(at.load(as: Text?.self).map { String(cString: $0) } ?? "")
            case "o": return .path(at.load(as: Text?.self).map { String(cString: $0) } ?? "")
            default: return nil
            }
        }
    }
}

final class DBusConnection: PortalConnection {
    private let dbus: LibDBus
    private let connection: LibDBus.Pointer

    init() throws {
        guard let dbus = LibDBus.shared else { throw PlatformError(code: "unsupported", message: "No libdbus-1.so.3") }
        let error = LibDBus.block()
        dbus.errorInit(error)
        defer { dbus.errorFree(error); error.deallocate() }
        guard let connection = dbus.busGet(0, error) else {     // 0: the session bus
            throw PlatformError(code: "unsupported", message: Self.message(error, "No session bus"))
        }
        dbus.setExitOnDisconnect(connection, 0)
        self.dbus = dbus
        self.connection = connection
    }
    deinit { dbus.close(connection); dbus.unref(connection) }

    /// DBusError begins with its name and its message.
    private static func message(_ error: LibDBus.Memory, _ otherwise: String) -> String {
        error.load(fromByteOffset: MemoryLayout<UnsafeRawPointer>.stride, as: LibDBus.Text?.self).map { String(cString: $0) } ?? otherwise
    }

    func call(_ call: PortalCall) throws -> [DBusValue] {
        guard let message = dbus.message(call) else { throw PlatformError(code: "failed", message: "Out of memory") }
        defer { dbus.messageUnref(message) }
        let error = LibDBus.block()
        dbus.errorInit(error)
        defer { dbus.errorFree(error); error.deallocate() }
        guard let reply = dbus.send(connection, message, 10_000, error) else {
            throw PlatformError(code: "failed", message: Self.message(error, "\(call.method) got no reply"))
        }
        defer { dbus.messageUnref(reply) }
        return dbus.values(reply)
    }

    func signals(waiting milliseconds: Int32) throws -> [PortalSignal] {
        var out = take()
        if !out.isEmpty { return out }
        guard dbus.readWrite(connection, milliseconds) != 0 else { throw PlatformError(code: "failed", message: "The session bus is gone") }
        out = take()
        return out
    }
    private func take() -> [PortalSignal] {
        var out: [PortalSignal] = []
        while let message = dbus.pop(connection) {
            defer { dbus.messageUnref(message) }
            guard dbus.type(message) == 4, let path = dbus.path(message), let interface = dbus.interface(message),     // 4: a signal
                  let member = dbus.member(message) else { continue }
            out.append(PortalSignal(path: String(cString: path), interface: String(cString: interface), member: String(cString: member),
                                    arguments: dbus.values(message)))
        }
        return out
    }
}
#endif
