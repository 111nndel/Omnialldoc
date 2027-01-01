package ai.artofficecraft.artofficecraft_mobile

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import androidx.core.content.FileProvider
import java.io.File

class SharedDocumentProvider : FileProvider()

/** Only per-share snapshots are exposed. A recipient may open the URI after
 * the chooser returns, so don't remove the file as soon as the app resumes. */
internal class SharedDocuments(private val activity: Activity) {
    private val root = File(activity.cacheDir, "outgoing-documents")

    fun clean() {
        val cutoff = System.currentTimeMillis() - 24L * 60 * 60 * 1000
        root.listFiles()?.forEach { folder ->
            if (folder.name.startsWith("copy-") && folder.lastModified() < cutoff) {
                folder.deleteRecursively()
            }
        }
    }

    fun directory(): String {
        clean()
        check(root.isDirectory || root.mkdirs())
        return root.canonicalPath
    }

    fun chooser(path: String, mime: String): Intent {
        val file = File(path).canonicalFile
        val folder = requireNotNull(file.parentFile)
        require(folder.parentFile == root.canonicalFile && folder.name.startsWith("copy-"))
        val limit = if (file.extension.equals("djvu", ignoreCase = true)) MAX_DJVU_BYTES else MAX_DOCUMENT_BYTES
        require(file.isFile && file.length() in 1L..limit)
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.documents", file)
        val send = Intent(Intent.ACTION_SEND).apply {
            type = mime
            putExtra(Intent.EXTRA_STREAM, uri)
            clipData = ClipData.newRawUri(file.name, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return Intent.createChooser(send, null)
    }
}
