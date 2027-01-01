package dev.swiftmultiplatform.platform

import org.junit.Assert.assertEquals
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

    @Test fun aFilmIsNamedMp4() {
        assertEquals("film.mp4", androidFileName("film.mov"))
        assertEquals("FILM.mp4", androidFileName("FILM.MOV"))
        assertEquals("picture.jpg", androidFileName("picture.jpg"))
        assertEquals("mov", androidFileName("mov"))
    }
}
