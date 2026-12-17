package com.localcamera.app.store

import com.localcamera.app.state.ControlsMemory
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** UT-10.05f (F10-T03): persistência de zoom/EV por câmera em `stream-prefs.json`. */
class StreamPrefsControlsTest {
    @get:Rule val folder = TemporaryFolder()
    private fun file(content: String? = null) =
        File(folder.root, "stream-prefs.json").also { f -> content?.let(f::writeText) }

    @Test fun roundTripRestoresValues() {
        val prefs = StreamPrefs(controls = mapOf("back" to ControlsMemory(2.5, 0.7), "front" to ControlsMemory(1.2, -1.0)))
        val store = StreamPrefsStore(file())
        store.save(prefs)
        assertEquals(prefs, store.load())
        assertEquals(2.5, store.load()!!.controls.getValue("back").zoom, 0.0)
    }

    @Test fun oldFileWithoutControlsGetsDefaults() {
        val p = StreamPrefsStore(file("""{"schemaVersion":1,"cameraActive":"front","fps":60}""")).load()!!
        assertEquals(ControlsMemory(1.0, 0.0), p.controls.getValue("back"))
        assertEquals(ControlsMemory(1.0, 0.0), p.controls.getValue("front"))
        assertEquals("front", p.cameraActive)
    }

    @Test fun partialControlsFillMissingWithDefaults() {
        val p = StreamPrefsStore(file("""{"controls":{"back":{"zoom":2.0}}}""")).load()!!
        assertEquals(ControlsMemory(2.0, 0.0), p.controls.getValue("back"))
        assertEquals(ControlsMemory(), p.controls.getValue("front"))
    }

    @Test fun savedFileKeepsVersionAndHasNoAeLockOrFocus() {
        StreamPrefsStore(file()).save(StreamPrefs())
        val text = file().readText()
        assertEquals(true, text.contains("\"schemaVersion\":1"))
        assertEquals(false, text.contains("aeLock") || text.contains("focus"))
    }
}
