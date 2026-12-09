package com.localcamera.app

/**
 * Compatibility-only parser exercised by AndroidErrorLogMonitorTest.
 *
 * Live Logcat observation is exclusively performed by the host-side bounded monitor. This type
 * intentionally has no UiAutomation/ADB reader and retains no log text or device PID.
 */
internal object AndroidErrorLogMonitor {
    private const val MARKER_TAG = "LCLogMonitor"
    private const val PRIORITIES = "VDIWEF"
    private val briefPattern = Regex("^([VDIWEF])/([^()\\s]+)\\(\\s*(\\d+)\\): (.*)$")
    private val recordPrefix = Regex("^[VDIWEF]/")

    internal fun parseBriefRecord(line: String, expectedMarker: String? = null): BriefRecord? {
        val match = briefPattern.matchEntire(line) ?: return null
        val pid = match.groupValues[3].toIntOrNull() ?: return null
        val priority = match.groupValues[1].singleOrNull() ?: return null
        if (priority !in PRIORITIES) return null
        val markerCandidate = expectedMarker != null &&
            match.groupValues[2] == MARKER_TAG &&
            match.groupValues[4] == expectedMarker
        return BriefRecord(priority, pid, markerCandidate)
    }

    internal fun looksLikeBriefRecord(line: String): Boolean =
        recordPrefix.containsMatchIn(line)

    internal data class BriefRecord(val priority: Char, val pid: Int, val markerCandidate: Boolean)
}
