package dev.swiftmultiplatform.platform

import android.content.Context

/** Sends events until the block it returned is run. `emit` may be called from any thread. */
typealias BridgeStream = (context: Context, config: Any?, emit: (Any?) -> Unit) -> (() -> Unit)

class AndroidStreamHub {
    private val streams = HashMap<String, BridgeStream>()
    private val running = HashMap<Long, () -> Unit>()

    fun stream(id: String, start: BridgeStream) { streams[id] = start }

    internal fun subscribe(subscriptionId: Long, streamId: String, config: ByteArray) {
        val context = CurrentActivityTracker.applicationContext ?: return failed(subscriptionId, "no context")
        val start = streams[streamId] ?: return failed(subscriptionId, "no stream $streamId")
        running[subscriptionId] = {}
        val stop = runCatching {
            start(context, BinaryValue.decode(config)) { value ->
                PlatformBridge.runOnMain {
                    if (running.containsKey(subscriptionId)) PlatformBridge.nativeStreamEvent(subscriptionId, PlatformBridge.answer(value))
                }
            }
        }.getOrElse {
            android.util.Log.w("Compose", "Stream $streamId did not start", it)
            running.remove(subscriptionId)
            return failed(subscriptionId, it.message)
        }
        running[subscriptionId] = stop
    }
    /** Ends the stream in Swift: without an answer it would wait for ever. */
    private fun failed(subscriptionId: Long, message: String?) {
        PlatformBridge.runOnMain { PlatformBridge.nativeStreamEvent(subscriptionId, PlatformBridge.failure("stream", message)) }
    }
    internal fun unsubscribe(subscriptionId: Long) { running.remove(subscriptionId)?.invoke() }
}
