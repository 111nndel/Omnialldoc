package ai.artofficecraft.artofficecraft_mobile

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executor

private const val CREATE_DOCUMENT = 31971
internal const val MAX_DJVU_BYTES = 256L * 1024 * 1024
internal const val MAX_DOCUMENT_BYTES = 64L * 1024 * 1024

/** Android URI grants only. Format selection and editor navigation live in Dart. */
class IncomingDocuments(private val activity: Activity, messenger: BinaryMessenger, private val worker: Executor) {
    private val channel = MethodChannel(messenger, "artofficecraft/incoming_documents")
    private val pending = ArrayDeque<Pair<Uri, String?>>()
    private var closed = false
    private var creating: MethodChannel.Result? = null
    private val shares = SharedDocuments(activity)

    init {
        worker.execute { shares.clean() }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "openUri" -> {
                    val uri = Uri.parse(requireNotNull(call.argument<String>("uri")))
                    read(uri, null, result, retainGrant = true)
                }
                "shareDirectory" -> worker.execute {
                    val directory = runCatching { shares.directory() }.getOrNull()
                    activity.runOnUiThread {
                        if (closed || directory == null) {
                            result.error("SHARE", "Cannot prepare share directory", null)
                        } else {
                            result.success(directory)
                        }
                    }
                }
                "shareFile" -> {
                    val path = call.argument<String>("path")
                    val mime = call.argument<String>("mime")
                    worker.execute {
                        val chooser = runCatching {
                            shares.chooser(requireNotNull(path), requireNotNull(mime))
                        }.getOrNull()
                        activity.runOnUiThread {
                            try {
                                check(!closed && !activity.isFinishing && !activity.isDestroyed)
                                activity.startActivity(requireNotNull(chooser))
                                result.success(null)
                            } catch (_: Exception) {
                                result.error("SHARE", "Cannot open the share sheet", null)
                            }
                        }
                    }
                }
                "createUri" -> {
                    if (creating != null) {
                        result.error("BUSY", "Picker already open", null)
                    } else {
                        creating = result
                        try {
                            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = call.argument<String>("mime")
                                putExtra(Intent.EXTRA_TITLE, call.argument<String>("name"))
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                            }
                            activity.startActivityForResult(intent, CREATE_DOCUMENT)
                        } catch (_: Exception) {
                            creating = null
                            result.error("CREATE", "Cannot open file picker", null)
                        }
                    }
                }
                "displayName" -> {
                    val uri = Uri.parse(requireNotNull(call.argument<String>("uri")))
                    worker.execute {
                        val name = runCatching {
                            activity.contentResolver.query(
                                uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null
                            )?.use { cursor ->
                                if (cursor.moveToFirst()) cursor.getString(0) else null
                            }
                        }.getOrNull()
                        activity.runOnUiThread { if (!closed) result.success(name) }
                    }
                }
                "replaceUri" -> {
                    val uri = Uri.parse(requireNotNull(call.argument<String>("uri")))
                    val path = requireNotNull(call.argument<String>("path"))
                    val expected = call.argument<String>("expected")
                    worker.execute {
                        try {
                            replace(uri, File(path), expected)
                            activity.runOnUiThread { result.success(null) }
                        } catch (_: Exception) {
                            activity.runOnUiThread { result.error("WRITE", "Document changed or access denied", null) }
                        }
                    }
                }
                "take" -> {
                    val item = pending.removeFirstOrNull()
                    if (item == null) result.success(null)
                    else read(item.first, item.second, result)
                }
                "release" -> {
                    val path = call.argument<String>("path")
                    val file = path?.let { File(it) }
                    if (file != null && file.parentFile?.canonicalFile == activity.cacheDir.canonicalFile && file.name.startsWith("incoming-")) file.delete()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    @Suppress("DEPRECATION")
    fun accept(intent: Intent?) {
        val uri: Uri? = try {
            when (intent?.action) {
                Intent.ACTION_VIEW -> intent.data
                Intent.ACTION_SEND -> intent.getParcelableExtra<android.os.Parcelable>(Intent.EXTRA_STREAM) as? Uri
                else -> null
            }
        } catch (_: Exception) {
            channel.invokeMethod("error", "Invalid incoming document URI")
            return
        }
        if (uri == null) return
        if (pending.size >= 8) {
            channel.invokeMethod("error", "Incoming document queue is full")
            return
        }
        if (intent?.action == Intent.ACTION_VIEW && uri.scheme == "content") retain(uri)
        pending.addLast(uri to intent?.type)
        channel.invokeMethod("available", null)
    }

    private fun read(uri: Uri, type: String?, result: MethodChannel.Result, retainGrant: Boolean = false) {
        worker.execute {
            try {
                if (retainGrant) retain(uri)
                copyAndDeliver(uri, type, result)
            } catch (_: Exception) {
                activity.runOnUiThread {
                    if (!closed) result.error("INCOMING_FILE", "Cannot read this document", null)
                }
            }
        }
    }

    // One bounded pass for both import and conflict detection. The provider
    // may omit or under-report SIZE, so always enforce the limit while reading.
    private fun stage(uri: Uri, target: File, limit: Long, hash: Boolean): String? {
        val digest = if (hash) MessageDigest.getInstance("SHA-256") else null
        requireNotNull(activity.contentResolver.openInputStream(uri)).use { input ->
            target.outputStream().use { output ->
                val buffer = ByteArray(65536)
                var total = 0L
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    total += count
                    require(total <= limit) { "Document too large" }
                    digest?.update(buffer, 0, count)
                    output.write(buffer, 0, count)
                }
                require(total > 0) { "Empty document" }
            }
        }
        return digest?.digest()?.toHexString()
    }

    private fun copyAndDeliver(uri: Uri, suppliedType: String?, result: MethodChannel.Result) {
        require(uri.scheme == "content" || uri.scheme == "file") { "Only local documents are supported" }
        if (uri.scheme == "file") {
            val source = File(requireNotNull(uri.path)).canonicalFile
            val privateRoot = File(activity.applicationInfo.dataDir).canonicalPath + File.separator
            require(!source.path.startsWith(privateRoot)) { "Private paths cannot be imported" }
        }
        val resolver = activity.contentResolver
        var reportedSize = 0L
        var name = uri.lastPathSegment ?: "Document"
        if (uri.scheme == "content") resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val title = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (title >= 0 && !cursor.isNull(title)) name = cursor.getString(title)
                val size = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (size >= 0 && !cursor.isNull(size)) reportedSize = cursor.getLong(size)
            }
        }
        val type = suppliedType ?: resolver.getType(uri)
        val djvu = name.trim().substringAfterLast('.', "").lowercase() in setOf("djvu", "djv") ||
            type?.substringBefore(';')?.trim()?.lowercase() in setOf(
                "image/vnd.djvu", "image/x-djvu", "image/x.djvu",
                "application/djvu", "application/x-djvu", "application/vnd.djvu"
            )
        val limit = if (djvu) MAX_DJVU_BYTES else MAX_DOCUMENT_BYTES
        require(reportedSize <= limit) { "Document too large" }
        val writable = !djvu && uri.scheme == "content" && activity.checkUriPermission(
            uri, android.os.Process.myPid(), android.os.Process.myUid(),
            Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        ) == PackageManager.PERMISSION_GRANTED
        val file = File.createTempFile("incoming-", ".tmp", activity.cacheDir)
        val digest = try {
            stage(uri, file, limit, hash = writable)
        } catch (error: Exception) {
            file.delete()
            throw error
        }
        activity.runOnUiThread {
            if (closed) file.delete()
            else result.success(mapOf(
                "path" to file.absolutePath, "name" to name.take(255), "mime" to type,
                "uri" to uri.toString(), "writable" to writable, "digest" to digest
            ))
        }
    }

    private fun retain(uri: Uri) {
        try {
            activity.contentResolver.takePersistableUriPermission(uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        } catch (_: SecurityException) {
            // Some providers only grant temporary read access.
        }
    }

    fun created(request: Int, resultCode: Int, data: Intent?): Boolean {
        if (request != CREATE_DOCUMENT) return false
        val callback = creating ?: return true
        creating = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) callback.success(null)
        else {
            retain(uri)
            callback.success(uri.toString())
        }
        return true
    }

    private fun replace(uri: Uri, source: File, expected: String?) {
        require(uri.scheme == "content" && source.isFile && source.length() in 1..MAX_DOCUMENT_BYTES)
        val resolver = activity.contentResolver
        val backup = File.createTempFile("previous-", ".tmp", activity.cacheDir)
        try {
            if (expected != null) {
                require(stage(uri, backup, MAX_DOCUMENT_BYTES, hash = true) == expected)
            }
            // SAF has no provider-independent atomic rename. Keep the prior
            // bytes until the output stream closes, including on short writes.
            var opened = false
            try {
                requireNotNull(resolver.openOutputStream(uri, "wt")).use { out ->
                    opened = true
                    source.inputStream().use { it.copyTo(out, 65536) }
                }
            } catch (e: Exception) {
                if (opened && backup.length() > 0) runCatching {
                    requireNotNull(resolver.openOutputStream(uri, "wt")).use { out ->
                        backup.inputStream().use { it.copyTo(out, 65536) }
                    }
                }
                throw e
            }
        } finally {
            backup.delete()
        }
    }

    fun close() {
        closed = true
        channel.setMethodCallHandler(null)
        pending.clear()
    }
}
