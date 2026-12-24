package dev.swiftmultiplatform.platform.plugins

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import dev.swiftmultiplatform.platform.*

/** The default network. Needs `ACCESS_NETWORK_STATE` in the app's manifest. */
class ConnectivityPlugin : AndroidCapabilityPlugin {
    override fun registerStreams(streamHub: AndroidStreamHub) {
        streamHub.stream("connectivity") { context, _, emit ->
            val manager = context.getSystemService(ConnectivityManager::class.java)
            fun send(capabilities: NetworkCapabilities?) = emit(mapOf(
                "connected" to (capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true),
                "metered" to (capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) == false)))
            val callback = object : ConnectivityManager.NetworkCallback() {
                override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) { send(networkCapabilities) }
                override fun onLost(network: Network) { send(null) }
            }
            manager.registerDefaultNetworkCallback(callback)
            send(manager.getNetworkCapabilities(manager.activeNetwork))
            val stop = { manager.unregisterNetworkCallback(callback) }
            stop
        }
    }
}
