package dev.swiftmultiplatform.platform

/** One SDK behind the bridge. Adding one needs no new JNI. */
interface AndroidCapabilityPlugin {
    fun registerLaunchers(router: AndroidActivityResultRouter) {}
    fun registerCapabilities(dispatcher: AndroidCapabilityDispatcher) {}
    fun registerStreams(streamHub: AndroidStreamHub) {}
}
