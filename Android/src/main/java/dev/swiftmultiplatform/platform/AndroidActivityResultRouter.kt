package dev.swiftmultiplatform.platform

import android.content.Context
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContract

/** A contract with the way its input comes from Swift and its result goes back. */
class BridgeContract<I, O>(
    val contract: ActivityResultContract<I, O>,
    val input: (Context, Any?) -> I,
    val output: (Context, O) -> Any?,
)

/**
 * Swift's launchers on the activity's `ActivityResultRegistry`. The keys in use are saved, and registered again in
 * onCreate, so that a result also arrives after the process was killed.
 */
class AndroidActivityResultRouter {
    private val contracts = HashMap<String, BridgeContract<Any?, Any?>>()
    /** key to contract id */
    private val keys = LinkedHashMap<String, String>()
    private val launchers = HashMap<String, ActivityResultLauncher<Any?>>()
    /** Whose registry they are on: after a second activity has closed, the first one needs its own again. */
    private var owner = java.lang.ref.WeakReference<ComponentActivity>(null)

    @Suppress("UNCHECKED_CAST")
    fun <I, O> contract(id: String, contract: BridgeContract<I, O>) { contracts[id] = contract as BridgeContract<Any?, Any?> }

    internal fun has(contractId: String) = contracts.containsKey(contractId)

    internal fun install(activity: ComponentActivity) {
        launchers.clear()       // they belonged to the activity before
        owner = java.lang.ref.WeakReference(activity)
        val saved = activity.savedStateRegistry.consumeRestoredStateForKey(STATE)
        activity.savedStateRegistry.registerSavedStateProvider(STATE) {
            Bundle().apply { keys.forEach { (key, id) -> putString(key, id) } }
        }
        saved?.let { bundle -> bundle.keySet().forEach { key -> bundle.getString(key)?.let { register(key, it) } } }
        keys.toList().forEach { (key, id) -> register(key, id) }       // asked for while there was no activity
    }

    fun register(key: String, contractId: String) {
        keys[key] = contractId
        val activity = CurrentActivityTracker.activity ?: return
        if (owner.get() !== activity) { launchers.clear(); owner = java.lang.ref.WeakReference(activity) }
        if (launchers.containsKey(key)) return
        val bridged = contracts[contractId] ?: return
        launchers[key] = activity.activityResultRegistry.register("swiftmultiplatform:$key", bridged.contract) { result ->
            val payload = runCatching { PlatformBridge.answer(bridged.output(activity.applicationContext, result)) }
                .getOrElse { PlatformBridge.failure("result", it.message) }
            PlatformBridge.nativeLauncherResult(key, payload)
        }
    }

    fun unregister(key: String) {
        keys.remove(key)
        // The registry itself keeps what a launched activity still owes.
        launchers.remove(key)?.unregister()
    }

    fun launch(key: String, contractId: String, payload: ByteArray) {
        register(key, contractId)
        val bridged = contracts[contractId]
        val launcher = launchers[key]
        val context = CurrentActivityTracker.activity
        if (bridged == null || launcher == null || context == null) {
            return PlatformBridge.nativeLauncherResult(key, PlatformBridge.failure("unsupported", "No launcher for $contractId"))
        }
        runCatching { launcher.launch(bridged.input(context, BinaryValue.decode(payload))) }
            // A SecurityException: the app declares the camera and may not use it yet. The same word as on Apple's platforms.
            .onFailure { PlatformBridge.nativeLauncherResult(key, PlatformBridge.failure(if (it is SecurityException) "denied" else "launch", it.message)) }
    }

    private companion object { const val STATE = "dev.swiftmultiplatform.platform.launchers" }
}
