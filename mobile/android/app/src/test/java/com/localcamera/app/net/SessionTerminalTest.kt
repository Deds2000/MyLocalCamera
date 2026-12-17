package com.localcamera.app.net

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Só a etapa Failed encerra a sessão; reconexão normal mantém a câmera aquecida. */
class SessionTerminalTest {

    @Test
    fun failedStageIsTerminal() {
        assertTrue(isSessionTerminal(ConnectionEvent.Reconnect(ReconnectStage.Failed)))
    }

    @Test
    fun otherStagesAndEventsKeepSessionAlive() {
        assertFalse(isSessionTerminal(ConnectionEvent.Reconnect(ReconnectStage.Discovery)))
        assertFalse(isSessionTerminal(ConnectionEvent.Reconnect(ReconnectStage.LastAddresses)))
        assertFalse(isSessionTerminal(ConnectionEvent.Lost))
        assertFalse(isSessionTerminal(ConnectionEvent.KeyframeRequested))
    }
}
