package dev.swiftmultiplatform.platform

import android.content.Context
import androidx.activity.ComponentActivity

/** One call from Swift. Answer it once, from any thread; after a cancel the answer is dropped. */
class CapabilityRequest internal constructor(
    private val id: Long,
    val input: Any?,
    private val dispatcher: AndroidCapabilityDispatcher,
) {
    val context: Context get() = CurrentActivityTracker.applicationContext!!
    val activity: ComponentActivity? get() = CurrentActivityTracker.activity
    internal var cancelled: (() -> Unit)? = null

    /** Stops the work when Swift's task is cancelled. */
    fun onCancel(block: () -> Unit) { cancelled = block }
    fun success(value: Any? = null) = finish { PlatformBridge.answer(value) }
    fun failure(code: String, message: String? = null) = finish { PlatformBridge.failure(code, message) }
    private fun finish(payload: () -> ByteArray) = PlatformBridge.runOnMain {
        if (dispatcher.done(id)) PlatformBridge.nativeCapabilityResult(id, payload())
    }
    /** The field of a map input. */
    fun <T> field(name: String): T {
        @Suppress("UNCHECKED_CAST")
        return (input as Map<String, Any?>)[name] as T
    }
}

class AndroidCapabilityDispatcher {
    private val capabilities = HashMap<String, (CapabilityRequest) -> Unit>()
    private val running = HashMap<Long, CapabilityRequest>()

    fun capability(id: String, run: (CapabilityRequest) -> Unit) { capabilities[id] = run }
    internal fun has(id: String) = capabilities.containsKey(id)

    internal fun invoke(requestId: Long, capabilityId: String, payload: ByteArray) {
        val request = CapabilityRequest(requestId, BinaryValue.decode(payload), this)
        running[requestId] = request
        val run = capabilities[capabilityId] ?: return request.failure("unsupported", "No capability $capabilityId")
        runCatching { run(request) }.onFailure { request.failure("failed", it.message) }
    }
    internal fun cancel(requestId: Long) { running.remove(requestId)?.cancelled?.invoke() }
    internal fun done(requestId: Long) = running.remove(requestId) != null
}
