package dev.swiftmultiplatform.platform

// What taking pictures and films decides, apart from Android so that it can be tested without a device.

/** Android refuses the camera app's intents to an app that declares the camera and has not been given it. */
internal fun asksFirst(declared: Array<String>?, permission: String, granted: Boolean) =
    !granted && declared?.contains(permission) == true
