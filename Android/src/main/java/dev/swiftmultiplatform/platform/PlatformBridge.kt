package dev.swiftmultiplatform.platform

import android.os.Handler
import android.os.Looper
import androidx.activity.ComponentActivity
import dev.swiftmultiplatform.Bridge
import dev.swiftmultiplatform.platform.plugins.*

/**
 * Kotlin's half of the Swift target SwiftMultiplatformPlatformBridge. An activity calls [install] in its onCreate
 * (ComposeActivity does); an app without the Swift target is left alone.
 */
object PlatformBridge {
    val router = AndroidActivityResultRouter()
    val dispatcher = AndroidCapabilityDispatcher()
    val streams = AndroidStreamHub()
    private val main = Handler(Looper.getMainLooper())
    /** Null until the first [install] has found out whether Swift has its half. */
    private var attached: Boolean? = null
    private val installed = java.util.WeakHashMap<ComponentActivity, Boolean>()

    /** Another SDK: its launchers, calls and streams. Before the first [install] or after it. */
    fun add(plugin: AndroidCapabilityPlugin) {
        plugin.registerLaunchers(router)
        plugin.registerCapabilities(dispatcher)
        plugin.registerStreams(streams)
    }

    init {
        add(CorePermissionsPlugin())
        add(MediaPickerPlugin())
        add(SharePlugin())
        add(LinkPlugin())
        add(NotificationsPlugin())
        add(ConnectivityPlugin())
        add(ScreenPlugin())
        add(CameraPlugin())
        dispatcher.capability("platform.isAvailable") { it.success(router.has(it.input as String) || dispatcher.has(it.input as String)) }
    }

    /** In `onCreate`, after `super.onCreate`: results that wait for the app are only handed out to launchers that are back by `onStart`. */
    fun install(activity: ComponentActivity) {
        if (attached == false || installed.put(activity, true) != null) return
        Bridge.load()
        attached = try { nativeAttach(); true } catch (e: UnsatisfiedLinkError) { false }
        if (attached != true) return
        CurrentActivityTracker.track(activity)
        NotificationTaps.watch(activity)
        router.install(activity)
    }

    internal fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) block() else main.post(block)
    }

    // Swift calls these, and has the other side of the external ones. Not internal: Kotlin changes such names.
    @JvmStatic fun registerLauncher(key: String, contractId: String) = router.register(key, contractId)
    @JvmStatic fun unregisterLauncher(key: String) = router.unregister(key)
    @JvmStatic fun launchExternal(key: String, contractId: String, payload: ByteArray) = router.launch(key, contractId, payload)
    @JvmStatic fun invokeCapability(requestId: Long, capabilityId: String, payload: ByteArray) = dispatcher.invoke(requestId, capabilityId, payload)
    @JvmStatic fun cancelCapability(requestId: Long) = dispatcher.cancel(requestId)
    @JvmStatic fun subscribeStream(subscriptionId: Long, streamId: String, config: ByteArray) = streams.subscribe(subscriptionId, streamId, config)
    @JvmStatic fun unsubscribeStream(subscriptionId: Long) = streams.unsubscribe(subscriptionId)

    @JvmStatic private external fun nativeAttach()
    @JvmStatic external fun nativeLauncherResult(key: String, payload: ByteArray)
    @JvmStatic external fun nativeCapabilityResult(requestId: Long, payload: ByteArray)
    @JvmStatic external fun nativeStreamEvent(subscriptionId: Long, payload: ByteArray)

    internal fun answer(value: Any?): ByteArray = BinaryValue.encode(mapOf("value" to value))
    internal fun failure(code: String, message: String?): ByteArray =
        BinaryValue.encode(mapOf("errorCode" to code, "errorMessage" to (message ?: "")))
}
