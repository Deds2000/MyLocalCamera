package com.localcamera.app.service

import com.localcamera.app.state.CaptureChange
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * UT-6.08 (F6-T02): `CaptureReconfigurator` com agendador virtual — rajada
 * de 10 pedidos em 100 ms colapsa em **um** `apply` com o último valor,
 * 300 ms após o último pedido; falha (`apply=false`) dispara
 * `onFailed(failed, previous)` + rollback `apply(previous)`. Puro JVM.
 */
class CaptureReconfiguratorTest {

    /**
     * Agendador virtual: [schedule] cria tarefa com prazo `now+delay`;
     * [advance] move o relógio e dispara as tarefas vencidas (em ordem de
     * prazo). O `Cancellable` remove a tarefa (rajada colapsa para uma).
     */
    private class VirtualScheduler {
        private data class Task(val dueMs: Long, val block: () -> Unit)

        private val tasks = ArrayList<Task>()
        var now = 0L
            private set

        fun schedule(delayMs: Long, block: () -> Unit): Cancellable {
            val task = Task(now + delayMs, block)
            tasks += task
            return Cancellable { tasks.removeAll { it === task } }
        }

        fun advance(ms: Long) {
            val target = now + ms
            while (true) {
                val next = tasks.minByOrNull { it.dueMs } ?: break
                if (next.dueMs > target) break
                now = next.dueMs
                tasks.remove(next)
                next.block()
            }
            now = target
        }
    }

    @Test
    fun ut608_burstCollapsesToOne() {
        val sched = VirtualScheduler()
        val applied = mutableListOf<CaptureChange>()
        val notified = mutableListOf<CaptureChange>()
        val failures = mutableListOf<Pair<CaptureChange, CaptureChange>>()
        val r = CaptureReconfigurator(
            schedule = { ms, block -> sched.schedule(ms, block) },
            apply = { applied += it; true },
            onApplied = { notified += it },
            onFailed = { f, p -> failures += (f to p) },
        )
        // 10 pedidos em 100 ms (um a cada 10 ms do relógio virtual):
        val last = CaptureChange("front", 1280, 720, 30)
        repeat(10) { i ->
            sched.advance(10)
            r.request(
                if (i == 9) last else CaptureChange("back", 1920 - i, 1080, 30),
                CaptureChange("back", 1920, 1080, 30),
            )
        }
        assertEquals("nada aplicado durante o debounce", emptyList<CaptureChange>(), applied)
        sched.advance(300) // > 300 ms após o último pedido
        assertEquals(listOf(last), applied) // um único apply, com o último valor
        assertEquals(listOf(last), notified)
        assertEquals(emptyList<Pair<CaptureChange, CaptureChange>>(), failures)
    }

    @Test
    fun ut608_failureReverts() {
        val sched = VirtualScheduler()
        val calls = mutableListOf<CaptureChange>()
        val failures = mutableListOf<Pair<CaptureChange, CaptureChange>>()
        var failOnce = true
        val r = CaptureReconfigurator(
            schedule = { ms, block -> sched.schedule(ms, block) },
            apply = { c ->
                calls += c
                if (failOnce) {
                    failOnce = false
                    false
                } else {
                    true
                }
            },
            onApplied = { },
            onFailed = { f, p -> failures += (f to p) },
        )
        val previous = CaptureChange("back", 1920, 1080, 30)
        val failed = CaptureChange("front", 1280, 720, 30)
        r.request(failed, previous)
        sched.advance(300)
        // tentativa + rollback (apply(previous)); onFailed com o par certo:
        assertEquals(listOf(failed, previous), calls)
        assertEquals(listOf(failed to previous), failures)
        // rajada seguinte aplica sem nova falha (e sem novo onFailed):
        val next = CaptureChange("back", 640, 480, 30)
        r.request(next, previous)
        sched.advance(300)
        assertEquals(listOf(failed, previous, next), calls)
        assertEquals(1, failures.size)
    }

    /**
     * F6-T02 (passo 3): mesmo com falha parcial — `apply` devolve `false` na
     * primeira chamada e `true` na segunda — o rollback chama `apply` com a
     * configuração **anterior**: a lista de chamadas é exatamente
     * `[novo, anterior]`.
     */
    @Test
    fun ut608_rollbackCallsApplyWithPreviousEvenAfterPartialFailure() {
        val sched = VirtualScheduler()
        val calls = mutableListOf<CaptureChange>()
        val r = CaptureReconfigurator(
            schedule = { ms, block -> sched.schedule(ms, block) },
            apply = { c ->
                calls += c
                calls.size != 1 // false na 1ª chamada, true nas seguintes
            },
            onApplied = { },
            onFailed = { _, _ -> },
        )
        val previous = CaptureChange("back", 1920, 1080, 30)
        val next = CaptureChange("front", 1280, 720, 30)
        r.request(next, previous)
        sched.advance(300)
        assertEquals(listOf(next, previous), calls)
    }
}