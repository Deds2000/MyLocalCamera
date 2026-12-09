package com.localcamera.app

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.os.Process
import android.os.SystemClock
import android.util.Base64
import android.util.Log
import android.view.InputDevice
import android.view.MotionEvent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.rule.GrantPermissionRule
import com.getcapacitor.BridgeActivity
import com.localcamera.app.service.AppForeground
import com.localcamera.app.service.StreamingService
import com.localcamera.app.store.PairingStore
import org.json.JSONArray
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.charset.StandardCharsets
import java.security.SecureRandom
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Without `pairingBroker`, verifies ACTION_VIEW/appUrlOpen using a dummy URI.
 * With that non-secret host:port argument, fetches the valid URI in memory,
 * delivers ACTION_VIEW directly through BridgeActivity.onNewIntent (avoiding
 * Android's intent logger), pairs with the LAN harness, and scans logcat.
 */
@RunWith(AndroidJUnit4::class)
class DeepLinkDispatchTest {
    @get:Rule
    val grantCameraPermission = GrantPermissionRule.grant(Manifest.permission.CAMERA)

    @Test
    fun traceNonSdkDuringPairing() {
        check(android.os.Build.VERSION.SDK_INT >= 28) { "Non-SDK diagnostics require Android 9" }
        val previous = android.os.StrictMode.getVmPolicy()
        val handler = android.os.Handler(android.os.Looper.getMainLooper())
        val reported = AtomicBoolean()
        android.os.StrictMode.setVmPolicy(
            android.os.StrictMode.VmPolicy.Builder(previous)
                .detectNonSdkApiUsage()
                .penaltyListener({ handler.post(it) }) { violation ->
                    if (violation !is android.os.strictmode.NonSdkApiUsedViolation ||
                        violation.message?.contains("Landroid/view/MotionEvent;->getHistoricalEventTimeNano(I)J") != true ||
                        !reported.compareAndSet(false, true)
                    ) return@penaltyListener
                    val callers = violation.stackTrace.asSequence()
                        .filterNot { it.className == "android.os.StrictMode" || it.className == "dalvik.system.VMRuntime" }
                        .take(12)
                        .map { "${it.className}#${it.methodName}" }
                        .filter { it.length <= 160 && it.matches(Regex("[A-Za-z0-9_.\\$]+#[A-Za-z0-9_\\$<>]+")) }
                        .toList()
                    InstrumentationRegistry.getInstrumentation().sendStatus(
                        2, android.os.Bundle().apply { putString("lcNonSdkCaller", callers.joinToString(",")) },
                    )
                }.build(),
        )
        try {
            actionView_deliversAndRedactsPairingData()
        } finally {
            android.os.StrictMode.setVmPolicy(previous)
        }
    }

    @Test
    fun actionView_deliversAndRedactsPairingData() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val args = InstrumentationRegistry.getArguments()
        val broker = args.getString(ARG_PAIRING_BROKER)
        val keepPairing = args.getString(ARG_KEEP_PAIRING) == "true"
        val holdStreamingMs = args.getString(ARG_HOLD_STREAMING_MS)?.toLongOrNull() ?: 0L
        val expectOneTimeApproval = args.getString(ARG_EXPECT_ONE_TIME_APPROVAL) == "true"
        val exerciseControls = args.getString("exerciseControls") == "true"
        val controlOnly = args.getString("controlOnly")
        assertTrue("invalid isolated control", controlOnly == null || (exerciseControls && controlOnly in setOf("rotate", "mirror")))
        val expectNotApproved = args.getString(ARG_EXPECT_NOT_APPROVED) == "true"
        val observeErrorBack = args.getString(ARG_OBSERVE_ERROR_BACK) == "true"
        val observeStopDialog = args.getString(ARG_OBSERVE_STOP_DIALOG) == "true"
        val waitForErrorBackMs = args.getString(ARG_WAIT_FOR_ERROR_BACK_MS)?.toLongOrNull() ?: 0L
        val waitForStopBackMs = args.getString(ARG_WAIT_FOR_STOP_BACK_MS)?.toLongOrNull() ?: 0L
        assertTrue("invalid requested stream hold interval", holdStreamingMs in 0..MAX_STREAM_HOLD_MS)
        assertTrue(
            "one-time approval requires the real broker and a streaming window",
            !expectOneTimeApproval ||
                (broker != null && holdStreamingMs > 0 && !keepPairing &&
                    !expectNotApproved && !observeErrorBack && !observeStopDialog),
        )
        assertTrue("invalid Error Back observation window", waitForErrorBackMs in 0..MAX_ERROR_BACK_WAIT_MS)
        assertTrue("invalid streaming Back observation window", waitForStopBackMs in 0..MAX_ERROR_BACK_WAIT_MS)
        assertTrue("Error Back observation requires an external Back window", !observeErrorBack || waitForErrorBackMs > 0)
        assertTrue("streaming Back observation requires an external Back window", !observeStopDialog || waitForStopBackMs > 0)
        assertTrue(
            "Error observation requires the real LAN broker",
            !(expectNotApproved || observeErrorBack || observeStopDialog) || broker != null,
        )
        val activity = instrumentation.startActivitySync(
            Intent(Intent.ACTION_MAIN)
                .setClassName(context.packageName, MainActivity::class.java.name)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as MainActivity
        val appPluginReady = awaitJavascript(activity) {
            "typeof window.Capacitor?.Plugins?.App?.addListener === 'function' && " +
                "typeof window.Capacitor?.Plugins?.LocalCamera?.addListener === 'function'"
        }
        assertTrue("Capacitor App listener was unavailable in the loaded WebView", appPluginReady == "true")
        assertTrue(
            "permissions screen could not advance to Home before the deep-link flow",
            advancePastPermissionsIfNeeded(activity),
        )

        val isRealPairing = broker != null
        val probe = if (isRealPairing) null else ByteArray(PROBE_BYTES).also(SecureRandom()::nextBytes).toHex()
        val uriText = broker?.let(::fetchPairingUri) ?: Uri.Builder()
            .scheme("localcamera")
            .authority("connect")
            .appendQueryParameter("probe", probe!!)
            .build()
            .toString()
        val uri = Uri.parse(uriText)
        val token = uri.getQueryParameter("token")
        val pcId = uri.getQueryParameter("pc")
        if (isRealPairing) {
            assertTrue("broker did not provide a valid pairing URI", uri.scheme == "localcamera" && token != null && pcId != null)
        }
        val installListener = """
            (() => {
              window.__lcDeepLinkProbeDelivered = false;
              window.__lcDeepLinkProbeReady = false;
              window.__lcConnectionState = '';
              window.__lcHandshakeStep = 0;
              window.__lcConnectionContinuityArmed = false;
              window.__lcConnectionContinuityFailed = false;
              window.__lcErrorCode = '';
              window.__lcBackButtonProbeDelivered = false;
              const app = window.Capacitor.Plugins.App;
              const local = window.Capacitor.Plugins.LocalCamera;
              const appRegistration = app.addListener('appUrlOpen', event => {
                window.__lcDeepLinkProbeDelivered = typeof event?.url === 'string' &&
                  event.url.startsWith('localcamera://connect');
              });
              const backRegistration = app.addListener('backButton', () => {
                window.__lcBackButtonProbeDelivered = true;
              });
              const connectionRegistration = local.addListener('connectionChanged', event => {
                window.__lcConnectionState = event?.state || '';
                const step = ['connecting', 'pending', 'streaming'].indexOf(window.__lcConnectionState) + 1;
                window.__lcHandshakeStep = Math.max(window.__lcHandshakeStep, step);
                if (window.__lcConnectionContinuityArmed &&
                    window.__lcConnectionState !== 'streaming') {
                  window.__lcConnectionContinuityFailed = true;
                }
              });
              const errorRegistration = local.addListener('error', event => {
                window.__lcErrorCode = event?.code || '';
              });
              Promise.all([appRegistration, backRegistration, connectionRegistration, errorRegistration]).then(handles => {
                window.__lcDeepLinkProbeHandles = handles;
                window.__lcDeepLinkProbeReady = true;
              });
              return true;
            })()
        """.trimIndent()
        val listenerInstalled = evaluateJavascript(activity, installListener)
        var deviceKey: ByteArray? = null
        var foregroundMarked = false
        var testFailure: Throwable? = null
        try {
            // As in ServiceSmokeTest, hold the same visibility guard open for
            // the instrumented app window while the valid link starts streaming.
            AppForeground.onActivityResumed()
            foregroundMarked = true
            assertTrue("temporary appUrlOpen observer was not installed", listenerInstalled == "true")
            assertTrue(
                "temporary appUrlOpen observer did not become ready",
                awaitJavascript(activity) { "window.__lcDeepLinkProbeReady === true" } == "true",
            )
            if (observeStopDialog) {
                assertTrue(
                    "could not disable background streaming through the visible Settings control",
                    disableBackgroundStreamingThroughUi(activity),
                )
            }
            Thread.sleep(LISTENER_SETTLE_MS)

            if (isRealPairing && !expectNotApproved && !observeErrorBack && !observeStopDialog) {
                val existingKey = PairingStore(context).deviceKey(pcId!!)
                existingKey?.fill(0)
                assertTrue("pairing state unexpectedly existed before the test", existingKey == null)
            }

            val viewIntent = Intent(Intent.ACTION_VIEW, uri)
                .setClassName(context.packageName, MainActivity::class.java.name)
            if (isRealPairing) dispatchInProcess(activity, viewIntent) else context.startActivity(
                viewIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            )

            val appUrlOpenDelivered = awaitJavascript(activity) {
                "window.__lcDeepLinkProbeDelivered === true"
            }
            if (exerciseControls) {
                Log.i(TAG, if (appUrlOpenDelivered == "true") "CONTROL_DIAG_LINK_DELIVERED" else "CONTROL_DIAG_LINK_MISSING")
            }
            if (isRealPairing && appUrlOpenDelivered == "true") {
                if (expectNotApproved) {
                    val deniedErrorDelivered = awaitJavascript(activity) {
                        "window.__lcErrorCode === 'denied_not_approved'"
                    }
                    val denialDiagnostic = evaluateJavascript(
                        activity,
                        "'state=' + (window.__lcConnectionState || 'none') + ';code=' + (window.__lcErrorCode || 'none')",
                    )?.trim('"')?.takeIf { SAFE_DIAGNOSTIC.matches(it) } ?: "unavailable"
                    assertTrue(
                        "server rejection did not reach the app as denied_not_approved ($denialDiagnostic)",
                        deniedErrorDelivered == "true",
                    )
                    val errorScreenVisible = awaitJavascript(activity) {
                        "Array.from(document.querySelectorAll('main h1')).some(h => " +
                            "['Conexão não aprovada', 'Connection not approved'].includes(h.textContent?.trim() || ''))"
                    }
                    assertTrue("not-approved event did not render the real Error screen", errorScreenVisible == "true")
                    if (waitForErrorBackMs > 0) {
                        Log.i(TAG, "AT212_ERROR_SCREEN_READY")
                        val returnedHome = awaitJavascript(activity, waitForErrorBackMs) {
                            "Array.from(document.querySelectorAll('main h2')).some(h => " +
                                "['Pronto para conectar', 'Ready to connect'].includes(h.textContent?.trim() || ''))"
                        }
                        assertTrue("Back from the real Error screen did not return to Home", returnedHome == "true")
                    }
                    val unexpectedKey = PairingStore(context).deviceKey(pcId!!)
                    unexpectedKey?.fill(0)
                    assertTrue("a denied pairing unexpectedly persisted a device key", unexpectedKey == null)
                } else if (observeErrorBack) {
                    val anyErrorDelivered = awaitJavascript(activity) {
                        "typeof window.__lcErrorCode === 'string' && window.__lcErrorCode.length > 0"
                    }
                    val errorCode = evaluateJavascript(activity, "window.__lcErrorCode || 'none'")
                        ?.trim('"')?.takeIf { SAFE_DIAGNOSTIC.matches(it) } ?: "unavailable"
                    assertTrue("no real app error event arrived for Error Back observation ($errorCode)", anyErrorDelivered == "true")
                    val errorScreenVisible = awaitJavascript(activity) {
                        "(() => { const main = document.querySelector('main'); return !!main?.querySelector('h1') && " +
                            "!!main.querySelector('p') && main.querySelectorAll('button').length >= 2; })()"
                    }
                    assertTrue("real app error event did not render the Error screen ($errorCode)", errorScreenVisible == "true")
                    Log.i(TAG, "AT212_ERROR_SCREEN_READY:$errorCode")
                    val homeHeading =
                        "Array.from(document.querySelectorAll('main h2')).some(h => " +
                            "['Pronto para conectar', 'Ready to connect'].includes(h.textContent?.trim() || ''))"
                    val returnedHome = awaitJavascript(activity, waitForErrorBackMs) {
                        homeHeading
                    }
                    val activityAvailable = !activity.isFinishing && !activity.isDestroyed
                    val backButtonDelivered = if (activityAvailable) {
                        evaluateJavascript(activity, "window.__lcBackButtonProbeDelivered === true")
                    } else {
                        null
                    }
                    Log.i(
                        TAG,
                        "AT212_BACK_RESULT:back=$backButtonDelivered;" +
                            "home=$returnedHome;finishing=${activity.isFinishing};destroyed=${activity.isDestroyed}",
                    )
                    assertTrue(
                        "ADB Back from the real Error screen did not return Home ($errorCode; " +
                            "back=$backButtonDelivered;home=$returnedHome;finishing=${activity.isFinishing})",
                        backButtonDelivered == "true" && returnedHome == "true",
                    )
                    val unexpectedKey = PairingStore(context).deviceKey(pcId!!)
                    unexpectedKey?.fill(0)
                    assertTrue("Error Back test unexpectedly persisted a device key", unexpectedKey == null)
                } else if (observeStopDialog) {
                    val streamingScreenVisible = awaitJavascript(activity) {
                        "window.__lcConnectionState === 'streaming' && " +
                            "Array.from(document.querySelectorAll('main button')).some(button => " +
                            "['Parar', 'Stop'].includes(button.textContent?.trim() || ''))"
                    }
                    val streamDiagnostic = evaluateJavascript(
                        activity,
                        "'state=' + (window.__lcConnectionState || 'none') + ';code=' + (window.__lcErrorCode || 'none')",
                    )?.trim('"')?.takeIf { SAFE_DIAGNOSTIC.matches(it) } ?: "unavailable"
                    assertTrue(
                        "real streaming screen did not appear before Back ($streamDiagnostic)",
                        streamingScreenVisible == "true",
                    )
                    Log.i(TAG, "AT212_STREAM_SCREEN_READY")
                    // The shadcn <Dialog> textContent concatenates the title with the
                    // Cancel/Stop buttons (no line break), so match by "contains title",
                    // not exact first line.
                    val stopDialogVisible = awaitJavascript(activity, waitForStopBackMs) {
                        "Array.from(document.querySelectorAll('[role=dialog]')).some(dialog => " +
                            "{ const tc = (dialog.textContent || '').replace(/\\s+/g, ' '); " +
                            "return ['Parar a transmissão?', 'Stop streaming?'].some(s => tc.includes(s)); })"
                    }
                    val backButtonDelivered = evaluateJavascript(
                        activity,
                        "window.__lcBackButtonProbeDelivered === true",
                    )
                    assertTrue(
                        "Back with background streaming disabled did not show the stop dialog " +
                            "(dialog=$stopDialogVisible;back=$backButtonDelivered)",
                        stopDialogVisible == "true" && backButtonDelivered == "true",
                    )
                } else if (expectOneTimeApproval) {
                    val resolved = awaitJavascript(activity, PAIRING_TIMEOUT_MS) {
                        "['streaming', 'error'].includes(window.__lcConnectionState)"
                    }
                    if (resolved != "true" || evaluateJavascript(activity, "window.__lcConnectionState") != "\"streaming\"") {
                        throw AssertionError("one-time approval did not start streaming ${handshakeDiagnostic(activity)}")
                    }
                    holdStreaming(activity, holdStreamingMs, exerciseControls, controlOnly)
                    if (exerciseControls && controlOnly == null) stopFromStreamingScreen(activity)
                    val unexpectedKey = PairingStore(context).deviceKey(pcId!!)
                    unexpectedKey?.fill(0)
                    assertTrue("one-time approval unexpectedly persisted a device key", unexpectedKey == null)
                } else {
                    deviceKey = awaitDeviceKey(context, pcId!!)
                    if (deviceKey != null && holdStreamingMs > 0) {
                        holdStreaming(activity, holdStreamingMs)
                    }
                }
            }
            val logScan = scanLogcat(instrumentation, secretForms(uriText, token, deviceKey, probe))
            val diagnostic = evaluateJavascript(
                activity,
                "'state=' + (window.__lcConnectionState || 'none') + ';code=' + (window.__lcErrorCode || 'none')",
            )?.trim('"')?.takeIf { SAFE_DIAGNOSTIC.matches(it) } ?: "state=unknown;code=unknown"
            if (args.getString(ARG_EXPECT_RECONNECT) == "true") {
                assertTrue(
                    "server shutdown did not surface reconnecting ($diagnostic)",
                    diagnostic.startsWith("state=reconnecting;"),
                )
            }
            assertTrue("ACTION_VIEW was not observed by the JS appUrlOpen listener", appUrlOpenDelivered == "true")
            // `deviceKey` is only awaited in the default pairing branch; the
            // observe* branches do not await it, so the persistence assertion
            // applies only there (it is separately covered by the normal pairing run).
            if (isRealPairing && !expectOneTimeApproval && !expectNotApproved && !observeErrorBack && !observeStopDialog) {
                assertTrue("pairing WELCOME did not persist the test device key ($diagnostic)", deviceKey != null)
            }
            assertTrue("pairing URI, token, device key, or their encoded form appeared in logcat", !logScan.secretObserved)
        } catch (failure: Throwable) {
            if (exerciseControls) {
                val reason = when {
                    failure.message?.contains("pairing state unexpectedly existed") == true -> "EXISTING_KEY"
                    failure.message?.contains("ACTION_VIEW was not observed") == true -> "LINK_NOT_DELIVERED"
                    failure.message?.contains("one-time approval did not start streaming") == true -> "STREAM_NOT_STARTED"
                    failure.message?.contains("temporary appUrlOpen observer") == true -> "LISTENER_UNAVAILABLE"
                    else -> "OTHER"
                }
                val state = runCatching { evaluateJavascript(activity, "window.__lcConnectionState || ''")?.trim('"') }.getOrNull()
                val error = runCatching { evaluateJavascript(activity, "window.__lcErrorCode || ''")?.trim('"') }.getOrNull()
                val safeState = state?.takeIf { it in setOf("idle", "connecting", "pending", "streaming", "reconnecting", "error") } ?: "unknown"
                val safeError = error?.takeIf { it in setOf("app_not_visible", "permission_denied", "bad_uri", "denied_bad_token", "denied_busy", "denied_not_approved") } ?: "other"
                Log.i(TAG, "CONTROL_DIAG_FAILURE:$reason:$safeState:$safeError")
            }
            testFailure = failure
            throw failure
        } finally {
            var cleanupFailure: Throwable? = null
            fun cleanup(action: () -> Unit) {
                try {
                    action()
                } catch (failure: Throwable) {
                    if (cleanupFailure == null) cleanupFailure = failure
                    else cleanupFailure!!.addSuppressed(failure)
                }
            }
            try {
                try {
                    if (isRealPairing) cleanup { StreamingService.stopStreaming(context) }
                } finally {
                    if (isRealPairing && !keepPairing && pcId != null) {
                        cleanup { PairingStore(context).forgetPc(pcId) }
                    }
                }
            } finally {
                try {
                    if (foregroundMarked) cleanup { AppForeground.onActivityPaused() }
                } finally {
                    try {
                        cleanup { deviceKey?.fill(0) }
                    } finally {
                        cleanup {
                            val probesRemoved = evaluateJavascript(
                                activity,
                                """
                                    (() => {
                                      let failed = false;
                                      window.__lcDeepLinkProbeHandles?.forEach(handle => {
                                        try { handle?.remove(); } catch (_) { failed = true; }
                                      });
                                      delete window.__lcDeepLinkProbeHandles;
                                      delete window.__lcDeepLinkProbeReady;
                                      delete window.__lcDeepLinkProbeDelivered;
                                       delete window.__lcConnectionState;
                                       delete window.__lcHandshakeStep;
                                       delete window.__lcConnectionContinuityArmed;
                                       delete window.__lcConnectionContinuityFailed;
                                       delete window.__lcErrorCode;
                                      delete window.__lcBackButtonProbeDelivered;
                                      return !failed;
                                    })()
                                """.trimIndent(),
                            )
                            assertTrue("temporary JS probes could not all be removed", probesRemoved == "true")
                        }
                    }
                }
            }
            cleanupFailure?.let { failure ->
                if (testFailure != null) testFailure!!.addSuppressed(failure) else throw failure
            }
        }
    }

    private fun handshakeDiagnostic(activity: MainActivity): String {
        val phase = runCatching { evaluateJavascript(activity, "window.__lcHandshakeStep") }.getOrNull()
        val step = when (phase) {
            "0" -> "NO_EVENT"
            "1" -> "CONNECTING"
            "2" -> "PENDING"
            "3" -> "STREAMING"
            else -> "UNKNOWN"
        }
        val rawError = runCatching { evaluateJavascript(activity, "window.__lcErrorCode || ''") }.getOrNull()
        // Do not include unexpected native strings in the JUnit result.
        val code = when (rawError?.trim('"')) {
            "" -> "NONE"
            "app_not_visible" -> "APP_NOT_VISIBLE"
            "permission_denied" -> "PERMISSION_DENIED"
            "bad_uri" -> "BAD_URI"
            "denied_bad_token" -> "BAD_TOKEN"
            "denied_busy" -> "BUSY"
            "denied_not_approved" -> "NOT_APPROVED"
            "camera_closed", "camera_disabled", "camera_fatal", "camera_in_use",
            "camera_removed", "camera_unavailable", "max_cameras_in_use", "start_failed",
            "stream_config" -> "CAMERA_ERROR"
            else -> "OTHER"
        }
        return "[LC_HANDSHAKE=$step:$code]"
    }

    private fun awaitJavascript(
        activity: MainActivity,
        timeoutMs: Long = WAIT_FOR_HANDLER_MS,
        expression: () -> String,
    ): String? {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            val result = evaluateJavascript(activity, expression())
            if (result == "true") return result
            Thread.sleep(POLL_INTERVAL_MS)
        }
        return null
    }

    private fun evaluateJavascript(
        activity: MainActivity,
        script: String,
        timeoutMs: Long = JS_EVALUATION_TIMEOUT_MS,
    ): String? {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val result = AtomicReference<String?>()
        val latch = CountDownLatch(1)
        instrumentation.runOnMainSync {
            activity.bridge.webView.evaluateJavascript(script) { value ->
                result.set(value)
                latch.countDown()
            }
        }
        if (!latch.await(timeoutMs, TimeUnit.MILLISECONDS)) return null
        return result.get()
    }

    /** Completes the real first-run permissions screen so it cannot mask later routes. */
    private fun advancePastPermissionsIfNeeded(activity: MainActivity): Boolean {
        val homeHeading =
            "Array.from(document.querySelectorAll('main h2')).some(h => " +
                "['Pronto para conectar', 'Ready to connect'].includes(h.textContent?.trim() || ''))"
        val uiReady = awaitJavascript(activity) {
            homeHeading + " || Array.from(document.querySelectorAll('main button')).some(button => " +
                "['Continuar', 'Continue'].includes(button.textContent?.trim() || ''))"
        }
        if (uiReady != "true") return false
        if (evaluateJavascript(activity, homeHeading) == "true") return true

        val result = evaluateJavascript(
            activity,
            """
                (() => {
                  const button = Array.from(document.querySelectorAll('main button')).find(element =>
                    ['Continuar', 'Continue'].includes(element.textContent?.trim() || '')
                  );
                  if (!button) return 'already-advanced';
                  if (button.disabled) return 'blocked';
                  button.click();
                  return 'clicked';
                })()
            """.trimIndent(),
        )?.trim('"')
        if (result != "clicked") return false
        return awaitJavascript(activity) { homeHeading } == "true"
    }

    /** Uses the visible Settings controls; never dispatches or mutates AppState directly. */
    private fun disableBackgroundStreamingThroughUi(activity: MainActivity): Boolean {
        val opened = evaluateJavascript(
            activity,
            """
                (() => {
                  const button = Array.from(document.querySelectorAll('button')).find(element =>
                    ['Configurações', 'Settings'].includes(element.getAttribute('aria-label') || '')
                  );
                  if (!button) return 'missing-settings';
                  button.click();
                  return 'opened';
                })()
            """.trimIndent(),
        )?.trim('"')
        if (opened != "opened") return false

        val toggleSelector =
            "Array.from(document.querySelectorAll('[role=dialog] button')).find(button => " +
                "['Continuar transmitindo com a tela apagada', 'Continue streaming with the screen off']" +
                ".includes(button.textContent?.trim() || ''))"
        if (awaitJavascript(activity) { "$toggleSelector !== undefined && !!($toggleSelector)" } != "true") {
            return false
        }
        val initialPressed = evaluateJavascript(activity, "($toggleSelector).getAttribute('aria-pressed')")
            ?.trim('"')
        if (initialPressed == "true") evaluateJavascript(activity, "($toggleSelector).click(); true")
        if (awaitJavascript(activity) { "($toggleSelector).getAttribute('aria-pressed') === 'false'" } != "true") {
            return false
        }

        val closeClicked = evaluateJavascript(
            activity,
            """
                (() => {
                  const dialog = document.querySelector('[role=dialog]');
                  const button = Array.from(dialog?.querySelectorAll('button') || []).find(element =>
                    ['Fechar', 'Close'].includes(element.getAttribute('aria-label') || '')
                  );
                  if (!button) return false;
                  button.click();
                  return true;
                })()
            """.trimIndent(),
        )
        if (closeClicked != "true") return false
        return awaitJavascript(activity) {
            "!document.querySelector('[role=dialog]') && " +
                "Array.from(document.querySelectorAll('main h2')).some(h => " +
                "['Pronto para conectar', 'Ready to connect'].includes(h.textContent?.trim() || ''))"
        } == "true"
    }

    /** Calls the same Capacitor lifecycle route without ActivityTaskManager logging URI data. */
    private fun dispatchInProcess(activity: MainActivity, intent: Intent) {
        val method = BridgeActivity::class.java.getDeclaredMethod("onNewIntent", Intent::class.java)
        method.isAccessible = true
        InstrumentationRegistry.getInstrumentation().runOnMainSync {
            method.invoke(activity, intent)
        }
    }

    /** The broker address is non-secret. The URI body is kept in memory only. */
    private fun fetchPairingUri(address: String): String {
        val endpoint = Uri.parse("http://$address/pairing")
        assertTrue("invalid in-memory pairing broker address", endpoint.host != null && endpoint.port in 1..65_535)
        val host = endpoint.host!!
        val response = try {
            Socket().use { socket ->
                socket.connect(InetSocketAddress(host, endpoint.port), BROKER_CONNECT_TIMEOUT_MS)
                socket.soTimeout = BROKER_READ_TIMEOUT_MS
                socket.getOutputStream().write(
                    "GET /pairing HTTP/1.1\r\nHost: $host\r\nConnection: close\r\n\r\n"
                        .toByteArray(StandardCharsets.US_ASCII),
                )
                socket.getInputStream().bufferedReader(StandardCharsets.UTF_8).readText()
            }
        } catch (_: Exception) {
            throw AssertionError("could not read from in-memory pairing broker")
        }
        val body = response.substringAfter("\r\n\r\n", "")
        assertTrue("in-memory pairing broker returned no pairing URI", response.startsWith("HTTP/1.1 200 ") && body.startsWith("localcamera://connect?"))
        return body
    }

    private fun awaitDeviceKey(context: android.content.Context, pcId: String): ByteArray? {
        val store = PairingStore(context)
        val deadline = System.currentTimeMillis() + PAIRING_TIMEOUT_MS
        while (System.currentTimeMillis() < deadline) {
            store.deviceKey(pcId)?.let { return it }
            Thread.sleep(POLL_INTERVAL_MS)
        }
        return null
    }

    /** Uses a monotonic deadline and bounded sleeps so long LT holds remain interruptible. */
    private fun holdStreaming(
        activity: MainActivity,
        durationMs: Long,
        exerciseControls: Boolean = false,
        controlOnly: String? = null,
    ) {
        val durationNanos = TimeUnit.MILLISECONDS.toNanos(durationMs)
        var testFailure: Throwable? = null
        try {
            // Unique non-secret boundary for the optional host-side stream smoke.
            Log.i(TAG, "LT302_MARKER:${UUID.randomUUID()}")
            val armed = evaluateJavascript(
                activity,
                """
                    (() => {
                      if (window.__lcConnectionState !== 'streaming') return false;
                      window.__lcConnectionContinuityFailed = false;
                      window.__lcConnectionContinuityArmed = true;
                      return true;
                    })()
                """.trimIndent(),
                HOLD_JS_EVALUATION_TIMEOUT_MS,
            )
            assertTrue("could not arm streaming continuity while already streaming", armed == "true")

            // The hold window starts only after JS has atomically armed the sticky
            // listener while the connection is known to be streaming.
            val startedNanos = System.nanoTime()
            var nextTickNanos = startedNanos
            var previousStartNanos: Long? = null
            var controlChecks = 0
            val expectedChecks = if (controlOnly != null) 3 else 5
            while (true) {
                val checkStartNanos = System.nanoTime()
                val elapsedNanos = checkStartNanos - startedNanos
                val deadlineReached = elapsedNanos >= durationNanos
                previousStartNanos?.let { previous ->
                    assertTrue(
                        "streaming continuity check cadence exceeded 1.05 seconds",
                        checkStartNanos - previous <= MAX_HOLD_CHECK_GAP_NANOS,
                    )
                }
                assertTrue(
                    "streaming connection was not continuously maintained",
                    evaluateJavascript(
                        activity,
                        "window.__lcConnectionState === 'streaming' && " +
                            "window.__lcConnectionContinuityFailed !== true",
                        HOLD_JS_EVALUATION_TIMEOUT_MS,
                    ) == "true",
                )
                if (exerciseControls && controlChecks < expectedChecks &&
                    elapsedNanos >= TimeUnit.SECONDS.toNanos(8L + 8L * controlChecks)
                ) {
                    when (controlOnly) {
                        "rotate" -> exerciseRotateControl(activity)
                        "mirror" -> exerciseMirrorControl(activity)
                        else -> exerciseStreamingControl(activity, controlChecks)
                    }
                    controlChecks++
                    // Control automation can take longer than one continuity tick.
                    nextTickNanos = System.nanoTime()
                    previousStartNanos = nextTickNanos
                } else {
                    previousStartNanos = checkStartNanos
                }
                if (deadlineReached) {
                    return
                }

                nextTickNanos += HOLD_CHECK_INTERVAL_NANOS
                // Keep an absolute schedule; overruns remain visible to the
                // start-to-start cadence assertion rather than shifting the ticks.
                val remainingNanos = durationNanos - (System.nanoTime() - startedNanos)
                val waitNanos = minOf(nextTickNanos - System.nanoTime(), remainingNanos)
                if (waitNanos > 0) {
                    try {
                        TimeUnit.NANOSECONDS.sleep(waitNanos)
                    } catch (interrupted: InterruptedException) {
                        Thread.currentThread().interrupt()
                        throw AssertionError("stream hold was interrupted", interrupted)
                    }
                }
            }
        } catch (failure: Throwable) {
            testFailure = failure
            throw failure
        } finally {
            var cleanupFailure: Throwable? = null
            fun cleanup(action: () -> Unit) {
                try {
                    action()
                } catch (failure: Throwable) {
                    if (cleanupFailure == null) cleanupFailure = failure
                    else cleanupFailure!!.addSuppressed(failure)
                }
            }
            cleanup {
                val disarmed =
                evaluateJavascript(
                    activity,
                    """
                        (() => {
                          window.__lcConnectionContinuityArmed = false;
                          return true;
                        })()
                    """.trimIndent(),
                    HOLD_JS_EVALUATION_TIMEOUT_MS,
                ) == "true"
                assertTrue("could not disarm streaming continuity listener", disarmed)
            }
            cleanupFailure?.let { failure ->
                if (testFailure != null) testFailure!!.addSuppressed(failure) else throw failure
            }
        }
    }

    private fun exerciseStreamingControl(activity: MainActivity, index: Int) {
        val pressed = "button.getAttribute('aria-pressed')"
        val selected = "button.getAttribute('aria-checked')"
        when (index) {
            0 -> exerciseRotateControl(activity)
            1 -> exerciseMirrorControl(activity)
            2 -> checkControlChange(activity, "button[role=radio]", "['Frontal','Front']", selected, "FRONT", "front")
            3 -> checkControlChange(activity, "button[role=radio]", "['Traseira','Back']", selected, "BACK", "back")
            4 -> checkControlChange(activity, "button", "['Microfone','Microphone','Mic']", pressed, "MIC_UI")
        }
    }

    private fun exerciseRotateControl(activity: MainActivity) {
        val selector = "['Girar','Rotate']"
        val rotation = "button.querySelector('svg')?.style.transform"
        checkControlChange(activity, "button", selector, rotation, "ROTATE_UI")
        // Give a closure after Girar a separate observation window before another click.
        Thread.sleep(3_000)
        val stillStreaming = evaluateJavascript(activity, """
            window.__lcConnectionState === 'streaming' && window.__lcConnectionContinuityFailed !== true &&
            !!${streamControl("button", selector)}
        """.trimIndent())
        assertTrue("streaming connection was not continuously maintained after Girar", stillStreaming == "true" && !activity.isFinishing)
    }

    private fun exerciseMirrorControl(activity: MainActivity) {
        checkControlChange(
            activity, "button", "['Espelho','Mirror']", "button.getAttribute('aria-pressed')", "MIRROR_UI",
        )
    }

    private fun checkControlChange(
        activity: MainActivity,
        selector: String,
        labels: String,
        value: String,
        check: String,
        facing: String? = null,
    ) {
        val find = streamControl(selector, labels)
        val before = evaluateJavascript(activity, "(() => {const button = $find; return button ? $value : null;})()")
        assertTrue("stream controls were not found ($check)", before != null && before != "null")
        when (check) {
            "ROTATE_UI" -> tapControl(activity, find, "ROTATE_TOUCH")
            "MIRROR_UI" -> tapControl(activity, find, "MIRROR_TOUCH")
            else -> clickControl(activity, find, check)
        }
        val changed = awaitJavascript(activity, 3_000) {
            """(() => {const button = $find; return !!button && window.__lcConnectionState === 'streaming' &&
                window.__lcConnectionContinuityFailed !== true && $value !== $before;})()"""
        }
        assertTrue("stream control UI state did not update ($check)", changed == "true" && !activity.isFinishing)
        if (facing == null) {
            reportControl(check)
        } else {
            assertTrue("physical camera did not open ($check)", awaitCameraOpen(facing))
            reportControl("${check}_OPEN")
        }
    }

    private fun streamControl(selector: String, labels: String): String =
        "[...document.querySelectorAll('main $selector')].find(b => $labels.includes(b.textContent.trim()))"

    private fun clickControl(activity: MainActivity, find: String, check: String) {
        val clicked = evaluateJavascript(activity, """
            (() => { const button = $find; if (!button || button.disabled) return false;
              button.click(); return true; })()
        """.trimIndent())
        assertTrue("stream controls were not found ($check)", clicked == "true")
    }

    private fun tapControl(activity: MainActivity, find: String, result: String) {
        val point = evaluateJavascript(activity, """
            (() => {
              const button = $find;
              if (!button || button.disabled || window.__lcConnectionState !== 'streaming') return null;
              const rect = button.getBoundingClientRect();
              const x = rect.left + rect.width / 2;
              const y = rect.top + rect.height / 2;
              if (document.elementFromPoint(x, y)?.closest('button') !== button) return null;
              return [Math.round(x * window.devicePixelRatio), Math.round(y * window.devicePixelRatio)];
            })()
        """.trimIndent())
        if (point == null || point == "null") throw AssertionError("touch target was not verifiable ($result)")
        val position = JSONArray(point)
        val x = position.getInt(0)
        val y = position.getInt(1)
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val screen = IntArray(2)
        val targetVerified = AtomicBoolean()
        instrumentation.runOnMainSync {
            val view = activity.bridge.webView
            if (!activity.isFinishing && view.isShown && view.hasWindowFocus() &&
                x in 0 until view.width && y in 0 until view.height
            ) {
                view.getLocationOnScreen(screen)
                targetVerified.set(true)
            }
        }
        assertTrue("touch target was not verifiable ($result)", targetVerified.get())
        val downTime = SystemClock.uptimeMillis()
        for (action in intArrayOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP)) {
            val event = MotionEvent.obtain(
                downTime, SystemClock.uptimeMillis(), action, (screen[0] + x).toFloat(), (screen[1] + y).toFloat(), 0,
            )
            try {
                event.source = InputDevice.SOURCE_TOUCHSCREEN
                assertTrue("touch could not be injected ($result)", instrumentation.uiAutomation.injectInputEvent(event, true))
            } finally {
                event.recycle()
            }
        }
        reportControl(result)
    }

    // CameraX logs this event only after OPEN. Keep the matching facing only, scoped to our PID.
    private fun awaitCameraOpen(facing: String): Boolean {
        val automation = InstrumentationRegistry.getInstrumentation().uiAutomation
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
        while (System.nanoTime() < deadline) {
            val descriptor = automation.executeShellCommand(
                "logcat -d -v raw --pid=${Process.myPid()} -s CameraXBackend:I",
            )
            val latest = ParcelFileDescriptor.AutoCloseInputStream(descriptor).bufferedReader().useLines { lines ->
                lines.lastOrNull { it == "aberta facing=front" || it == "aberta facing=back" }
            }
            if (latest == "aberta facing=$facing") return true
            Thread.sleep(200)
        }
        return false
    }

    private fun stopFromStreamingScreen(activity: MainActivity) {
        val find = streamControl("button", "['Parar','Stop']")
        clickControl(activity, find, "STOP")
        val stopped = awaitJavascript(activity, 5_000) { "window.__lcConnectionState === 'idle' && !($find)" }
        assertTrue("Stop did not end the session", stopped == "true" && !activity.isFinishing)
        reportControl("STOP_IDLE")
    }

    private fun reportControl(result: String) {
        val status = Bundle().apply { putString("lcControl", result) }
        InstrumentationRegistry.getInstrumentation().sendStatus(2, status)
    }

    /** Log lines are inspected in memory and discarded; raw output is never retained. */
    private fun scanLogcat(
        instrumentation: android.app.Instrumentation,
        secretForms: List<String>,
    ): ScanResult {
        val descriptor = instrumentation.uiAutomation.executeShellCommand("logcat -d -v brief")
        var secretObserved = false
        ParcelFileDescriptor.AutoCloseInputStream(descriptor)
            .bufferedReader(StandardCharsets.UTF_8)
            .useLines { lines ->
                lines.forEach { line ->
                    if (!secretObserved && secretForms.any(line::contains)) secretObserved = true
                }
            }
        return ScanResult(secretObserved)
    }

    private fun secretForms(uri: String, token: String?, deviceKey: ByteArray?, probe: String?): List<String> {
        val uriBytes = uri.toByteArray(StandardCharsets.UTF_8)
        val forms = mutableListOf(
            Uri.encode(uri),
            Base64.encodeToString(uriBytes, Base64.NO_WRAP),
            Base64.encodeToString(uriBytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING),
            uri,
        )
        token?.let { value ->
            forms += value
            val bytes = value.toByteArray(StandardCharsets.UTF_8)
            forms += Base64.encodeToString(bytes, Base64.NO_WRAP)
            forms += Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
            value.hexBytesOrNull()?.let { tokenBytes ->
                forms += Base64.encodeToString(tokenBytes, Base64.NO_WRAP)
                forms += Base64.encodeToString(tokenBytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
            }
        }
        deviceKey?.let { bytes ->
            val hex = bytes.toHex()
            forms += hex
            forms += hex.uppercase()
            forms += Base64.encodeToString(bytes, Base64.NO_WRAP)
            forms += Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
            forms += Base64.encodeToString(hex.toByteArray(StandardCharsets.US_ASCII), Base64.NO_WRAP)
        }
        probe?.let(forms::add)
        return forms.filter(String::isNotEmpty)
    }

    private fun ByteArray.toHex(): String = joinToString("") { "%02x".format(it) }

    private fun String.hexBytesOrNull(): ByteArray? {
        if (length % 2 != 0 || any { it.digitToIntOrNull(16) == null }) return null
        return chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    }

    private data class ScanResult(val secretObserved: Boolean)

    private companion object {
        const val PROBE_BYTES = 16
        const val ARG_PAIRING_BROKER = "pairingBroker"
        const val ARG_KEEP_PAIRING = "keepPairing"
        const val ARG_HOLD_STREAMING_MS = "holdStreamingMs"
        const val ARG_EXPECT_ONE_TIME_APPROVAL = "expectOneTimeApproval"
        const val ARG_EXPECT_RECONNECT = "expectReconnect"
        const val ARG_EXPECT_NOT_APPROVED = "expectNotApproved"
        const val ARG_OBSERVE_ERROR_BACK = "observeErrorBack"
        const val ARG_WAIT_FOR_ERROR_BACK_MS = "waitForErrorBackMs"
        const val ARG_OBSERVE_STOP_DIALOG = "observeStopDialog"
        const val ARG_WAIT_FOR_STOP_BACK_MS = "waitForStopBackMs"
        const val WAIT_FOR_HANDLER_MS = 12_000L
        const val MAX_ERROR_BACK_WAIT_MS = 30_000L
        const val PAIRING_TIMEOUT_MS = 45_000L
        // Harness ceiling covers preparation plus the full 60-minute LT window; not a production timeout.
        const val MAX_STREAM_HOLD_MS = 3_720_000L
        const val HOLD_CHECK_INTERVAL_NANOS = 1_000_000_000L
        const val MAX_HOLD_CHECK_GAP_NANOS = 1_050_000_000L
        const val HOLD_JS_EVALUATION_TIMEOUT_MS = 250L
        const val POLL_INTERVAL_MS = 400L
        const val LISTENER_SETTLE_MS = 750L
        const val JS_EVALUATION_TIMEOUT_MS = 2_000L
        const val BROKER_CONNECT_TIMEOUT_MS = 5_000
        const val BROKER_READ_TIMEOUT_MS = 5_000
        const val TAG = "DeepLinkDispatchTest"
        val SAFE_DIAGNOSTIC = Regex("[a-zA-Z0-9_=;.-]{1,80}")
    }
}
