package com.localcamera.app.service

import com.localcamera.app.state.CaptureChange

/** Algo que pode cancelar uma tarefa agendada (o `Job` da sessão no app). */
fun interface Cancellable {
    fun cancel()
}

/**
 * Reconfiguração de captura com debounce (F6-T02, D5): o reducer aceita a
 * mudança na hora (`rev`+1 + `STATE`); a câmera/encoder são reconfigurados
 * depois, com [debounceMs] colapsando a rajada para o **último** pedido (cada
 * request novo reinicia o timer). Em falha ([apply] = `false`) avisa
 * [onFailed] e tenta restaurar a config [previous] — o "anterior" da
 * **primeira** request da rajada; o resultado do rollback é ignorado (se ele
 * falhar também, não há mais o que fazer). Puro (JVM): agendador/apply/
 * callbacks injetáveis — a ligação de produção (thread main via `scope`) é
 * do `StreamSession`.
 */
class CaptureReconfigurator(
    private val schedule: (delayMs: Long, block: () -> Unit) -> Cancellable,
    private val apply: (CaptureChange) -> Boolean,
    private val onApplied: (CaptureChange) -> Unit,
    private val onFailed: (failed: CaptureChange, previous: CaptureChange) -> Unit,
    private val debounceMs: Long = 300,
) {
    private val lock = Any()
    private var pending: CaptureChange? = null
    private var previous: CaptureChange? = null
    private var task: Cancellable? = null

    /**
     * Novo pedido: substitui a mudança pendente da rajada e reinicia o timer.
     * [current] é a config de hardware "antes" — guardada só na **primeira**
     * request da rajada (as seguintes substituem a mudança, não o "anterior"
     * do rollback).
     */
    fun request(change: CaptureChange, current: CaptureChange) {
        synchronized(lock) {
            if (task == null) previous = current
            pending = change
            task?.cancel()
            task = schedule(debounceMs) { fire() }
        }
    }

    /** Fim da sessão: cancela o timer pendente e a rajada. */
    fun cancel() {
        synchronized(lock) {
            task?.cancel()
            task = null
            pending = null
        }
    }

    private fun fire() {
        val change = synchronized(lock) {
            val c = pending ?: return
            pending = null
            task = null
            c
        }
        // Gancho P6 (source set debug): falha simulada quando armado — ver
        // [failNextApply]. No release nada arma a flag (inerte).
        val ok = if (failNextApply) {
            failNextApply = false
            false
        } else {
            apply(change)
        }
        if (ok) {
            onApplied(change)
            return
        }
        val prev = synchronized(lock) { previous } ?: return
        onFailed(change, prev)
        apply(prev) // rollback (resultado ignorado: falhou de novo, acabou)
    }

    companion object {
        /**
         * Gancho de debug P6 (F6-T02/FT-6.02 — simulação aceita, decisão do
         * usuário 2026-12-11): definido pelo receiver do source set `debug`
         * (`ReconfigFaultHook`, via `adb shell am broadcast -a
         * com.localcamera.app.debug.FAIL_NEXT_RECONFIG`); **nunca existe no
         * release** (o source set `debug` não entra na variante release).
         * Quando `true`, a próxima reconfiguração simula `apply=false` →
         * rollback com `rejected: [{key, failed}]`.
         */
        @Volatile
        var failNextApply: Boolean = false
    }
}