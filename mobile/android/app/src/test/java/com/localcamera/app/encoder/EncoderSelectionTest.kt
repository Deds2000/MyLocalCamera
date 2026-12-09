package com.localcamera.app.encoder

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [pickEncoder]/[H264Profile.pickProfile] (cartão F2-T08): regra de escolha
 * pura do encoder — sem nome fixo, melhor perfil (High > Main > Baseline),
 * empate → ordem do `MediaCodecList`.
 */
class EncoderSelectionTest {

    @Test
    fun `opcoes opcionais do codec respeitam a API minima`() {
        assertFalse(supportsPrependHeaderToSyncFrames(28))
        assertTrue(supportsPrependHeaderToSyncFrames(29))
        assertFalse(supportsMaxBFrames(28))
        assertTrue(supportsMaxBFrames(29))
        assertFalse(supportsLowLatency(29))
        assertTrue(supportsLowLatency(30))
    }

    private fun c(name: String, profiles: List<Int>, canEncode: Boolean = true, surface: Boolean = true) =
        EncoderCandidate(name, canEncode, profiles, surface)

    // ------------------------- H264Profile -------------------------

    @Test
    fun `constrained high atende o pedido de high`() {
        assertEquals(H264Profile.HIGH, H264Profile.pickProfile(listOf(H264Profile.CONSTRAINED_HIGH)))
    }

    @Test
    fun `high vence mesmo se baseline aparece primeiro na lista`() {
        assertEquals(
            H264Profile.HIGH,
            H264Profile.pickProfile(listOf(H264Profile.BASELINE, H264Profile.HIGH)),
        )
    }

    @Test
    fun `sem high cai para main e depois baseline`() {
        assertEquals(
            H264Profile.MAIN,
            H264Profile.pickProfile(listOf(H264Profile.BASELINE, H264Profile.MAIN)),
        )
        assertEquals(
            H264Profile.BASELINE,
            H264Profile.pickProfile(listOf(H264Profile.BASELINE)),
        )
    }

    @Test
    fun `lista sem nenhum perfil preferido devolve null`() {
        assertNull(H264Profile.pickProfile(emptyList()))
        assertNull(H264Profile.pickProfile(listOf(9)))
    }

    @Test
    fun `nome dos perfis para STREAM_CONFIG`() {
        assertEquals("high", H264Profile.name(H264Profile.HIGH))
        assertEquals("main", H264Profile.name(H264Profile.MAIN))
        assertEquals("baseline", H264Profile.name(H264Profile.BASELINE))
        assertEquals("constrained_high", H264Profile.name(H264Profile.CONSTRAINED_HIGH))
        assertEquals("p131072", H264Profile.name(131072))
    }

    // ------------------------- pickEncoder -------------------------

    @Test
    fun `o melhor perfil vence mesmo aparecendo depois na lista`() {
        val pick = pickEncoder(
            listOf(
                c("a", listOf(H264Profile.BASELINE)),
                c("b", listOf(H264Profile.HIGH)),
            ),
        )
        assertEquals("b", pick?.name)
    }

    @Test
    fun `empate de perfil ganha quem aparece antes no MediaCodecList`() {
        val pick = pickEncoder(
            listOf(
                c("a", listOf(H264Profile.HIGH)),
                c("b", listOf(H264Profile.CONSTRAINED_HIGH)),
            ),
        )
        assertEquals("a", pick?.name)
    }

    @Test
    fun `candidato incapaz de codificar fica de fora`() {
        val pick = pickEncoder(
            listOf(
                c("a", listOf(H264Profile.HIGH), canEncode = false),
                c("b", listOf(H264Profile.MAIN)),
            ),
        )
        assertEquals("b", pick?.name)
    }

    @Test
    fun `candidato sem perfil utilizavel fica de fora`() {
        assertNull(pickEncoder(listOf(c("a", listOf(9)))))
    }

    @Test
    fun `candidato sem input surface fica de fora`() {
        val pick = pickEncoder(
            listOf(
                c("a", listOf(H264Profile.HIGH), surface = false),
                c("b", listOf(H264Profile.MAIN)),
            ),
        )
        assertEquals("b", pick?.name)
    }

    @Test
    fun `rankEncoders ordena por perfil e preserva a ordem no empate`() {
        val ranked = rankEncoders(
            listOf(
                c("baseline", listOf(H264Profile.BASELINE)),
                c("high1", listOf(H264Profile.HIGH)),
                c("high2", listOf(H264Profile.CONSTRAINED_HIGH)),
                c("main", listOf(H264Profile.MAIN)),
                c("noSurface", listOf(H264Profile.HIGH), surface = false),
            ),
        )
        assertEquals(
            listOf("high1", "high2", "main", "baseline"),
            ranked.map { it.name },
        )
    }

    @Test
    fun `lista vazia devolve null`() {
        assertNull(pickEncoder(emptyList()))
    }
}
