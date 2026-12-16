package com.localcamera.app.net

import com.localcamera.app.protocol.AppInfo
import com.localcamera.app.protocol.Auth
import com.localcamera.app.protocol.Caps
import com.localcamera.app.protocol.DeviceInfo
import com.localcamera.app.protocol.Frame
import com.localcamera.app.protocol.FrameReader
import com.localcamera.app.protocol.FrameWriter
import com.localcamera.app.protocol.Hello
import com.localcamera.app.protocol.MessageType
import com.localcamera.app.protocol.ProtocolVersion
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.Socket
import java.util.Collections

/** Entrega dos frames do PC durante a sessão ativa (latência de `SET`). */
class SessionPhaseTest {
    /** Relógio parado: o prazo do PING nunca chega, só dados podem acordar o laço. */
    private val frozenClock = object : Clock {
        override fun nowMs(): Long = 0
        override suspend fun delay(ms: Long) = awaitCancellation()
    }

    private val events = Collections.synchronizedList(mutableListOf<ConnectionEvent>())
    private val data = Channel<ByteArray>(Channel.UNLIMITED)
    private val hello = Hello(
        protocol = ProtocolVersion(1, 1),
        app = AppInfo("test", "android"),
        device = DeviceInfo("d", "n", "m", 30),
        auth = Auth.Pair("t"),
        caps = Caps(),
    )

    private val welcome = FrameWriter.write(
        Frame(
            MessageType.WELCOME.code, 0, 0, 0,
            """{"accepted":true,"protocol":{"major":1,"minor":1},"sessionId":"s1","audioTicket":"a","pc":{"id":"pc-1","name":"PC","appVersion":"1"}}"""
                .toByteArray(Charsets.UTF_8),
        ),
    )
    private val set = FrameWriter.write(
        Frame(MessageType.SET.code, 0, 0, 0, """{"key":"camera.active","value":"front"}""".toByteArray()),
    )

    private fun withSession(block: suspend () -> Unit) = runBlocking {
        val phase = SessionPhase(frozenClock, "pc-1", null, { events.add(it) }, { })
        val job = launch(Dispatchers.Default) {
            phase.run(Socket(), { true }, hello, FrameReader(), data)
        }
        try {
            block()
        } finally {
            job.cancelAndJoin()
        }
    }

    private suspend fun arrives(pred: (ConnectionEvent) -> Boolean): Boolean =
        withTimeoutOrNull(3_000) {
            while (synchronized(events) { events.none(pred) }) delay(5)
            true
        } ?: false

    @Test
    fun setIsDeliveredWithoutWaitingForTheNextPing() = withSession {
        data.send(welcome)
        assertTrue("WELCOME", arrives { it is ConnectionEvent.Welcome })
        delay(300) // o laço da sessão já está esperando
        data.send(set)
        assertTrue("o SET ficou preso até o próximo PING", arrives { it is ConnectionEvent.Set })
    }

    @Test
    fun frameSplitAcrossReadsDoesNotBreakTheSession() = withSession {
        data.send(welcome)
        data.send(set.copyOfRange(0, 7))
        assertTrue("WELCOME", arrives { it is ConnectionEvent.Welcome })
        delay(300)
        data.send(set.copyOfRange(7, set.size))
        assertTrue("o SET partido em duas leituras não chegou", arrives { it is ConnectionEvent.Set })
    }
}
