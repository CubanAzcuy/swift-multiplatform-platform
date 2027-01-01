package dev.swiftmultiplatform.platform

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CaptureRulesTest {
    private val camera = "android.permission.CAMERA"

    @Test fun declaredAndNotGrantedAsksFirst() = assertTrue(asksFirst(arrayOf(camera), camera, granted = false))

    @Test fun grantedOrNotDeclaredLaunchesAtOnce() {
        assertFalse(asksFirst(arrayOf(camera), camera, granted = true))
        assertFalse(asksFirst(arrayOf("android.permission.INTERNET"), camera, granted = false))
        assertFalse(asksFirst(null, camera, granted = false))
    }
}
