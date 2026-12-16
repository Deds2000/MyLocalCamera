package com.localcamera.app.net

import com.localcamera.app.audio.AudioBlock
import com.localcamera.app.audio.AudioCapture
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** F8-T03: descarte dos blocos mais antigos acima de ~200 ms e relógio do `ptsUs` (JVM puro). */
class AudioQueueTest {

    private fun block(i: Int) = AudioBlock(i * 10_000L, ByteArray(AudioCapture.BLOCK_BYTES))

    @Test
    fun overLimit_dropsOldestAndNeverBlocks() {
        val q = AudioQueue()
        assertEquals(20, q.maxBlocks) // 20 × 10 ms = 200 ms
        for (i in 0 until 25) q.offer(block(i))
        assertEquals(20, q.size)
        assertEquals(5L, q.dropped)
        assertEquals(50_000L, q.poll(0)!!.ptsUs) // 0..4 caíram; o mais antigo é o 5
    }

    @Test
    fun underLimit_keepsOrderAndEmptyPollReturnsNull() {
        val q = AudioQueue()
        for (i in 0 until 3) q.offer(block(i))
        assertEquals(0L, q.dropped)
        assertEquals(0L, q.poll(0)!!.ptsUs)
        assertEquals(10_000L, q.poll(0)!!.ptsUs)
        q.clear()
        assertNull(q.poll(0))
    }

    @Test
    fun blockPts_usesAnchorWhenKnown_elseNowMinusBlock() {
        // Âncora: quadro 0 em t=1 s; quadro 4800 (100 ms) → 1,1 s = 1_100_000 µs.
        assertEquals(1_100_000L, AudioCapture.blockPtsUs(1_000_000_000L, 4800, 9_999_999_999L))
        // Sem âncora: agora (2 s) − 10 ms = 1_990_000 µs.
        assertEquals(1_990_000L, AudioCapture.blockPtsUs(null, 0, 2_000_000_000L))
    }
}
