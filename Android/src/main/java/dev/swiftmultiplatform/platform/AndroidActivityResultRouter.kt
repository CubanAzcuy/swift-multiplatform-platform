package dev.swiftmultiplatform.platform

import android.content.Context
import android.content.pm.PackageManager
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContract

/** A permission by Swift's name for it and by the manifest's. */
class NeededPermission(val name: String, val manifest: String)

/** A contract with the way its input comes from Swift and its result goes back. */
class BridgeContract<I, O>(
    val contract: ActivityResultContract<I, O>,
    val input: (Context, Any?) -> I,
    val output: (Context, O) -> Any?,
) {
    /** Asked for before the launch, where the app declares it. */
    var needs: NeededPermission? = null
        private set

    fun needing(permission: NeededPermission) = apply { needs = permission }
}

/**
 * Swift's launchers on the activity's `ActivityResultRegistry`. The keys in use are saved, and registered again in
 * onCreate, so that a result also arrives after the process was killed.
 */
class AndroidActivityResultRouter {
    private val contracts = HashMap<String, BridgeContract<Any?, Any?>>()
    /** key to contract id */
    private val keys = LinkedHashMap<String, String>()
    private val launchers = HashMap<String, ActivityResultLauncher<Any?>>()
    /** The launchers of the permission questions that come before a launch, by the same keys. */
    private val questions = HashMap<String, ActivityResultLauncher<Any?>>()
    /** key to the input of the launch that waits for its question. Saved, like the keys. */
    private val waiting = HashMap<String, ByteArray>()
    /** Whose registry they are on: after a second activity has closed, the first one needs its own again. */
    private var owner = java.lang.ref.WeakReference<ComponentActivity>(null)

    @Suppress("UNCHECKED_CAST")
    fun <I, O> contract(id: String, contract: BridgeContract<I, O>) { contracts[id] = contract as BridgeContract<Any?, Any?> }

    internal fun has(contractId: String) = contracts.containsKey(contractId)

    internal fun install(activity: ComponentActivity) {
        forgetLaunchers()       // they belonged to the activity before
        owner = java.lang.ref.WeakReference(activity)
        val saved = activity.savedStateRegistry.consumeRestoredStateForKey(STATE)
        activity.savedStateRegistry.registerSavedStateProvider(STATE) {
            Bundle().apply { keys.forEach { (key, id) -> putString(key, id) } }
        }
        val inputs = activity.savedStateRegistry.consumeRestoredStateForKey(WAITING)
        activity.savedStateRegistry.registerSavedStateProvider(WAITING) {
            Bundle().apply { waiting.forEach { (key, payload) -> putByteArray(key, payload) } }
        }
        // Before the keys are registered: an answer can arrive while they are.
        inputs?.let { bundle -> bundle.keySet().forEach { key -> bundle.getByteArray(key)?.let { waiting[key] = it } } }
        saved?.let { bundle -> bundle.keySet().forEach { key -> bundle.getString(key)?.let { register(key, it) } } }
        keys.toList().forEach { (key, id) -> register(key, id) }       // asked for while there was no activity
    }

    fun register(key: String, contractId: String) {
        keys[key] = contractId
        val activity = CurrentActivityTracker.activity ?: return
        if (owner.get() !== activity) { forgetLaunchers(); owner = java.lang.ref.WeakReference(activity) }
        if (launchers.containsKey(key)) return
        val bridged = contracts[contractId] ?: return
        launchers[key] = activity.activityResultRegistry.register("swiftmultiplatform:$key", bridged.contract) { result ->
            val payload = runCatching { PlatformBridge.answer(bridged.output(activity.applicationContext, result)) }
                .getOrElse { PlatformBridge.failure("result", it.message) }
            PlatformBridge.nativeLauncherResult(key, payload)
        }
        bridged.needs?.let { registerQuestion(activity, key, it) }
    }

    /** With the same contract as Swift's own permission requests. */
    private fun registerQuestion(activity: ComponentActivity, key: String, needed: NeededPermission) {
        val ask = contracts[PERMISSIONS] ?: return
        questions[key] = activity.activityResultRegistry.register("swiftmultiplatform.permission:$key", ask.contract) { result ->
            val payload = waiting.remove(key) ?: return@register
            when (val status = ask.output(activity.applicationContext, result)) {
                "granted" -> start(key, keys[key], payload)
                "unavailable" -> fail(key, "unavailable", "This device has no ${needed.name}")
                else -> fail(key, "denied", "No ${needed.name} permission ($status)")
            }
        }
    }

    private fun forgetLaunchers() { launchers.clear(); questions.clear() }

    private fun fail(key: String, code: String, message: String?) =
        PlatformBridge.nativeLauncherResult(key, PlatformBridge.failure(code, message))

    fun unregister(key: String) {
        keys.remove(key)
        // The registry itself keeps what a launched activity still owes.
        launchers.remove(key)?.unregister()
        questions.remove(key)?.unregister()
    }

    fun launch(key: String, contractId: String, payload: ByteArray) {
        register(key, contractId)
        val needed = contracts[contractId]?.needs
        val question = questions[key]
        val context = CurrentActivityTracker.activity
        if (needed == null || question == null || context == null || !mustAsk(context, needed.manifest)) {
            return start(key, contractId, payload)
        }
        val ask = contracts.getValue(PERMISSIONS)
        waiting[key] = payload
        runCatching { question.launch(ask.input(context, needed.name)) }
            .onFailure { waiting.remove(key); fail(key, "launch", it.message) }
    }

    private fun mustAsk(context: Context, permission: String): Boolean {
        val info = context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_PERMISSIONS)
        val granted = context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
        return asksFirst(info.requestedPermissions, permission, granted)
    }

    private fun start(key: String, contractId: String?, payload: ByteArray) {
        val bridged = contracts[contractId]
        val launcher = launchers[key]
        val context = CurrentActivityTracker.activity
        if (bridged == null || launcher == null || context == null) {
            return fail(key, "unsupported", "No launcher for $contractId")
        }
        runCatching { launcher.launch(bridged.input(context, BinaryValue.decode(payload))) }
            // The same word as on Apple's platforms.
            .onFailure { fail(key, if (it is SecurityException) "denied" else "launch", it.message) }
    }

    private companion object {
        const val STATE = "dev.swiftmultiplatform.platform.launchers"
        const val WAITING = "dev.swiftmultiplatform.platform.waiting"
        const val PERMISSIONS = "permissions.request"
    }
}
