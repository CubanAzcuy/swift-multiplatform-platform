package dev.swiftmultiplatform.platform.plugins

import android.Manifest
import android.net.Uri
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import dev.swiftmultiplatform.platform.*
import java.io.File
import java.util.UUID

/** Of its own, so that an app's `FileProvider` stays the app's. */
class ComposeFileProvider : FileProvider()

/** Taking a picture or a film with the camera app, and the place it is written to. */
class CameraPlugin : AndroidCapabilityPlugin {
    private val camera = NeededPermission("camera", Manifest.permission.CAMERA)

    override fun registerLaunchers(router: AndroidActivityResultRouter) {
        router.contract("camera.takePicture", BridgeContract(ActivityResultContracts.TakePicture(),
            { _, input -> Uri.parse(input as String) }) { _, taken -> taken }.needing(camera))
        router.contract("camera.captureVideo", BridgeContract(ActivityResultContracts.CaptureVideo(),
            { _, input -> Uri.parse(input as String) }) { _, taken -> taken }.needing(camera))
    }

    override fun registerCapabilities(dispatcher: AndroidCapabilityDispatcher) {
        dispatcher.capability("content.createFile") { request ->
            val context = request.context
            val asked = File(request.input as String).name.takeIf { it.isNotEmpty() && it != ".." } ?: "file"
            val name = androidFileName(asked)
            val folder = File(context.cacheDir, "compose-shared/${UUID.randomUUID()}").apply { mkdirs() }
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.compose-files", File(folder, name))
            request.success(uri.toString())
        }
    }
}
