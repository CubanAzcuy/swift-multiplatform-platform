package dev.swiftmultiplatform.platform

import android.content.Context

/** Sends events until the block it returned is run. `emit` may be called from any thread. */
typealias BridgeStream = (context: Context, config: Any?, emit: (Any?) -> Unit) -> (() -> Unit)

class AndroidStreamHub {
    private val streams = HashMap<String, BridgeStream>()
    private val running = HashMap<Long, () -> Unit>()

    fun stream(id: String, start: BridgeStream) { streams[id] = start }

    internal fun subscribe(subscriptionId: Long, streamId: String, config: ByteArray) {
        val context = CurrentActivityTracker.applicationContext ?: return
        val start = streams[streamId] ?: return
        running[subscriptionId] = {}
        val stop = runCatching {
            start(context, BinaryValue.decode(config)) { value ->
                PlatformBridge.runOnMain {
                    if (running.containsKey(subscriptionId)) PlatformBridge.nativeStreamEvent(subscriptionId, PlatformBridge.answer(value))
                }
            }
        }.getOrElse { android.util.Log.w("Compose", "Stream $streamId did not start", it); return }
        running[subscriptionId] = stop
    }
    internal fun unsubscribe(subscriptionId: Long) { running.remove(subscriptionId)?.invoke() }
}
