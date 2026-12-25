package dev.swiftmultiplatform.platform.plugins

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContract
import androidx.activity.result.contract.ActivityResultContracts
import dev.swiftmultiplatform.platform.*
import java.util.concurrent.Executors

/** The photo picker, the document pickers, and reading and writing what they give back. */
class MediaPickerPlugin : AndroidCapabilityPlugin {
    private val io = Executors.newSingleThreadExecutor()

    @Suppress("UNCHECKED_CAST")
    override fun registerLaunchers(router: AndroidActivityResultRouter) {
        fun media(input: Any?): Pair<PickVisualMediaRequest, Int> {
            val map = input as Map<String, Any?>
            val type = when (map["type"]) {
                "videoOnly" -> ActivityResultContracts.PickVisualMedia.VideoOnly
                "imageAndVideo" -> ActivityResultContracts.PickVisualMedia.ImageAndVideo
                else -> ActivityResultContracts.PickVisualMedia.ImageOnly
            }
            return PickVisualMediaRequest(type) to (map["max"] as Long).toInt()
        }
        val single = ActivityResultContracts.PickVisualMedia()
        router.contract("media.pick", BridgeContract(single, { _, input -> media(input).first }) { _, uri ->
            listOfNotNull(uri?.toString())
        })
        // The limit is a part of the contract in androidx, and of the input here.
        val multiple = object : ActivityResultContract<Pair<PickVisualMediaRequest, Int>, List<Uri>>() {
            override fun createIntent(context: Context, input: Pair<PickVisualMediaRequest, Int>) =
                ActivityResultContracts.PickMultipleVisualMedia(input.second).createIntent(context, input.first)
            override fun parseResult(resultCode: Int, intent: Intent?) =
                ActivityResultContracts.PickMultipleVisualMedia(2).parseResult(resultCode, intent)
        }
        router.contract("media.pickMultiple", BridgeContract(multiple, { _, input -> media(input) }) { _, uris ->
            uris.map { it.toString() }
        })
        router.contract("document.open", BridgeContract(ActivityResultContracts.OpenDocument(), { _, input ->
            val types = (input as List<String>).toTypedArray()
            if (types.isEmpty()) arrayOf("*/*") else types
        }) { context, uri -> uri?.also { keep(context, it) }?.toString() })
        val create = object : ActivityResultContract<Pair<String, String>, Uri?>() {
            override fun createIntent(context: Context, input: Pair<String, String>) =
                ActivityResultContracts.CreateDocument(input.second).createIntent(context, input.first)
            override fun parseResult(resultCode: Int, intent: Intent?) =
                ActivityResultContracts.CreateDocument("*/*").parseResult(resultCode, intent)
        }
        router.contract("document.create", BridgeContract(create, { _, input ->
            val map = input as Map<String, Any?>
            (map["name"] as String) to (map["mimeType"] as String)
        }) { context, uri -> uri?.also { keep(context, it) }?.toString() })
    }

    /** The app may still read, and where granted write, it after a restart, where the provider allows that. */
    private fun keep(context: Context, uri: Uri) {
        val read = Intent.FLAG_GRANT_READ_URI_PERMISSION
        runCatching { context.contentResolver.takePersistableUriPermission(uri, read or Intent.FLAG_GRANT_WRITE_URI_PERMISSION) }
            .onFailure { runCatching { context.contentResolver.takePersistableUriPermission(uri, read) } }
    }

    override fun registerCapabilities(dispatcher: AndroidCapabilityDispatcher) {
        dispatcher.capability("content.read") { request ->
            val uri = Uri.parse(request.field("uri"))
            val max = request.field<Long>("maxBytes").toInt()
            val resolver = request.context.contentResolver
            io.execute {
                runCatching {
                    var name = uri.lastPathSegment ?: ""
                    var size = -1L
                    resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
                        if (it.moveToFirst()) {
                            name = it.getString(0) ?: name
                            if (!it.isNull(1)) size = it.getLong(1)
                        }
                    }
                    val bytes = resolver.openInputStream(uri)!!.use { stream ->
                        val out = java.io.ByteArrayOutputStream()
                        val buffer = ByteArray(64 * 1024)
                        while (out.size() < max) {
                            val n = stream.read(buffer, 0, minOf(buffer.size, max - out.size()))
                            if (n < 0) break
                            out.write(buffer, 0, n)
                        }
                        out.toByteArray()
                    }
                    request.success(mapOf("name" to name, "mimeType" to (resolver.getType(uri) ?: ""),
                        "size" to (if (size < 0) bytes.size.toLong() else size), "bytes" to bytes))
                }.onFailure { request.failure("read", it.message) }
            }
        }
        dispatcher.capability("content.write") { request ->
            val uri = Uri.parse(request.field("uri"))
            val bytes = request.field<ByteArray>("bytes")
            val resolver = request.context.contentResolver
            io.execute {
                runCatching { resolver.openOutputStream(uri, "wt")!!.use { it.write(bytes) }; request.success() }
                    .onFailure { request.failure("write", it.message) }
            }
        }
    }
}
