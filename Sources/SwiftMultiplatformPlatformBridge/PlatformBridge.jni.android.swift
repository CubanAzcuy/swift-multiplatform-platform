/*
 * Copyright 2026 The Android Open Source Project
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
// JNI, in the style of ComposeView.jni.android.swift. Kotlin's half is dev.swiftmultiplatform.platform.PlatformBridge.
#if os(Android)
import Android
import Dispatch
import SwiftMultiplatformFoundation
import SwiftMultiplatformRuntime

private typealias Env = UnsafeMutablePointer<JNIEnv?>

/// Calls Kotlin on the main thread, whose JNI environment `attach` gave. Everything is queued, so the order is kept.
private final class JNITransport: PlatformBridgeTransport, @unchecked Sendable {
    nonisolated(unsafe) var env: Env!
    nonisolated(unsafe) var bridge: jclass!
    nonisolated(unsafe) var register, unregister, launch, invoke, cancel, subscribe, unsubscribe: jmethodID!

    private var jni: JNINativeInterface { env.pointee!.pointee }
    private func string(_ s: String) -> jvalue {
        let units = Array(s.utf16)
        return jvalue(l: units.withUnsafeBufferPointer { jni.NewString!(env, $0.baseAddress, jsize($0.count)) })
    }
    private func array(_ bytes: [UInt8]) -> jvalue {
        let array = jni.NewByteArray!(env, jsize(bytes.count))
        bytes.withUnsafeBufferPointer {
            $0.withMemoryRebound(to: jbyte.self) { jni.SetByteArrayRegion!(env, array, 0, jsize($0.count), $0.baseAddress) }
        }
        return jvalue(l: array)
    }
    private func call(_ method: @escaping @Sendable () -> jmethodID?, _ arguments: @escaping @Sendable () -> [jvalue]) {
        DispatchQueue.main.async { [self] in
            // No return to Java here, so the local references are freed by hand.
            _ = jni.PushLocalFrame!(env, 8)
            jni.CallStaticVoidMethodA!(env, bridge, method(), arguments())
            if jni.ExceptionCheck!(env) != 0 { jni.ExceptionDescribe!(env); jni.ExceptionClear!(env) }
            _ = jni.PopLocalFrame!(env, nil)
        }
    }

    func registerLauncher(key: String, contractId: String) {
        call({ self.register }) { [self.string(key), self.string(contractId)] }
    }
    func unregisterLauncher(key: String) { call({ self.unregister }) { [self.string(key)] } }
    func launchExternal(key: String, contractId: String, inputPayload: [UInt8]) {
        call({ self.launch }) { [self.string(key), self.string(contractId), self.array(inputPayload)] }
    }
    func invokeCapability(requestId: Int64, capabilityId: String, payload: [UInt8]) {
        call({ self.invoke }) { [jvalue(j: requestId), self.string(capabilityId), self.array(payload)] }
    }
    func cancelCapability(requestId: Int64) { call({ self.cancel }) { [jvalue(j: requestId)] } }
    func subscribeStream(subscriptionId: Int64, streamId: String, configPayload: [UInt8]) {
        call({ self.subscribe }) { [jvalue(j: subscriptionId), self.string(streamId), self.array(configPayload)] }
    }
    func unsubscribeStream(subscriptionId: Int64) { call({ self.unsubscribe }) { [jvalue(j: subscriptionId)] } }
}

private let transport = JNITransport()

private func bytes(_ env: Env, _ array: jbyteArray?) -> [UInt8] {
    guard let array else { return [] }
    let jni = env.pointee!.pointee, count = Int(jni.GetArrayLength!(env, array))
    return [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
        buffer.withMemoryRebound(to: jbyte.self) { jni.GetByteArrayRegion!(env, array, 0, jsize(count), $0.baseAddress) }
        filled = count
    }
}
private func text(_ env: Env, _ s: jstring) -> String {
    let jni = env.pointee!.pointee, count = jni.GetStringLength!(env, s)
    let units = [UInt16](unsafeUninitializedCapacity: Int(count)) { buffer, filled in
        jni.GetStringRegion!(env, s, 0, count, buffer.baseAddress!)
        filled = Int(count)
    }
    return String(decoding: units, as: UTF16.self)
}

@_cdecl("Java_dev_swiftmultiplatform_platform_PlatformBridge_nativeAttach")
public func platformBridgeAttach(_ env: UnsafeMutablePointer<JNIEnv?>, _ cls: jclass) {
    let jni = env.pointee!.pointee
    transport.env = env
    if transport.bridge == nil {
        transport.bridge = jni.NewGlobalRef!(env, cls)
        func method(_ name: String, _ signature: String) -> jmethodID? { jni.GetStaticMethodID!(env, cls, name, signature) }
        let string = "Ljava/lang/String;"
        transport.register = method("registerLauncher", "(\(string)\(string))V")
        transport.unregister = method("unregisterLauncher", "(\(string))V")
        transport.launch = method("launchExternal", "(\(string)\(string)[B)V")
        transport.invoke = method("invokeCapability", "(J\(string)[B)V")
        transport.cancel = method("cancelCapability", "(J)V")
        transport.subscribe = method("subscribeStream", "(J\(string)[B)V")
        transport.unsubscribe = method("unsubscribeStream", "(J)V")
    }
    PlatformBridge.shared.transport = transport
}

@_cdecl("Java_dev_swiftmultiplatform_platform_PlatformBridge_nativeLauncherResult")
public func platformBridgeLauncherResult(_ env: UnsafeMutablePointer<JNIEnv?>, _ cls: jclass, _ key: jstring, _ payload: jbyteArray?) {
    PlatformBridge.shared.launchers.deliver(key: text(env, key), payload: bytes(env, payload))
}
@_cdecl("Java_dev_swiftmultiplatform_platform_PlatformBridge_nativeCapabilityResult")
public func platformBridgeCapabilityResult(_ env: UnsafeMutablePointer<JNIEnv?>, _ cls: jclass, _ requestId: jlong, _ payload: jbyteArray?) {
    PlatformBridge.shared.capabilities.deliver(requestId: requestId, payload: bytes(env, payload))
}
@_cdecl("Java_dev_swiftmultiplatform_platform_PlatformBridge_nativeStreamEvent")
public func platformBridgeStreamEvent(_ env: UnsafeMutablePointer<JNIEnv?>, _ cls: jclass, _ subscriptionId: jlong, _ payload: jbyteArray?) {
    PlatformBridge.shared.streams.deliver(subscriptionId: subscriptionId, payload: bytes(env, payload))
}
#endif
