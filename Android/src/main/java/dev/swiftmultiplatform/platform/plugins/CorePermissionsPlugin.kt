package dev.swiftmultiplatform.platform.plugins

import android.Manifest
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.result.contract.ActivityResultContract
import androidx.activity.result.contract.ActivityResultContracts
import dev.swiftmultiplatform.platform.*

/** Runtime permissions by the names of Swift's `AppPermission`. The app's manifest declares the ones it asks for. */
class CorePermissionsPlugin : AndroidCapabilityPlugin {
    override fun registerCapabilities(dispatcher: AndroidCapabilityDispatcher) {
        dispatcher.capability("permissions.status") { it.success(status(it.context, it.input as String)) }
        dispatcher.capability("permissions.openSettings") { request ->
            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", request.context.packageName, null))
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            request.context.startActivity(intent)
            request.success()
        }
    }

    override fun registerLaunchers(router: AndroidActivityResultRouter) {
        // The permission's name goes with the request, so the result can be told in Swift's words also after a restart.
        val contract = object : ActivityResultContract<String, String>() {
            private val multiple = ActivityResultContracts.RequestMultiplePermissions()
            private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            override fun createIntent(context: Context, input: String): Intent {
                prefs(context).edit().putString(PENDING, input).apply()
                // Android 11 and later ignores a question for the background alone: the foreground is asked first.
                val foreground = permissions("locationWhenInUse")
                val asked = if (input == "locationAlways" && foreground.none { granted(context, it) }) foreground else permissions(input)
                return multiple.createIntent(context, asked)
            }
            override fun getSynchronousResult(context: Context, input: String): SynchronousResult<String>? =
                if (permissions(input).all { granted(context, it) }) SynchronousResult(status(context, input)) else null
            override fun parseResult(resultCode: Int, intent: Intent?): String {
                val context = CurrentActivityTracker.applicationContext ?: return "denied"
                // Another request may have been made while this one was up: the answer says what it was about.
                val asked = intent?.getStringArrayExtra(ActivityResultContracts.RequestMultiplePermissions.EXTRA_PERMISSIONS)?.toSet().orEmpty()
                val pending = prefs(context).getString(PENDING, "") ?: ""
                val named = if (asked.isEmpty()) null else NAMES.firstOrNull { permissions(it).toSet() == asked }
                return status(context, named?.takeUnless { it == "locationWhenInUse" && pending == "locationAlways" } ?: pending)
            }
        }
        router.contract("permissions.request", BridgeContract(contract, { _, input -> input as String }, { _, result -> result }))
    }

    private fun permissions(name: String): Array<String> = when (name) {
        "camera" -> arrayOf(Manifest.permission.CAMERA)
        "microphone" -> arrayOf(Manifest.permission.RECORD_AUDIO)
        "notifications" -> if (Build.VERSION.SDK_INT >= 33) arrayOf(Manifest.permission.POST_NOTIFICATIONS) else emptyArray()
        "locationWhenInUse" -> arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        "locationAlways" -> arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        "photosRead" -> when {
            Build.VERSION.SDK_INT >= 34 -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
            Build.VERSION.SDK_INT >= 33 -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES)
            else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
        "bluetooth" -> if (Build.VERSION.SDK_INT >= 31) arrayOf(Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.BLUETOOTH_SCAN) else emptyArray()
        else -> emptyArray()
    }

    private fun granted(context: Context, permission: String) =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    private fun declared(context: Context, permission: String): Boolean {
        val info = context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_PERMISSIONS)
        return info.requestedPermissions?.contains(permission) == true
    }

    private fun status(context: Context, name: String): String {
        if (name == "camera" && !context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) return "unavailable"
        val permissions = permissions(name)
        if (permissions.isEmpty()) {
            if (name == "notifications") {
                return if (context.getSystemService(NotificationManager::class.java).areNotificationsEnabled()) "granted" else "permanentlyDenied"
            }
            return if (name == "bluetooth") "granted" else "unavailable"
        }
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        // Once granted, an earlier no is forgotten: a grant for one time runs out and can be asked for again.
        if (permissions.any { granted(context, it) }) prefs.edit().remove("refused.$name").apply()
        if (name == "photosRead" && Build.VERSION.SDK_INT >= 34) {
            if (granted(context, permissions[0])) return "granted"
            if (granted(context, permissions[1])) return "limited"
        } else if (permissions.any { granted(context, it) }) {
            return "granted"
        }
        if (permissions.none { declared(context, it) }) return "unavailable"
        val activity = CurrentActivityTracker.activity
        // Android wants a reason after the first real no, and stops wanting one after the last. A question that was only
        // closed is neither, so a missing reason counts as final only when there was one before.
        if (activity != null && permissions.any { activity.shouldShowRequestPermissionRationale(it) }) {
            prefs.edit().putBoolean("refused.$name", true).apply()
            return "shouldShowRationale"
        }
        return if (prefs.getBoolean("refused.$name", false)) "permanentlyDenied" else "denied"
    }

    private companion object {
        const val PREFS = "dev.swiftmultiplatform.platform.permissions"
        const val PENDING = "pending"
        val NAMES = listOf("camera", "microphone", "notifications", "locationWhenInUse", "locationAlways", "photosRead", "bluetooth")
    }
}
