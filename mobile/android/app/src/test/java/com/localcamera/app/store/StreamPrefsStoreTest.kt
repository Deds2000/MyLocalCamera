package com.localcamera.app.store

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** UT-6.13 (celular). */
class StreamPrefsStoreTest {
    @get:Rule val folder = TemporaryFolder()

    private fun file(content: String? = null): File =
        File(folder.root, "stream-prefs.json").also { f -> content?.let(f::writeText) }

    @Test fun absentIsNull() {
        assertNull(StreamPrefsStore(file()).load())
    }

    @Test fun roundTrip() {
        val prefs = StreamPrefs("front", 1280, 720, 60, 6000, false)
        val store = StreamPrefsStore(file())
        store.save(prefs)
        assertEquals(prefs, store.load())
    }

    @Test fun missingFieldsUseDefaults() {
        assertEquals(StreamPrefs(fps = 60), StreamPrefsStore(file("""{"fps":60}""")).load())
    }

    @Test fun futureVersionIsNeitherReadNorOverwritten() {
        val original = """{"schemaVersion":99}"""
        val store = StreamPrefsStore(file(original))
        assertNull(store.load())
        store.save(StreamPrefs())
        assertEquals(original, file().readText())
    }

    @Test fun corruptIsNull() {
        assertNull(StreamPrefsStore(file("{{{")).load())
    }

    @Test fun bitrateIsClamped() {
        assertEquals(20_000, StreamPrefsStore(file("""{"bitrateKbps":999999}""")).load()?.bitrateKbps)
    }
}
