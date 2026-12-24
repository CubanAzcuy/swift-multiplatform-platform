package dev.swiftmultiplatform.platform.plugins

import android.view.WindowManager
import dev.swiftmultiplatform.platform.*

class ScreenPlugin : AndroidCapabilityPlugin {
    override fun registerCapabilities(dispatcher: AndroidCapabilityDispatcher) {
        dispatcher.capability("screen.keepOn") { request ->
            val window = request.activity?.window ?: return@capability request.failure("noActivity")
            if (request.input as Boolean) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            request.success()
        }
    }
}
