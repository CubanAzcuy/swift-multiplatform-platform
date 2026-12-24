package dev.swiftmultiplatform.platform.plugins

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import dev.swiftmultiplatform.platform.*

/** A custom tab where the browser has them: this extra is all that CustomTabsIntent needs to ask for one. */
class LinkPlugin : AndroidCapabilityPlugin {
    override fun registerCapabilities(dispatcher: AndroidCapabilityDispatcher) {
        dispatcher.capability("link.open") { request ->
            val activity = request.activity ?: return@capability request.failure("noActivity")
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(request.input as String))
            intent.putExtras(Bundle().apply { putBinder("android.support.customtabs.extra.SESSION", null) })
            activity.startActivity(intent)     // ActivityNotFoundException: the call fails
            request.success()
        }
    }
}
