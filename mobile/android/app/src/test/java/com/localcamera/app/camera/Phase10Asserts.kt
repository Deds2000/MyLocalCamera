package com.localcamera.app.camera

import org.junit.Assert

/** Atalhos de assert (JUnit4) usados pelos testes da Fase 10. */
internal fun assertEquals(expected: Any?, actual: Any?, msg: String? = null) = Assert.assertEquals(msg, expected, actual)
internal fun assertEquals(expected: Double, actual: Double, delta: Double, msg: String? = null) = Assert.assertEquals(msg, expected, actual, delta)
internal fun assertTrue(v: Boolean, msg: String? = null) = Assert.assertTrue(msg, v)
internal fun assertFalse(v: Boolean, msg: String? = null) = Assert.assertFalse(msg, v)
internal fun assertNull(v: Any?, msg: String? = null) = Assert.assertNull(msg, v)
internal fun <T : Any> assertNotNull(v: T?, msg: String? = null): T {
    Assert.assertNotNull(msg, v)
    return v!!
}
