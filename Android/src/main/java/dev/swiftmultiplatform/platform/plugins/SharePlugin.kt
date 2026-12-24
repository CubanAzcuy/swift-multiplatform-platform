package dev.swiftmultiplatform.platform.plugins

import android.content.Intent
import dev.swiftmultiplatform.platform.*

class SharePlugin : AndroidCapabilityPlugin {
    override fun registerCapabilities(dispatcher: AndroidCapabilityDispatcher) {
        dispatcher.capability("share.text") { request ->
            val activity = request.activity ?: return@capability request.failure("noActivity")
            val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, request.field<String>("text"))
            val subject = request.field<String>("subject")
            if (subject.isNotEmpty()) send.putExtra(Intent.EXTRA_SUBJECT, subject)
            activity.startActivity(Intent.createChooser(send, null))
            request.success()
        }
    }
}
