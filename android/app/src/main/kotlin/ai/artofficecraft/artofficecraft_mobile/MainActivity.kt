package ai.artofficecraft.artofficecraft_mobile

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.PersistableBundle
import android.os.StatFs
import android.system.ErrnoException
import android.system.OsConstants
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.util.concurrent.Executors

/** Android system handoffs for local files, clipboard, updates and capture. */
class MainActivity : FlutterActivity() {
    private val workspaceChannel = "artofficecraft/workspace"
    private val clipboardChannel = "artofficecraft/grid_clipboard"
    private val worker = Executors.newSingleThreadExecutor()
    private var incomingDocuments: IncomingDocuments? = null
    private var appUpdates: AppUpdates? = null
    private var capture: CapturePlatform? = null
    private var pdf: PdfPlatform? = null
    private var camera: DocumentCamera? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        pdf = PdfPlatform(this, messenger, worker)
        incomingDocuments = IncomingDocuments(this, messenger, worker).also { it.accept(intent) }
        appUpdates = AppUpdates(this, messenger, worker)
        capture = CapturePlatform(this, messenger, worker)
        camera = DocumentCamera(this, messenger).also {
            flutterEngine.platformViewsController.registry.registerViewFactory("omni/document-camera", it)
        }
        val modelArchives = OfflineModelArchive(this)
        MethodChannel(
            messenger, workspaceChannel, StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "directory" -> {
                        modelArchives.collectInactive()
                        result.success(File(filesDir, "workspace").absolutePath)
                    }
                    "installModelPack" -> result.success(
                        modelArchives.install(requireNotNull(call.argument<String>("path")))
                    )
                    "restoreBundledModel" -> {
                        modelArchives.restore(requireNotNull(call.argument<String>("id")))
                        result.success(null)
                    }
                    "unpackModels" -> {
                        unpackModels(
                            requireNotNull(call.argument<String>("cache")),
                            requireNotNull(call.argument<List<Map<String, Any>>>("files")),
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                if (call.method == "unpackModels" && error.isOutOfSpace()) {
                    result.error("MODEL_NO_SPACE", "Not enough storage for the offline models", null)
                } else {
                    result.error("WORKSPACE_UNAVAILABLE", "Cannot prepare private workspace", null)
                }
            }
        }

        MethodChannel(messenger, clipboardChannel)
            .setMethodCallHandler { call, result ->
                try {
                    val manager = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    when (call.method) {
                        "write" -> {
                            val text = call.argument<String>("text")
                            val token = call.argument<String>("token")
                            require(text != null && text.length <= 256 * 1024 &&
                                token != null && token.matches(Regex("[0-9a-f]{32}"))) { "Invalid clipboard data" }
                            val clip = ClipData.newPlainText("Omnialldoc", text)
                            clip.description.extras = PersistableBundle().apply { putString("ai.artofficecraft.gridToken", token) }
                            manager.setPrimaryClip(clip)
                            result.success(null)
                        }
                        "read" -> {
                            val clip = manager.primaryClip
                            val text = if (clip != null && clip.itemCount > 0) clip.getItemAt(0).text?.toString() else null
                            if (text == null) result.success(null)
                            else {
                                require(text.length <= 256 * 1024) { "Clipboard text too large" }
                                val token = clip?.description?.extras?.getString("ai.artofficecraft.gridToken")
                                result.success(mapOf("text" to text, "token" to token))
                            }
                        }
                        else -> result.notImplemented()
                    }
                } catch (_: Exception) {
                    result.error("CLIPBOARD_UNAVAILABLE", "Cannot access Android clipboard", null)
                }
            }
    }

    private fun unpackModels(cache: String, files: List<Map<String, Any>>) {
        require(cache.matches(Regex("[a-z0-9][a-z0-9-]*")))
        val modelAsset = Regex("assets/(ocr/models|dictation/gigaam)/[a-zA-Z0-9][a-zA-Z0-9._-]*")
        val directory = File(filesDir, "workspace/$cache")
        check(directory.isDirectory || directory.mkdirs())
        for (file in files) {
            val asset = file["asset"] as String
            val size = (file["size"] as Number).toLong()
            val expected = file["sha256"] as String
            require(asset.matches(modelAsset))
            require(size > 0 && expected.matches(Regex("[0-9a-f]{64}")))
            val name = asset.substringAfterLast('/')
            val target = File(directory, name)
            if (target.isFile && target.length() == size &&
                target.sha256() == expected) continue
            if (StatFs(directory.absolutePath).availableBytes < size) throw ModelStorageFull()
            val temporary = File.createTempFile(name, ".pending", directory)
            try {
                assets.open("flutter_assets/$asset").copyVerified(temporary, size, expected)
                check(temporary.renameTo(target))
            } finally {
                temporary.delete()
            }
        }
    }

    private class ModelStorageFull : java.io.IOException()

    private fun Exception.isOutOfSpace(): Boolean = generateSequence<Throwable>(this) { it.cause }
        .any {
            it is ModelStorageFull || (it is ErrnoException && it.errno == OsConstants.ENOSPC) ||
                (it is java.io.IOException && it.message?.contains("ENOSPC") == true)
        }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        camera?.permissionResult(requestCode, grantResults)
    }

    @Deprecated("Delegates the existing Android activity result contract")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (pdf?.picked(requestCode, resultCode, data) == true) return
        if (incomingDocuments?.created(requestCode, resultCode, data) != true) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        incomingDocuments?.accept(intent)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        for (name in listOf(workspaceChannel, clipboardChannel)) {
            MethodChannel(messenger, name).setMethodCallHandler(null)
        }
        pdf?.close()
        pdf = null
        incomingDocuments?.close()
        incomingDocuments = null
        appUpdates?.close()
        appUpdates = null
        capture?.close()
        capture = null
        camera?.close()
        camera = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onStop() {
        pdf?.stop()
        super.onStop()
    }

    override fun onDestroy() {
        super.onDestroy()
        worker.shutdown()
    }
}
