package com.localcamera.app.protocol

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.fail
import org.junit.Test

/** Codec Kotlin do protocolo 1.2 (F10-T03): caps.controls e STATE.controls, ida e volta. */
class ControlsCodecTest {
    private val stateTap = """{"rev":10,"camera":{"mode":"single","active":"back"},"video":{"width":1920,"height":1080,"fps":30,"bitrateKbps":8000,"bitrateAuto":true},"presentation":{"mirror":{"back":false,"front":false},"rotation":{"back":0,"front":0}},"audio":{"enabled":true,"gain":1.0},"controls":{"zoom":1.5,"lens":"main","ev":-1.0,"aeLock":true,"focus":{"mode":"tap","x":0.25,"y":0.75}}}"""

    @Test fun stateControlsRoundTrip() {
        val s = decodeState(stateTap.toByteArray())
        assertEquals(ControlsState(1.5, "main", -1.0, true, FocusState("tap", 0.25, 0.75)), s.controls)
        assertEquals(s, decodeState(encodeState(s)))
    }

    @Test fun state11WithoutControlsHasNull() {
        val s = decodeState(stateTap.replace(Regex(""","controls":\{.*\}\}$"""), "}").toByteArray())
        assertNull(s.controls)
    }

    @Test fun stateControlsWrongTypeIsBadJson() {
        try {
            decodeState(stateTap.replace("\"zoom\":1.5", "\"zoom\":\"1.5\"").toByteArray())
            fail()
        } catch (e: CodecError.BadJson) {
        }
    }

    @Test fun helloCapsControlsRoundTrip() {
        val controls = CameraControlsCaps(
            zoom = ZoomCaps(0.5, 3.0, 0.05, listOf(ZoomLensCap("ultrawide", 0.5), ZoomLensCap("main", 1.0))),
            ev = EvCaps(-2.0, 2.0, 0.1), aeLock = true,
            focus = FocusCaps(tap = true, lock = true, noFocusLenses = listOf("ultrawide")),
        )
        val hello = Hello(
            ProtocolVersion(1, 2), AppInfo("1.0.1", "android"), DeviceInfo("id", "n", "m", 33), Auth.Pair("t"),
            Caps(cameras = listOf(CameraCaps("0", "back", emptyList(), controls), CameraCaps("1", "front", emptyList()))),
        )
        val back = decodeHello(encodeHello(hello))
        assertEquals(hello, back)
        assertNull(back.caps.cameras[1].controls)
    }
}
