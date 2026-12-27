package com.orailnoor.privateagent

import android.content.Intent
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel
import android.graphics.PixelFormat
import android.graphics.Color
import android.view.Gravity
import android.view.WindowManager
import android.view.View
import android.widget.Button
import android.net.Uri
import android.net.TrafficStats

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.privateagent/accessibility"
    private val EVENT_CHANNEL = "com.privateagent/accessibility_events"
    private val LIVE_SERVICE_CHANNEL = "com.privateagent/live_service"
    private val LIVE_SERVICE_EVENTS = "com.privateagent/live_events"
    private val SYSTEM_INFO_CHANNEL = "com.privateagent/system_info"
    private val TERMUX_CHANNEL = "com.privateagent/termux_bootstrap"
    private var eventSink: EventChannel.EventSink? = null
    private var liveEventSink: EventChannel.EventSink? = null
    private var overlayView: View? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    AgentAccessibilityService.eventListener = { eventMap ->
                        runOnUiThread {
                            eventSink?.success(eventMap)
                        }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                    AgentAccessibilityService.eventListener = null
                }
            }
        )

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, LIVE_SERVICE_EVENTS).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    liveEventSink = events
                    LiveVoiceService.eventListener = { eventMap ->
                        runOnUiThread {
                            liveEventSink?.success(eventMap)
                        }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    liveEventSink = null
                    LiveVoiceService.eventListener = null
                }
            }
        )

        registerAccessibilityChannel(flutterEngine, this)
        registerLiveServiceChannel(flutterEngine, this)
        registerSystemInfoChannel(flutterEngine, this)
        registerTermuxBootstrapChannel(flutterEngine, this)
    }

    companion object {
        fun registerAccessibilityChannel(flutterEngine: FlutterEngine, context: android.content.Context) {
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.privateagent/accessibility")
                .setMethodCallHandler { call, result ->
                    android.util.Log.d("PrivateAgentKotlin", "Received method call: ${call.method}")
                    when (call.method) {
                        "ping" -> result.success(true)

                        "logToNative" -> {
                            val msg = call.argument<String>("message") ?: ""
                            android.util.Log.d("PrivateAgentDart", msg)
                            result.success(true)
                        }

                        "isServiceRunning" -> {
                            result.success(AgentAccessibilityService.isRunning())
                        }

                        "checkOverlayPermission" -> {
                            result.success(Settings.canDrawOverlays(context))
                        }

                        "requestOverlayPermission" -> {
                            val intent = Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${context.packageName}"))
                            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            context.startActivity(intent)
                            result.success(true)
                        }

                        "showMacroOverlay" -> {
                            // Macro overlay requires an Activity context, so we just ignore or return error if called from background
                            result.error("NOT_SUPPORTED", "Macro overlay not supported from background", null)
                        }

                        "hideMacroOverlay" -> {
                            result.success(true)
                        }

                        "openAccessibilitySettings" -> {
                            val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            context.startActivity(intent)
                            result.success(true)
                        }

                        "dumpScreen" -> {
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                val nodes = service.dumpScreen()
                                result.success(nodes)
                            }
                        }

                        "takeScreenshot" -> {
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.R) {
                                    service.takeScreenshot { base64 ->
                                        if (base64 != null) {
                                            result.success(base64)
                                        } else {
                                            result.error("SCREENSHOT_FAILED", "Failed to capture screenshot", null)
                                        }
                                    }
                                } else {
                                    result.error("UNSUPPORTED_VERSION", "Screenshot requires Android 11 (API 30) or higher", null)
                                }
                            }
                        }

                        "clickByText" -> {
                            val text = call.argument<String>("text") ?: ""
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.clickByText(text))
                            }
                        }

                        "clickAt" -> {
                            val x = call.argument<Double>("x")?.toFloat() ?: 0f
                            val y = call.argument<Double>("y")?.toFloat() ?: 0f
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.clickAtCoordinates(x, y))
                            }
                        }

                        "doubleTap" -> {
                            val x = call.argument<Double>("x")?.toFloat() ?: 0f
                            val y = call.argument<Double>("y")?.toFloat() ?: 0f
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.doubleTap(x, y))
                            }
                        }

                        "longPress" -> {
                            val x = call.argument<Double>("x")?.toFloat() ?: 0f
                            val y = call.argument<Double>("y")?.toFloat() ?: 0f
                            val duration = (call.argument<Double>("durationMs") ?: 800.0).toLong()
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.longPress(x, y, duration))
                            }
                        }

                        "drag" -> {
                            val startX = call.argument<Double>("startX")?.toFloat() ?: 0f
                            val startY = call.argument<Double>("startY")?.toFloat() ?: 0f
                            val endX = call.argument<Double>("endX")?.toFloat() ?: 0f
                            val endY = call.argument<Double>("endY")?.toFloat() ?: 0f
                            val duration = (call.argument<Double>("durationMs") ?: 400.0).toLong()
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.drag(startX, startY, endX, endY, duration))
                            }
                        }

                        "pinch" -> {
                            val x = call.argument<Double>("x")?.toFloat() ?: 540f
                            val y = call.argument<Double>("y")?.toFloat() ?: 960f
                            val spread = call.argument<Double>("spreadPx")?.toFloat() ?: 400f
                            val zoomIn = call.argument<Boolean>("zoomIn") ?: true
                            val duration = (call.argument<Double>("durationMs") ?: 500.0).toLong()
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.pinch(x, y, spread, zoomIn, duration))
                            }
                        }

                        "typeText" -> {
                            val text = call.argument<String>("text") ?: ""
                            val hint = call.argument<String>("fieldHint")
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.typeText(text, hint))
                            }
                        }

                        "pressEnter" -> {
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.pressEnter())
                            }
                        }

                        "scroll" -> {
                            val direction = call.argument<String>("direction") ?: "down"
                            val target = call.argument<String>("target")
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.scroll(direction, target))
                            }
                        }

                        "showToast" -> {
                            val message = call.argument<String>("message") ?: ""
                            android.widget.Toast.makeText(context, message, android.widget.Toast.LENGTH_SHORT).show()
                            result.success(true)
                        }

                        "swipe" -> {
                            val startX = call.argument<Double>("startX")?.toFloat() ?: 0f
                            val startY = call.argument<Double>("startY")?.toFloat() ?: 0f
                            val endX = call.argument<Double>("endX")?.toFloat() ?: 0f
                            val endY = call.argument<Double>("endY")?.toFloat() ?: 0f
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.swipe(startX, startY, endX, endY))
                            }
                        }

                        "pressBack" -> {
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.pressBack())
                            }
                        }

                        "pressHome" -> {
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.pressHome())
                            }
                        }

                        "openNotifications" -> {
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.openNotifications())
                            }
                        }

                        "getCurrentPackage" -> {
                            val service = AgentAccessibilityService.instance
                            if (service == null) {
                                result.error("SERVICE_NOT_RUNNING", "Accessibility service is not running", null)
                            } else {
                                result.success(service.getCurrentPackage())
                            }
                        }

                        else -> result.notImplemented()
                    }
                }
        }

        fun registerLiveServiceChannel(flutterEngine: FlutterEngine, context: android.content.Context) {
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.privateagent/live_service")
                .setMethodCallHandler { call, result ->
                    when (call.method) {
                        "startLiveSession" -> result.success(startLiveServiceCommand(context, LiveVoiceService.ACTION_START_SESSION))
                        "stopLiveSession" -> result.success(startLiveServiceCommand(context, LiveVoiceService.ACTION_STOP_SESSION))
                        "toggleMute" -> result.success(startLiveServiceCommand(context, LiveVoiceService.ACTION_TOGGLE_MUTE))
                        "interruptResponse" -> result.success(startLiveServiceCommand(context, LiveVoiceService.ACTION_INTERRUPT_RESPONSE))
                        "setOutputMuted" -> {
                            val muted = call.argument<Boolean>("muted") ?: true
                            val intent = Intent(context, LiveVoiceService::class.java).apply {
                                action = LiveVoiceService.ACTION_SET_TTS_MUTED
                                putExtra("muted", muted)
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                context.startForegroundService(intent)
                            } else {
                                context.startService(intent)
                            }
                            result.success(true)
                        }
                        "startSingleListen" -> result.success(startLiveServiceCommand(context, LiveVoiceService.ACTION_LISTEN_ONCE))
                        "stopSingleListen" -> result.success(startLiveServiceCommand(context, LiveVoiceService.ACTION_STOP_LISTEN_ONCE))
                        "startCallkitListen" -> result.success(startLiveServiceCommand(context, LiveVoiceService.ACTION_LISTEN_CALLKIT))
                        "speakText" -> {
                            val text = call.argument<String>("text") ?: ""
                            val intent = Intent(context, LiveVoiceService::class.java).apply {
                                action = LiveVoiceService.ACTION_SPEAK_TEXT
                                putExtra("text", text)
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                context.startForegroundService(intent)
                            } else {
                                context.startService(intent)
                            }
                            result.success(true)
                        }
                        "isServiceRunning" -> result.success(LiveVoiceService.isRunning())
                        "isMuted" -> result.success(LiveVoiceService.instance?.isMuted ?: false)
                        else -> result.notImplemented()
                    }
                }
        }

        private fun startLiveServiceCommand(context: android.content.Context, action: String): Boolean {
            val intent = Intent(context, LiveVoiceService::class.java).apply { this.action = action }
            return try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                true
            } catch (error: Exception) {
                android.util.Log.e("PrivateAgentKotlin", "Live service command failed", error)
                false
            }
        }

        fun registerSystemInfoChannel(flutterEngine: FlutterEngine, context: android.content.Context) {
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.privateagent/system_info")
                .setMethodCallHandler { call, result ->
                    when (call.method) {
                        "getSystemInfo" -> result.success(readSystemInfo(context))
                        else -> result.notImplemented()
                    }
                }
        }

        fun registerTermuxBootstrapChannel(flutterEngine: FlutterEngine, context: android.content.Context) {
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.privateagent/termux_bootstrap")
                .setMethodCallHandler { call, result ->
                    when (call.method) {
                        "isTermuxInstalled" -> {
                            val installed = try {
                                context.packageManager.getApplicationInfo("com.termux", 0) != null
                            } catch (_: Exception) {
                                false
                            }
                            result.success(installed)
                        }
                        "runBootstrap" -> {
                            val script = call.argument<String>("script") ?: ""
                            if (script.isBlank()) {
                                result.error("EMPTY_SCRIPT", "Bootstrap script is empty", null)
                                return@setMethodCallHandler
                            }
                            try {
                                val intent = Intent("com.termux.RUN_COMMAND").apply {
                                    setPackage("com.termux")
                                    putExtra("com.termux.RUN_COMMAND_PATH",
                                        "/data/data/com.termux/files/usr/bin/bash")
                                    putExtra("com.termux.RUN_COMMAND_ARGUMENTS",
                                        arrayOf("-lc", script))
                                    putExtra("com.termux.RUN_COMMAND_WORKDIR",
                                        "/data/data/com.termux/files/home")
                                    putExtra("com.termux.RUN_COMMAND_BACKGROUND", true)
                                }
                                context.startService(intent)
                                result.success(true)
                            } catch (error: Exception) {
                                result.error(
                                    "TERMUX_LAUNCH_FAILED",
                                    error.message,
                                    null
                                )
                            }
                        }
                        else -> result.notImplemented()
                    }
                }
        }

        private var lastCpuBusy = -1L
        private var lastCpuTotal = -1L
        private var lastNetRx = -1L
        private var lastNetTx = -1L
        private var lastNetTime = 0L

        private fun readSystemInfo(context: android.content.Context): Map<String, Any> {
            val out = HashMap<String, Any>()

            // ── CPU (via /proc/stat — legível pela app sem SELinux) ──
            // Mede a carga do SISTEMA INTEIRO (todos os núcleos) via deltas
            // entre amostras: busy = delta(user+nice+system+irq+softirq+steal),
            // total = busy + idle + iowait. 0% = parado, 100% = todos os
            // núcleos saturados. Medir só /proc/self/stat dava o CPU de UM
            // núcleo do processo da app e disparava falsos "cpu alto".
            try {
                val line = java.io.File("/proc/stat").useLines { lines ->
                    lines.firstOrNull { it.startsWith("cpu ") }
                }
                if (line == null) {
                    out["cpu"] = 0.0
                } else {
                    val parts = line.trim().split(Regex("\\s+"))
                    // parts[0] = "cpu"; user nice system idle iowait irq softirq steal guest guest_nice
                    fun tick(i: Int): Long = parts.getOrNull(i)?.toLongOrNull() ?: 0L
                    val user = tick(1)
                    val nice = tick(2)
                    val system = tick(3)
                    val idle = tick(4)
                    val iowait = tick(5)
                    val irq = tick(6)
                    val softirq = tick(7)
                    val steal = tick(8)

                    val busy = user + nice + system + irq + softirq + steal
                    val total = busy + idle + iowait

                    if (lastCpuTotal < 0 || lastCpuBusy < 0) {
                        out["cpu"] = 0.0
                    } else {
                        val dBusy = busy - lastCpuBusy
                        val dTotal = total - lastCpuTotal
                        out["cpu"] = if (dTotal > 0) {
                            (dBusy.toDouble() / dTotal.toDouble() * 100.0).coerceIn(0.0, 100.0)
                        } else {
                            0.0
                        }
                    }
                    lastCpuBusy = busy
                    lastCpuTotal = total
                    android.util.Log.d("SysMon", "cpu=" + out["cpu"])
                }
            } catch (e: Exception) {
                android.util.Log.e("SysMon", "cpu read failed", e)
                out["cpu"] = 0.0
            }

            // ── Memória (via /proc/meminfo) ──
            try {
                val mem = java.io.File("/proc/meminfo").readText()
                var totalKb = 0L
                var availKb = 0L
                val re = Regex("^(MemTotal|MemAvailable):\\s*(\\d+)\\s*kB", RegexOption.MULTILINE)
                for (match in re.findAll(mem)) {
                    when (match.groupValues[1]) {
                        "MemTotal" -> totalKb = match.groupValues[2].toLong()
                        "MemAvailable" -> availKb = match.groupValues[2].toLong()
                    }
                }
                val usedKb = if (totalKb > 0 && availKb > 0) totalKb - availKb else 0L
                out["ram_used_kb"] = usedKb
                out["ram_total_kb"] = totalKb
                android.util.Log.d("SysMon", "mem used=$usedKb total=$totalKb")
            } catch (e: Exception) {
                android.util.Log.e("SysMon", "mem read failed", e)
                out["ram_used_kb"] = 0L
                out["ram_total_kb"] = 0L
            }

            // ── Rede (via TrafficStats — API oficial, sem SELinux bloqueio) ──
            try {
                val rx = TrafficStats.getTotalRxBytes()
                val tx = TrafficStats.getTotalTxBytes()
                val now = System.currentTimeMillis()
                if (lastNetRx >= 0 && lastNetTime > 0) {
                    val dt = (now - lastNetTime) / 1000.0
                    if (dt > 0.3) {
                        out["net_rx_bps"] = ((rx - lastNetRx).coerceAtLeast(0) / dt).toDouble()
                        out["net_tx_bps"] = ((tx - lastNetTx).coerceAtLeast(0) / dt).toDouble()
                    } else {
                        out["net_rx_bps"] = 0.0
                        out["net_tx_bps"] = 0.0
                    }
                } else {
                    out["net_rx_bps"] = 0.0
                    out["net_tx_bps"] = 0.0
                }
                lastNetRx = rx
                lastNetTx = tx
                lastNetTime = now
                android.util.Log.d("SysMon", "net rx=$rx tx=$tx")
            } catch (e: Exception) {
                android.util.Log.e("SysMon", "net read failed", e)
                out["net_rx_bps"] = 0.0
                out["net_tx_bps"] = 0.0
            }

            // ── Bateria (BatteryManager — API oficial, sem SELinux) ──
            try {
                val bm = context.getSystemService(android.content.Context.BATTERY_SERVICE) as android.os.BatteryManager
                val level = bm.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY)
                if (level in 0..100) {
                    out["battery"] = level.toDouble()
                }
            } catch (_: Exception) {
                // não é crítico
            }

            out["cores"] = Runtime.getRuntime().availableProcessors()
            return out
        }
    }
}

class BackgroundEngineReceiver : android.content.BroadcastReceiver() {
    override fun onReceive(context: android.content.Context, intent: android.content.Intent) {
        val engine = io.flutter.embedding.engine.FlutterEngineCache
            .getInstance()
            .get("myCachedEngine")
        if (engine == null) {
            android.util.Log.e("PrivateAgent", "Background engine myCachedEngine was not found")
            return
        }

        android.util.Log.d(
            "PrivateAgent",
            "Registering accessibility channel on myCachedEngine " +
                "(engine=${System.identityHashCode(engine)}, " +
                "dartExecuting=${engine.dartExecutor.isExecutingDart})"
        )
        MainActivity.registerAccessibilityChannel(engine, context.applicationContext)
        MainActivity.registerLiveServiceChannel(engine, context.applicationContext)
        MainActivity.registerSystemInfoChannel(engine, context.applicationContext)
    }
}
