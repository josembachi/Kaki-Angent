package com.orailnoor.privateagent

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import androidx.core.app.NotificationCompat
import java.util.Locale

class LiveVoiceService : Service(), TextToSpeech.OnInitListener, RecognitionListener {
    companion object {
        const val CHANNEL_ID = "privateagent_live_voice_v2"
        const val NOTIFICATION_ID = 1002
        const val ACTION_START_SESSION = "com.privateagent.live.START_SESSION"
        const val ACTION_STOP_SESSION = "com.privateagent.live.STOP_SESSION"
        const val ACTION_TOGGLE_MUTE = "com.privateagent.live.TOGGLE_MUTE"
        const val ACTION_INTERRUPT_RESPONSE = "com.privateagent.live.INTERRUPT_RESPONSE"
        const val ACTION_SPEAK_TEXT = "com.privateagent.live.SPEAK_TEXT"
        const val ACTION_LISTEN_ONCE = "com.privateagent.live.LISTEN_ONCE"
        const val ACTION_STOP_LISTEN_ONCE = "com.privateagent.live.STOP_LISTEN_ONCE"
        const val ACTION_LISTEN_CALLKIT = "com.privateagent.live.LISTEN_CALLKIT"
        const val ACTION_SET_TTS_MUTED = "com.privateagent.live.SET_TTS_MUTED"

        var instance: LiveVoiceService? = null
        var eventListener: ((Map<String, Any?>) -> Unit)? = null

        fun publishEvent(event: Map<String, Any?>) {
            eventListener?.invoke(event)
        }

        fun isRunning(): Boolean = instance != null
    }

    private var tts: TextToSpeech? = null
    private var speechRecognizer: SpeechRecognizer? = null
    private lateinit var recognizerIntent: Intent
    var isMuted = false
        private set
    var ttsMuted = false
        private set
    private var isSpeaking = false
    private var isListening = false
    private var isLiveSession = false
    private var isCallkitListen = false
    private var holdToTalk = false // Hold-to-talk (WhatsApp): não publica speech_final até parar
    private var pendingStopAfterResult = false // Ao largar: só faz teardown depois do onResults entregar o texto
    // Último parcial/transcriçãoTmp durante hold-to-talk. Se ao largar o Android
    // responder onError em vez de onResults (stopListening demasiado cedo / utterance
    // vazio), publicamos o que já tínhamos para não perder a fala do utilizador.
    private var holdToTalkBestText: String = ""
    private var holdToTalkBestAt: Long = 0L
    private var fullDuplexEnabled = false // Half-duplex: o microfone fica suspenso durante a fala da IA.
    private var dummyRecorder: AudioRecord? = null
    private var dummyThread: Thread? = null
    private var lastTtsText: String = ""
    private var lastTtsStartMs: Long = 0
    private var lastTtsWords: Set<String> = emptySet()
    private var lastRmsDb: Float = -2f
    private var ttsGraceEndMs: Long = 0
    private var isBtRouted = false
    private var savedNotificationVolume = 0
    private var notificationsMuted = false

    private fun rawMicrophoneSource(): Int {
        // Gemini replay works reliably with the raw/default mic stack.
        // Voice communication / processed sources can inject echo and filtering
        // before the recognizer sees the input, which breaks the exclusive loop.
        return MediaRecorder.AudioSource.MIC
    }

    override fun onCreate() {
        super.onCreate()
        instance = this
        setupNotificationChannel()
        setupSpeechRecognizer()
        tts = TextToSpeech(this, this)
    }

    override fun onDestroy() {
        super.onDestroy()
        stopRecognition()
        stopDummyMic()
        unrouteBluetooth()
        stopSpeaking()
        speechRecognizer?.destroy()
        // IMPORTA: anular a referência — caso contrário o próximo toque usa um
        // reconhecedor já destruído (startListening falha em silêncio → "vermelho
        // sem transcrição").
        speechRecognizer = null
        tts?.shutdown()
        instance = null
    }

    override fun onBind(intent: Intent?): IBinder? {
        return null
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action
        // Android 12+: startForegroundService exige startForeground() em 5s — chamar sempre primeiro
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !isLiveSession && !isCallkitListen) {
            try {
                startForeground(NOTIFICATION_ID, buildNotification("PrivateAgent"))
            } catch (_: Exception) {}
        }
        when (action) {
            ACTION_START_SESSION -> startSession()
            ACTION_STOP_SESSION -> stopSession()
            ACTION_TOGGLE_MUTE -> toggleMute()
            ACTION_INTERRUPT_RESPONSE -> interruptResponse()
            ACTION_LISTEN_ONCE -> {
                holdToTalk = true
                holdToTalkBestText = ""
                holdToTalkBestAt = 0L
                startSingleListen()
            }
            ACTION_STOP_LISTEN_ONCE -> stopSingleListen()
            ACTION_LISTEN_CALLKIT -> {
                holdToTalk = false
                startCallkitListen()
            }
            ACTION_SET_TTS_MUTED -> {
                val muted = intent.getBooleanExtra("muted", !ttsMuted)
                setTtsMuted(muted)
            }
            ACTION_SPEAK_TEXT -> {
                val text = intent.getStringExtra("text") ?: ""
                if (text.isNotBlank()) {
                    speakText(text)
                }
            }
            else -> {
                Log.d("LiveVoiceService", "Unhandled action=$action")
            }
        }
        return START_STICKY
    }

    private fun setupNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(NotificationManager::class.java)
            val liveChannel = NotificationChannel(
                CHANNEL_ID,
                "Live Voice Session",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Ongoing live voice session"
                enableLights(false)
                enableVibration(false)
                setShowBadge(false)
                setSound(null, null)
            }
            manager.createNotificationChannel(liveChannel)
        }
    }

    private fun setupSpeechRecognizer() {
        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            publishEvent(mapOf("event" to "speech_error", "code" to "recognizer_unavailable"))
            return
        }
        speechRecognizer = SpeechRecognizer.createSpeechRecognizer(this).apply {
            setRecognitionListener(this@LiveVoiceService)
        }
        recognizerIntent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, packageName)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            // Português explícito: com Locale.getDefault() num dispositivo em
            // inglês o reconhecedor devolve PT sem acentos/cedilhas ("acao").
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, "pt")
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            putExtra("android.speech.extra.AUDIO_SOURCE", rawMicrophoneSource())
            // Chamada contínua: mic sempre ativo, sem vai-e-vem (30s silêncio)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, 30000L)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS, 30000L)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_MINIMUM_LENGTH_MILLIS, 10000L)
        }
    }

    private fun startSession() {
        if (isLiveSession) {
            updateNotification("Live voice session running")
            return
        }

        isLiveSession = true
        startForeground(NOTIFICATION_ID, buildNotification("Live voice session started"))
        publishEvent(mapOf("event" to "session_started", "muted" to isMuted))
        if (!isMuted) {
            startRecognition()
        }
    }

    private fun stopSession() {
        isLiveSession = false
        stopRecognition()
        stopDummyMic()
        unrouteBluetooth()
        stopSpeaking()
        publishEvent(mapOf("event" to "session_stopped"))
        stopForeground(true)
        stopSelf()
    }

    private fun startSingleListen() {
        // Unificado: mic agora sempre usa CallKit (sem notificação da app)
        // Mantido para compatibilidade com Dart que chama stopSingleListen
        startCallkitListen()
    }

    private fun stopSingleListen() {
        holdToTalk = false
        if (!isCallkitListen) {
            holdToTalkBestText = ""
            holdToTalkBestAt = 0L
            return
        }
        // Ao largar: marca parar-depois-do-resultado e finaliza a sessão de
        // reconhecimento (stopListening) para o onResults publicar o speech_final.
        // NÃO faz teardown/stopSelf aqui — isso correria com o onResults (e o
        // serviço/recognizer não devem ser destruídos antes do texto sair).
        pendingStopAfterResult = true
        stopRecognition()
        publishEvent(mapOf("event" to "single_listen_stopped"))
    }

    private fun startDummyMic() {
        if (dummyRecorder != null) return
        try {
            val sampleRate = 16000
            val channelConfig = AudioFormat.CHANNEL_IN_MONO
            val audioFormat = AudioFormat.ENCODING_PCM_16BIT
            val bufferSize = AudioRecord.getMinBufferSize(sampleRate, channelConfig, audioFormat) * 2
            dummyRecorder = AudioRecord(rawMicrophoneSource(), sampleRate, channelConfig, audioFormat, bufferSize)
            dummyRecorder?.startRecording()
            try {
                if (AcousticEchoCanceler.isAvailable()) {
                    val aec = AcousticEchoCanceler.create(dummyRecorder!!.audioSessionId)
                    aec?.enabled = true
                }
                if (NoiseSuppressor.isAvailable()) {
                    val ns = NoiseSuppressor.create(dummyRecorder!!.audioSessionId)
                    ns?.enabled = true
                }
            } catch (_: Exception) {}
            dummyThread = Thread {
                val buffer = ByteArray(bufferSize)
                while (dummyRecorder?.recordingState == AudioRecord.RECORDSTATE_RECORDING) {
                    try { dummyRecorder?.read(buffer, 0, buffer.size) } catch (_: Exception) { break }
                }
            }.apply { isDaemon = true; start() }
        } catch (e: Exception) { android.util.Log.e("LiveVoiceService", "dummy mic failed", e) }
    }

    private fun stopDummyMic() {
        try { dummyRecorder?.stop() } catch (_: Exception) {}
        try { dummyRecorder?.release() } catch (_: Exception) {}
        dummyRecorder = null
        dummyThread?.interrupt()
        dummyThread = null
    }

    private fun startCallkitListen() {
        // Não interfere com uma sessão live (tem o seu próprio reconhecedor).
        // Sem early-return por isCallkitListen/isListening: cada toque no mic
        // garante que o reconhecedor fica realmente ligado (evita "vermelho
        // mas sem transcrição" provocado por estado antigo).
        if (isLiveSession) return
        isCallkitListen = true
        // Garante foreground (Android 12+ exige dentro de 5s do startForegroundService)
        try {
            startForeground(NOTIFICATION_ID, buildNotification("Chamada ativa"))
        } catch (_: Exception) {}
        muteNotificationStream()
        routeBluetooth()
        publishEvent(mapOf("event" to "single_listen_started"))
        startDummyMic()
        startRecognitionCallkit()
    }

    /** Roteia áudio para Bluetooth se houver fone BT conectado (mic + speaker via SCO) */
    private fun routeBluetooth() {
        try {
            val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            val btDevices = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                .filter { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO || it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP }
            if (btDevices.isNotEmpty()) {
                // API 31+: setCommunicationDevice roteia mic+speaker para BT em modo chamada
                if (android.os.Build.VERSION.SDK_INT >= 31) {
                    val comm = audioManager.availableCommunicationDevices
                        .firstOrNull { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
                    if (comm != null) {
                        val ok = audioManager.setCommunicationDevice(comm)
                        isBtRouted = ok
                        Log.d("LiveVoiceService", "BT communication device set=$ok type=SCO")
                    }
                } else {
                    @Suppress("DEPRECATION")
                    audioManager.mode = AudioManager.MODE_IN_CALL
                    @Suppress("DEPRECATION")
                    audioManager.startBluetoothSco()
                    @Suppress("DEPRECATION")
                    audioManager.isBluetoothScoOn = true
                    isBtRouted = true
                    Log.d("LiveVoiceService", "BT SCO legacy started")
                }
                publishEvent(mapOf("event" to "bt_routed", "connected" to true))
            } else {
                isBtRouted = false
                Log.d("LiveVoiceService", "Sem BT conectado — speaker/mic do telefone")
            }
            // Modo chamada: notificações não fazem bip sobre o mic
            if (android.os.Build.VERSION.SDK_INT >= 31) {
                try { audioManager.setParameters("call_state=on") } catch (_: Exception) {}
            }
        } catch (e: Exception) {
            Log.e("LiveVoiceService", "routeBluetooth falhou", e)
            isBtRouted = false
        }
    }

    private fun unrouteBluetooth() {
        if (!isBtRouted && !isCallkitListen) return
        try {
            val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            if (android.os.Build.VERSION.SDK_INT >= 31) {
                try { audioManager.setParameters("call_state=off") } catch (_: Exception) {}
                if (isBtRouted) audioManager.clearCommunicationDevice()
            } else if (isBtRouted) {
                @Suppress("DEPRECATION")
                audioManager.isBluetoothScoOn = false
                @Suppress("DEPRECATION")
                audioManager.stopBluetoothSco()
                @Suppress("DEPRECATION")
                audioManager.mode = AudioManager.MODE_NORMAL
            }
        } catch (_: Exception) {}
        isBtRouted = false
    }

    /** Silencia stream de notificação durante chamada — sem bip no mic */
    private fun muteNotificationStream() {
        try {
            val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            savedNotificationVolume = audioManager.getStreamVolume(AudioManager.STREAM_NOTIFICATION)
            audioManager.setStreamVolume(
                AudioManager.STREAM_NOTIFICATION,
                0,
                0
            )
        } catch (_: Exception) {}
        notificationsMuted = true
    }

    private fun restoreNotificationStream() {
        if (!notificationsMuted) return
        try {
            val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            audioManager.setStreamVolume(AudioManager.STREAM_NOTIFICATION, savedNotificationVolume, 0)
        } catch (_: Exception) {}
        notificationsMuted = false
    }

    private fun startRecognitionCallkit() {
        // Reconhecimento sem notificação da app, para chamada CallKit.
        if (!isCallkitListen || isSpeaking || isMuted) return
        if (speechRecognizer == null) {
            setupSpeechRecognizer()
            if (speechRecognizer == null) return
        }
        try {
            if (isListening) {
                speechRecognizer?.cancel()
                isListening = false
            }
            speechRecognizer?.startListening(recognizerIntent)
            isListening = true
        } catch (_: Exception) {
            // Reconhecedor destruído/preso (ex.: serviço recriado): recria e tenta uma vez.
            isListening = false
            try { speechRecognizer?.destroy() } catch (_: Exception) {}
            speechRecognizer = null
            setupSpeechRecognizer()
            if (speechRecognizer == null) return
            try {
                speechRecognizer?.startListening(recognizerIntent)
                isListening = true
            } catch (_: Exception) {
                isListening = false
            }
        }
    }

    private fun toggleMute() {
        isMuted = !isMuted
        if (isMuted) {
            stopRecognition()
            } else {
            if (isLiveSession) {
                        startRecognition()
            } else if (isCallkitListen) {
                        startRecognitionCallkit()
            }
        }
        updateNotification(if (isMuted) "Microphone muted" else "Listening for speech")
        publishEvent(mapOf("event" to "muted_changed", "muted" to isMuted))
    }

    /** Muda (silencia) as respostas de voz da IA — independente do mute do microfone. */
    private fun setTtsMuted(muted: Boolean) {
        ttsMuted = muted
        if (muted && isSpeaking) {
            tts?.stop()
            publishEvent(mapOf("event" to "speaking_finished"))
            resumeRecognitionAfterSpeech()
        }
        updateNotification(if (ttsMuted) "AI responses muted" else "AI voice on")
        publishEvent(mapOf("event" to "output_muted_changed", "muted" to ttsMuted))
    }

    private fun interruptResponse() {
        stopSpeaking()
        publishEvent(mapOf("event" to "speaking_finished"))
        resumeRecognitionAfterSpeech()
        updateNotification("Response interrupted")
    }

    private fun startRecognition() {
        if (!isLiveSession || isMuted || isSpeaking) return
        if (speechRecognizer == null) setupSpeechRecognizer()
        if (speechRecognizer == null) {
            isListening = false
            publishEvent(mapOf("event" to "speech_error", "code" to "recognizer_unavailable"))
            return
        }
        try {
            if (isListening) speechRecognizer?.cancel()
            speechRecognizer?.startListening(recognizerIntent)
            isListening = true
            updateNotification("Starting microphone...")
        } catch (firstError: Exception) {
            Log.w("LiveVoiceService", "SpeechRecognizer restart required", firstError)
            isListening = false
            try { speechRecognizer?.destroy() } catch (_: Exception) {}
            speechRecognizer = null
            setupSpeechRecognizer()
            try {
                speechRecognizer?.startListening(recognizerIntent)
                isListening = speechRecognizer != null
                if (!isListening) throw IllegalStateException("SpeechRecognizer unavailable after recreation")
                updateNotification("Starting microphone...")
            } catch (retryError: Exception) {
                isListening = false
                Log.e("LiveVoiceService", "Speech recognition failed after retry", retryError)
                publishEvent(mapOf("event" to "speech_error", "code" to (retryError.message ?: "recognition_start_failed")))
                updateNotification("Speech recognition failed")
            }
        }
    }

    /** Suspende a captura sem pedir resultados finais, evitando que o TTS entre no reconhecimento. */
    private fun pauseRecognitionForSpeech() {
        isSpeaking = true
        if (isListening) {
            try { speechRecognizer?.cancel() } catch (_: Exception) {}
        }
        isListening = false
    }

    /** Retoma apenas o modo que estava activo antes da resposta falada. */
    private fun resumeRecognitionAfterSpeech() {
        isSpeaking = false
        when {
            isCallkitListen && !isMuted -> startRecognitionCallkit()
            isLiveSession && !isMuted -> startRecognition()
            else -> updateNotification("Live voice session")
        }
    }

    private fun stopRecognition() {
        if (!isListening || speechRecognizer == null) return
        try {
            speechRecognizer?.stopListening()
        } catch (_: Exception) {
            // ignore
        }
        isListening = false
    }

    private fun stopSpeaking() {
        tts?.stop()
        isSpeaking = false
        updateNotification("Live voice session")
    }

    private fun isEcho(recognized: String): Boolean {
        if (lastTtsText.isBlank()) return false
        if (System.currentTimeMillis() - lastTtsStartMs > 12000) return false
        val normRec = recognized.trim().lowercase()
        if (normRec.length < 3) return false
        val recWords = normRec.split(Regex("\\W+")).filter { it.length >= 3 }.toSet()
        if (recWords.isEmpty()) return false
        if (lastTtsWords.isEmpty()) return false
        val overlap = recWords.intersect(lastTtsWords).size
        val ratio = overlap.toDouble() / recWords.size
        // Se >60% das palavras reconhecidas estão no TTS, é eco
        if (ratio >= 0.6) return true
        // Fallback substring + bigram
        val normTts = lastTtsText.trim().lowercase()
        if (normTts.contains(normRec) || normRec.contains(normTts.take(40))) return true
        // Se qualquer bigram do reconhecido está no TTS, é eco
        val recBigrams = recWords.windowed(2, 1, true).map { it.joinToString(" ") }.toSet()
        val ttsBigrams = lastTtsWords.windowed(2, 1, true).map { it.joinToString(" ") }.toSet()
        if (recBigrams.intersect(ttsBigrams).isNotEmpty()) return true
        return false
    }

    private fun speakText(text: String) {
        if (tts == null) return
        if (text.isBlank()) return

        if (VoiceMicrophoneConfigBridge.isEnabled(applicationContext)) {
            VoiceMicrophoneConfigBridge.setOwner(applicationContext, MicrophoneOwner.kali.name)
        }

        // Respostas em mute: não emite áudio, mas mantém o estado/UI consistentes.
        if (ttsMuted) {
            lastTtsText = text
            lastTtsStartMs = System.currentTimeMillis()
            publishEvent(mapOf("event" to "speaking_started"))
            Handler(Looper.getMainLooper()).postDelayed({
                isSpeaking = false
                publishEvent(mapOf("event" to "speaking_finished"))
                if (VoiceMicrophoneConfigBridge.isEnabled(applicationContext)) {
                    VoiceMicrophoneConfigBridge.setOwner(applicationContext, MicrophoneOwner.none.name)
                }
            }, 900L)
            return
        }
        lastTtsText = text
        lastTtsWords = text.lowercase().split(Regex("\\W+")).filter { it.length >= 3 }.toSet()
        lastTtsStartMs = System.currentTimeMillis()
        ttsGraceEndMs = lastTtsStartMs + 1200 // 1.2s de graça
        // Half-duplex: fecha a captura antes de reproduzir a resposta.
        pauseRecognitionForSpeech()
        val params = Bundle().apply {
            putString(TextToSpeech.Engine.KEY_PARAM_UTTERANCE_ID, "live_voice_response")
            putString(TextToSpeech.Engine.KEY_PARAM_STREAM, "3")
            // 0.7 — voz a 70% para não interferir com o mic (eco)
            putFloat(TextToSpeech.Engine.KEY_PARAM_VOLUME, 0.7f)
            putFloat(TextToSpeech.Engine.KEY_PARAM_PAN, 0f)
        }
        val speakResult = tts?.speak(text, TextToSpeech.QUEUE_FLUSH, params, "live_voice_response")
        if (speakResult == TextToSpeech.ERROR) {
            Log.e("LiveVoiceService", "TextToSpeech rejected the utterance")
            publishEvent(mapOf("event" to "speech_error", "code" to "tts_start_failed"))
            publishEvent(mapOf("event" to "speaking_finished"))
            if (VoiceMicrophoneConfigBridge.isEnabled(applicationContext)) {
                VoiceMicrophoneConfigBridge.setOwner(applicationContext, MicrophoneOwner.none.name)
            }
            resumeRecognitionAfterSpeech()
            return
        }
        // Volume de media moderado (70%) durante a fala da IA (não mexe em ringtone/alarme)
        try {
            val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            val current = audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)
            val max = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
            if (current < max * 0.7) {
                audioManager.setStreamVolume(
                    AudioManager.STREAM_MUSIC,
                    (max * 0.7).toInt().coerceAtLeast(current),
                    0
                )
            }
        } catch (_: Exception) {}

    }

    private fun buildNotification(content: String): Notification {
        val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }

        val stopIntent = Intent(this, LiveVoiceService::class.java).apply { action = ACTION_STOP_SESSION }
        val muteIntent = Intent(this, LiveVoiceService::class.java).apply { action = ACTION_TOGGLE_MUTE }
        val interruptIntent = Intent(this, LiveVoiceService::class.java).apply { action = ACTION_INTERRUPT_RESPONSE }
        val contentIntent = Intent(this, MainActivity::class.java).apply { flags = Intent.FLAG_ACTIVITY_SINGLE_TOP }

        val stopPending = PendingIntent.getService(this, 1001, stopIntent, pendingFlags)
        val mutePending = PendingIntent.getService(this, 1002, muteIntent, pendingFlags)
        val interruptPending = PendingIntent.getService(this, 1003, interruptIntent, pendingFlags)
        val mainPending = PendingIntent.getActivity(this, 1004, contentIntent, pendingFlags)

        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("PrivateAgent Live")
            .setContentText(content)
            .setContentIntent(mainPending)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .addAction(NotificationCompat.Action(
                0,
                if (isMuted) "Unmute" else "Mute",
                mutePending,
            ))
            .addAction(NotificationCompat.Action(
                0,
                "End",
                stopPending,
            ))
            .addAction(NotificationCompat.Action(
                0,
                "Interrupt",
                interruptPending,
            ))

        return builder.build()
    }

    private fun updateNotification(content: String) {
        val notification = buildNotification(content)
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(NOTIFICATION_ID, notification)
    }

    override fun onInit(status: Int) {
        if (status == TextToSpeech.SUCCESS) {
            tts?.language = Locale.getDefault()
            tts?.setSpeechRate(0.95f)
            tts?.setPitch(1.0f)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                try {
                    val attrs = AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                    tts?.setAudioAttributes(attrs)
                } catch (_: Exception) {}
            }
            tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String?) {
                    isSpeaking = true
                    if (VoiceMicrophoneConfigBridge.isEnabled(applicationContext)) {
                        VoiceMicrophoneConfigBridge.setOwner(applicationContext, MicrophoneOwner.kali.name)
                    }
                    // O reconhecimento permanece suspenso durante toda a reprodução TTS.
                    publishEvent(mapOf("event" to "speaking_started"))
                    updateNotification("Speaking response")
                }

                override fun onDone(utteranceId: String?) {
                    publishEvent(mapOf("event" to "speaking_finished"))
                    if (VoiceMicrophoneConfigBridge.isEnabled(applicationContext)) {
                        VoiceMicrophoneConfigBridge.setOwner(applicationContext, MicrophoneOwner.none.name)
                    }
                    resumeRecognitionAfterSpeech()
                }

                override fun onError(utteranceId: String?) {
                    publishEvent(mapOf("event" to "speaking_finished"))
                    if (VoiceMicrophoneConfigBridge.isEnabled(applicationContext)) {
                        VoiceMicrophoneConfigBridge.setOwner(applicationContext, MicrophoneOwner.none.name)
                    }
                    resumeRecognitionAfterSpeech()
                }
            })
        }
    }

    override fun onReadyForSpeech(params: Bundle?) {
        if (!isSpeaking && (isLiveSession || isCallkitListen)) {
            publishEvent(mapOf("event" to "microphone_ready"))
            updateNotification("Listening...")
        }
    }

    override fun onBeginningOfSpeech() {
        publishEvent(mapOf("event" to "speech_partial", "text" to ""))
    }

    override fun onRmsChanged(rmsdB: Float) {
        lastRmsDb = rmsdB
    }

    override fun onBufferReceived(buffer: ByteArray?) {}

    override fun onEndOfSpeech() {
        // Para chamada contínua, mantém isListening true — vai reiniciar em onResults
        if (isCallkitListen || isLiveSession) {
            // Mantém ativo
        } else {
            isListening = false
        }
    }

    override fun onError(error: Int) {
        // cancel() é esperado quando suspendemos o microfone para o TTS.
        if (isSpeaking) {
            isListening = false
            return
        }
        if (pendingStopAfterResult) {
            // Largou e o reconhecedor terminou por erro (ex.: stopListening -> onError).
            // Mesmo teardown do onResults, sem restart.
            pendingStopAfterResult = false
            // Resgate: se houve fala nos últimos 10 s mas o recognizer não devolveu
            // onResults, publica a última transcrição para não perder o pedido.
            val held = holdToTalkBestText
            if (held.isNotBlank() &&
                System.currentTimeMillis() - holdToTalkBestAt < 10_000L) {
                publishEvent(mapOf("event" to "speech_final", "text" to held))
            }
            holdToTalkBestText = ""
            holdToTalkBestAt = 0L
            isCallkitListen = false
            isListening = false
            stopDummyMic()
            unrouteBluetooth()
            restoreNotificationStream()
            try { stopForeground(true) } catch (_: Exception) {}
            return
        }
        if (isCallkitListen) {
            // Timeout silêncio (6/7) são normais — reinício imediato silencioso
            isListening = false
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                if (isCallkitListen && !isListening && !pendingStopAfterResult) {
                    try {
                        speechRecognizer?.startListening(recognizerIntent)
                        isListening = true
                    } catch (_: Exception) {}
                }
            }, 200)
            return
        }
        publishEvent(mapOf("event" to "speech_error", "code" to error))
        if (isLiveSession && !isMuted) {
            isListening = false
            startRecognition()
            return
        }
        isListening = false
    }

    override fun onResults(results: Bundle?) {
        // Descarta qualquer resultado atrasado recebido depois de iniciar o TTS.
        if (isSpeaking) {
            isListening = false
            return
        }
        val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
        var wasEcho = false
        if (!matches.isNullOrEmpty()) {
            val text = matches[0]
            // Filtro eco durante TTS
            if (fullDuplexEnabled && isSpeaking &&
                (System.currentTimeMillis() < ttsGraceEndMs || isEcho(text) || lastRmsDb < 1.5f)) {
                wasEcho = true
            } else if (fullDuplexEnabled && isEcho(text)) {
                wasEcho = true
            }
            // Hold-to-talk: enquanto o utilizador segura (extra RB), não
            // publica resultados finais — só ao largar (stopSingleListen) o
            // reconhecedor entrega o onResults e aí sim sai para a IA.
            if (!wasEcho && !(isCallkitListen && holdToTalk)) {
                publishEvent(mapOf("event" to "speech_final", "text" to text))
            }
        }
        if (pendingStopAfterResult) {
            // Largou o mic: o texto já saiu (se houver). Agora sim faz teardown,
            // mas SEM stopSelf — destruir o serviço aqui perdia o reconhecedor
            // para o próximo toque (submit "vermelho sem transcrição").
            pendingStopAfterResult = false
            isCallkitListen = false
            isListening = false
            holdToTalkBestText = ""
            holdToTalkBestAt = 0L
            stopDummyMic()
            unrouteBluetooth()
            restoreNotificationStream()
            try { stopForeground(true) } catch (_: Exception) {}
            return
        }
        if (isCallkitListen) {
            // Reconector APENAS se o recognizer terminou mesmo (results encerram sessão)
            // Restart único e silencioso — é o mínimo necessário pois onResults encerra o stream
            isListening = false
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                if (isCallkitListen && !isListening && !pendingStopAfterResult) {
                    try {
                        speechRecognizer?.startListening(recognizerIntent)
                        isListening = true
                    } catch (_: Exception) {}
                }
            }, 200)
            return
        }
        if (isLiveSession && !isMuted && !isSpeaking) {
            isListening = false
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                if (isLiveSession && !isMuted && !isListening) {
                    try {
                        speechRecognizer?.startListening(recognizerIntent)
                        isListening = true
                    } catch (_: Exception) {}
                }
            }, 200)
            return
        }
        isListening = false
    }

    override fun onPartialResults(partialResults: Bundle?) {
        // Não aceitar barge-in automático: a voz de saída nunca deve virar entrada.
        if (isSpeaking) return
        val matches = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
        if (!matches.isNullOrEmpty()) {
            val text = matches[0]
            // Enquanto TTS fala: ignora tudo nos 2.5s iniciais, depois só barge-in com volume alto e não-eco
                // A interrupção por voz foi desactivada: só o botão de interrupção pode parar o TTS.
// Hold-to-talk: guarda a transcrição mais recente/completa para
            // poder publicá-la se o onError chegar em vez do onResults.
            if (isCallkitListen && holdToTalk && !isEcho(text)) {
                holdToTalkBestText = text
                holdToTalkBestAt = System.currentTimeMillis()
            }
            publishEvent(mapOf("event" to "speech_partial", "text" to text))
        }
    }

    override fun onEvent(eventType: Int, params: Bundle?) {}
}
