package ai.artofficecraft.artofficecraft_mobile

import android.app.Activity
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor

/** Short-lived Android services. No identity path, URI grant or text is persisted. */
internal class PdfPlatform(
    private val activity: Activity,
    messenger: BinaryMessenger,
    private val worker: Executor,
) {
    private val channel = MethodChannel(messenger, "omni/pdf")
    private val main = Handler(Looper.getMainLooper())
    private var picker: MethodChannel.Result? = null
    private var reply: MethodChannel.Result? = null
    private var engine: TextToSpeech? = null
    private var generation = 0
    private val pickCode = 21962
    private val maxBytes = 1024 * 1024

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "identity" -> pick(result)
                "read" -> read(call.argument<String>("language"), call.argument<String>("text"), result)
                "stop" -> {
                    stop()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun pick(result: MethodChannel.Result) {
        if (picker != null) {
            result.error("busy", "Picker already open", null)
            return
        }
        picker = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
            }
            activity.startActivityForResult(intent, pickCode)
        } catch (_: Exception) {
            picker = null
            result.error("identity", "Picker unavailable", null)
        }
    }

    fun picked(code: Int, status: Int, data: Intent?): Boolean {
        if (code != pickCode) return false
        val result = picker ?: return true
        val uri = data?.data
        if (status != Activity.RESULT_OK || uri == null) {
            picker = null
            result.success(null)
            return true
        }
        worker.execute {
            val buffer = ByteArray(maxBytes + 1)
            val bytes = try {
                require(uri.scheme == "content")
                activity.contentResolver.openInputStream(uri)!!.use { input ->
                    var count = 0
                    while (count <= maxBytes) {
                        val n = input.read(buffer, count, buffer.size - count)
                        if (n < 0) break
                        require(n > 0)
                        count += n
                    }
                    require(count in 1..maxBytes)
                    buffer.copyOf(count)
                }
            } catch (_: Exception) {
                null
            } finally {
                buffer.fill(0)
            }
            main.post {
                try {
                    if (picker === result) {
                        picker = null
                        if (bytes == null) result.error("identity", "Invalid signing identity", null)
                        else result.success(bytes)
                    }
                } finally {
                    bytes?.fill(0)
                }
            }
        }
        return true
    }

    private fun read(language: String?, text: String?, result: MethodChannel.Result) {
        stop()
        if ((language != "ru" && language != "en") || text.isNullOrBlank() || text.length > 65536) {
            result.success(false)
            return
        }
        val run = generation
        reply = result
        try {
            engine = TextToSpeech(activity.applicationContext) { status ->
                main.post {
                    if (run != generation) return@post
                    val tts = engine
                    if (status != TextToSpeech.SUCCESS || tts == null) {
                        stop(false)
                    } else {
                        try {
                            speak(tts, run, language, text)
                        } catch (_: Exception) {
                            stop(false)
                        }
                    }
                }
            }
        } catch (_: Exception) {
            stop(false)
        }
    }

    private fun speak(tts: TextToSpeech, run: Int, language: String, text: String) {
        val voice = tts.voices?.filter {
            it.locale.language == language && !it.isNetworkConnectionRequired &&
                TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in it.features.orEmpty()
        }?.maxByOrNull { it.quality }
        if (voice == null || tts.setVoice(voice) != TextToSpeech.SUCCESS ||
            tts.voice?.name != voice.name || tts.voice?.isNetworkConnectionRequired != false
        ) {
            stop(false)
            return
        }
        val limit = minOf(3000, TextToSpeech.getMaxSpeechInputLength() - 1)
        require(limit >= 2)
        var at = 0
        fun next() {
            if (run != generation) return
            while (at < text.length && text[at].isWhitespace()) at++
            if (at == text.length) {
                stop(true)
                return
            }
            var end = minOf(at + limit, text.length)
            if (end < text.length) {
                if (text[end - 1].isHighSurrogate()) end--
                val space = text.lastIndexOfAny(charArrayOf(' ', '\n', '\t'), end - 1)
                if (space > at + limit / 2) end = space
            }
            val chunk = text.substring(at, end)
            at = end
            val sent = runCatching {
                tts.speak(chunk, TextToSpeech.QUEUE_ADD, null, "$run:$at")
            }.getOrNull()
            if (sent != TextToSpeech.SUCCESS) stop(false)
        }
        val listener = object : UtteranceProgressListener() {
            override fun onStart(id: String?) = Unit
            override fun onDone(id: String?) {
                main.post { if (id == "$run:$at") next() }
            }
            @Deprecated("Required by Android")
            override fun onError(id: String?) {
                main.post { if (run == generation) stop(false) }
            }
            override fun onStop(id: String?, interrupted: Boolean) {
                main.post { if (run == generation) stop() }
            }
        }
        if (tts.setOnUtteranceProgressListener(listener) == TextToSpeech.SUCCESS) next()
        else stop(false)
    }

    fun stop(completed: Boolean? = null) {
        generation++
        val tts = engine
        engine = null
        runCatching { tts?.stop() }
        runCatching { tts?.shutdown() }
        reply?.success(completed)
        reply = null
    }

    fun close() {
        channel.setMethodCallHandler(null)
        picker?.success(null)
        picker = null
        stop()
    }
}
