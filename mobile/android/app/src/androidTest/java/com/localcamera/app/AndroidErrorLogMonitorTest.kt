package com.localcamera.app

import androidx.test.ext.junit.runners.AndroidJUnit4
import android.util.Log
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class AndroidErrorLogMonitorTest {
    @Test
    fun parserCountsTargetErrorsAndFatalsAndRejectsAmbiguousRecords() {
        val records = listOf(
            "E/Camera( 123): transient text",
            "F/Camera( 123): fatal text",
            "W/Camera( 123): warning",
            "E/Camera( 456): other process",
            "I/Camera( 123): informational",
        )
        val parsed = records.map { AndroidErrorLogMonitor.parseBriefRecord(it) }
        val targetErrors = parsed.count { it?.pid == 123 && it.priority in "EF" }

        assertEquals(2, targetErrors)
        assertTrue(AndroidErrorLogMonitor.parseBriefRecord("E/Camera: no pid") == null)
        assertTrue(AndroidErrorLogMonitor.parseBriefRecord("E/Camera( ?): ambiguous") == null)
        assertTrue(AndroidErrorLogMonitor.looksLikeBriefRecord("E/Camera( ?): ambiguous"))
        assertTrue(AndroidErrorLogMonitor.looksLikeBriefRecord("E/"))
        assertTrue(AndroidErrorLogMonitor.looksLikeBriefRecord("E/Camera: no pid"))
        assertFalse(AndroidErrorLogMonitor.looksLikeBriefRecord("--------- beginning of system"))
        assertFalse(AndroidErrorLogMonitor.looksLikeBriefRecord("    at android.SomeClass.call()"))
        val marker = AndroidErrorLogMonitor.parseBriefRecord(
            "I/LCLogMonitor( 123): marker-42",
            expectedMarker = "marker-42",
        )
        assertEquals(AndroidErrorLogMonitor.BriefRecord('I', 123, true), marker)
        assertEquals(
            AndroidErrorLogMonitor.BriefRecord('E', 123, false),
            AndroidErrorLogMonitor.parseBriefRecord("E/Camera( 123): message"),
        )
        assertEquals(
            AndroidErrorLogMonitor.BriefRecord('F', 123, false),
            AndroidErrorLogMonitor.parseBriefRecord("F/Camera( 123): fatal message"),
        )
    }

    @Test
    fun emitsUniqueNonSecretBoundaryMarkerForHostSmoke() {
        val marker = java.util.UUID.randomUUID().toString()
        Log.i("DeepLinkDispatchTest", "LT302_MARKER:$marker")
        assertTrue(marker.matches(Regex("[0-9a-f-]{36}")))
    }
}
