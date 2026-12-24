package dev.swiftmultiplatform.platform

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import java.lang.ref.WeakReference

/** The activity on screen, never kept alive by this. */
object CurrentActivityTracker {
    private var current = WeakReference<ComponentActivity>(null)
    val activity: ComponentActivity? get() = current.get()
    var applicationContext: Context? = null
        private set

    internal fun track(activity: ComponentActivity) {
        applicationContext = activity.applicationContext
        current = WeakReference(activity)
        activity.lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onResume(owner: LifecycleOwner) { current = WeakReference(activity) }
            override fun onDestroy(owner: LifecycleOwner) { if (current.get() === activity) current = WeakReference(null) }
        })
    }
}
