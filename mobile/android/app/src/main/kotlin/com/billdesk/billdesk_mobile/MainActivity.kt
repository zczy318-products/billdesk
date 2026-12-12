package com.billdesk.billdesk_mobile

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Parcelable
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val INTAKE_CHANNEL = "billdesk/intake"
        private const val MAX_FILE_BYTES = 20 * 1024 * 1024
        private const val MAX_ATTACHMENT_COUNT = 20
        private const val MAX_TRANSCODE_DIMENSION = 4096
    }

    private var intakeChannel: MethodChannel? = null
    private val ioExecutor = Executors.newSingleThreadExecutor()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, INTAKE_CHANNEL)
        intakeChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "drainIncomingFiles" -> {
                    ioExecutor.execute {
                        val items = drainIncomingFiles()
                        runOnUiThread { result.success(items) }
                    }
                }
                "acknowledgeIncomingFile" -> {
                    val id = call.arguments as? String
                    if (id.isNullOrEmpty()) {
                        result.error("INVALID_ARGS", "Missing item id", null)
                        return@setMethodCallHandler
                    }
                    ioExecutor.execute {
                        val removed = acknowledgeIncomingFile(id)
                        runOnUiThread { result.success(removed) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        intakeChannel = null
        ioExecutor.shutdown()
        super.onDestroy()
    }

    private fun inboxDir(): File {
        val dir = File(filesDir, "billdesk_incoming")
        if (!dir.exists()) {
            dir.mkdirs()
        }
        return dir
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.action ?: return
        if (action == Intent.ACTION_VIEW && intent.data?.scheme == "com.billdesk.qingzhang") {
            return
        }
        if (action != Intent.ACTION_SEND &&
            action != Intent.ACTION_SEND_MULTIPLE &&
            action != Intent.ACTION_VIEW
        ) {
            return
        }

        val uris = extractUris(intent, action)
        if (uris.isEmpty()) return

        val sourceKind = if (action == Intent.ACTION_VIEW) "open_in" else "android_share"
        val boundedUris = uris.take(MAX_ATTACHMENT_COUNT)
        val overflowCount = (uris.size - boundedUris.size).coerceAtLeast(0)

        ioExecutor.execute {
            var staged = 0
            for ((index, uri) in boundedUris.withIndex()) {
                if (stageUri(uri, index, sourceKind)) {
                    staged += 1
                }
            }
            if (overflowCount > 0) {
                stageError(
                    name = "批量分享",
                    source = sourceKind,
                    error = "单次最多接收 $MAX_ATTACHMENT_COUNT 份单据，已跳过其余 $overflowCount 份"
                )
                staged += 1
            }
            if (staged > 0) {
                runOnUiThread {
                    intakeChannel?.invokeMethod("onIncomingFiles", null)
                }
            }
        }
    }

    private fun extractUris(intent: Intent, action: String): List<Uri> {
        val result = LinkedHashSet<Uri>()
        when (action) {
            Intent.ACTION_SEND -> {
                val streamUri = parcelableExtra<Uri>(intent, Intent.EXTRA_STREAM)
                if (streamUri != null) result.add(streamUri)
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                val streamUris = parcelableArrayListExtra<Uri>(intent, Intent.EXTRA_STREAM)
                if (streamUris != null) result.addAll(streamUris)
            }
            Intent.ACTION_VIEW -> {
                intent.data?.let { result.add(it) }
            }
        }
        val clip = intent.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i)?.uri?.let { result.add(it) }
            }
        }
        return result.toList()
    }

    @Suppress("DEPRECATION")
    private inline fun <reified T : Parcelable> parcelableExtra(intent: Intent, key: String): T? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(key, T::class.java)
        } else {
            intent.getParcelableExtra(key) as? T
        }
    }

    @Suppress("DEPRECATION")
    private inline fun <reified T : Parcelable> parcelableArrayListExtra(intent: Intent, key: String): ArrayList<T>? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableArrayListExtra(key, T::class.java)
        } else {
            intent.getParcelableArrayListExtra(key)
        }
    }

    private fun stageUri(uri: Uri, index: Int, sourceKind: String): Boolean {
        val originalName = resolveDisplayName(uri) ?: "外部单据-${index + 1}"
        val id = UUID.randomUUID().toString().lowercase(Locale.US)
        val itemDir = File(inboxDir(), id)
        if (!itemDir.mkdirs()) return false

        val rawTemp = File(itemDir, ".raw.tmp")
        try {
            val totalBytes = copyUriWithLimit(uri, rawTemp)
            if (totalBytes < 0) {
                rawTemp.delete()
                writeErrorMetadata(id, originalName, sourceKind, "$originalName 超过 20 MB 限制", itemDir)
                return true
            }
            if (totalBytes == 0L) {
                rawTemp.delete()
                writeErrorMetadata(id, originalName, sourceKind, "$originalName 为空文件", itemDir)
                return true
            }

            val header = readHeader(rawTemp, 16)
            val detected = detectSupportedFormat(header)
            val finalKind: String
            val finalExt: String
            val payloadName: String
            val finalSize: Long

            if (detected != null) {
                finalKind = detected.first
                finalExt = detected.second
                payloadName = "payload.$finalExt"
                val payloadFile = File(itemDir, payloadName)
                if (!rawTemp.renameTo(payloadFile)) {
                    rawTemp.copyTo(payloadFile, overwrite = true)
                    rawTemp.delete()
                }
                finalSize = totalBytes
            } else {
                val transcoded = File(itemDir, ".payload.jpg.tmp")
                val encodedSize = transcodeImageToJpeg(rawTemp, transcoded)
                rawTemp.delete()
                if (encodedSize == null || encodedSize <= 0L) {
                    transcoded.delete()
                    writeErrorMetadata(id, originalName, sourceKind, "$originalName 不是支持的 PDF 或图片格式", itemDir)
                    return true
                }
                if (encodedSize > MAX_FILE_BYTES) {
                    transcoded.delete()
                    writeErrorMetadata(id, originalName, sourceKind, "$originalName 超过 20 MB 限制", itemDir)
                    return true
                }
                finalKind = "image/jpeg"
                finalExt = "jpg"
                payloadName = "payload.jpg"
                val payloadFile = File(itemDir, payloadName)
                if (!transcoded.renameTo(payloadFile)) {
                    transcoded.copyTo(payloadFile, overwrite = true)
                    transcoded.delete()
                }
                finalSize = encodedSize
            }

            val cleanName = sanitizeFilename(originalName, "外部单据-${index + 1}", finalExt)
            writeMetadata(
                id = id,
                name = cleanName,
                kind = finalKind,
                source = sourceKind,
                size = finalSize,
                file = payloadName,
                error = "",
                itemDir = itemDir
            )
            return true
        } catch (_: Exception) {
            itemDir.deleteRecursively()
            return false
        }
    }

    private fun stageError(name: String, source: String, error: String) {
        val id = UUID.randomUUID().toString().lowercase(Locale.US)
        val itemDir = File(inboxDir(), id)
        if (!itemDir.mkdirs()) return
        try {
            writeErrorMetadata(id, name, source, error, itemDir)
        } catch (_: Exception) {
            itemDir.deleteRecursively()
        }
    }

    private fun copyUriWithLimit(uri: Uri, target: File): Long {
        contentResolver.openInputStream(uri)?.use { input ->
            FileOutputStream(target).use { output ->
                val buffer = ByteArray(16 * 1024)
                var total = 0L
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    total += read
                    if (total > MAX_FILE_BYTES) {
                        return -1L
                    }
                    output.write(buffer, 0, read)
                }
                output.flush()
                return total
            }
        }
        throw IllegalStateException("Cannot open content URI")
    }

    private fun readHeader(file: File, count: Int): ByteArray {
        val buf = ByteArray(count)
        FileInputStream(file).use { stream ->
            val read = stream.read(buf)
            return if (read <= 0) ByteArray(0) else buf.copyOf(read)
        }
    }

    private fun detectSupportedFormat(header: ByteArray): Pair<String, String>? {
        if (header.size >= 5 &&
            header[0] == 0x25.toByte() && header[1] == 0x50.toByte() &&
            header[2] == 0x44.toByte() && header[3] == 0x46.toByte() &&
            header[4] == 0x2D.toByte()
        ) {
            return "application/pdf" to "pdf"
        }
        if (header.size >= 8 &&
            header[0] == 0x89.toByte() && header[1] == 0x50.toByte() &&
            header[2] == 0x4E.toByte() && header[3] == 0x47.toByte() &&
            header[4] == 0x0D.toByte() && header[5] == 0x0A.toByte() &&
            header[6] == 0x1A.toByte() && header[7] == 0x0A.toByte()
        ) {
            return "image/png" to "png"
        }
        if (header.size >= 3 &&
            header[0] == 0xFF.toByte() && header[1] == 0xD8.toByte() &&
            header[2] == 0xFF.toByte()
        ) {
            return "image/jpeg" to "jpg"
        }
        if (header.size >= 12 &&
            String(header, 0, 4, Charsets.US_ASCII) == "RIFF" &&
            String(header, 8, 4, Charsets.US_ASCII) == "WEBP"
        ) {
            return "image/webp" to "webp"
        }
        return null
    }

    private fun transcodeImageToJpeg(source: File, destination: File): Long? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(source.absolutePath, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

        var sampleSize = 1
        while (bounds.outWidth / sampleSize > MAX_TRANSCODE_DIMENSION ||
            bounds.outHeight / sampleSize > MAX_TRANSCODE_DIMENSION
        ) {
            sampleSize *= 2
        }

        val decodeOptions = BitmapFactory.Options().apply { inSampleSize = sampleSize }
        val bitmap = BitmapFactory.decodeFile(source.absolutePath, decodeOptions) ?: return null
        return try {
            FileOutputStream(destination).use { out ->
                if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 88, out)) {
                    return null
                }
                out.flush()
            }
            destination.length()
        } finally {
            bitmap.recycle()
        }
    }

    private fun resolveDisplayName(uri: Uri): String? {
        if (uri.scheme == "content") {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) {
                        val value = cursor.getString(idx)
                        if (!value.isNullOrBlank()) return value
                    }
                }
            }
        }
        return uri.lastPathSegment?.substringAfterLast('/')
    }

    private fun sanitizeFilename(raw: String, fallbackStem: String, ext: String): String {
        val base = raw.trim().substringAfterLast('/').substringAfterLast('\\')
            .replace(":", "_")
        val truncated = (if (base.isEmpty()) fallbackStem else base).take(160)
        if (truncated.lowercase(Locale.US).endsWith(".$ext")) {
            return truncated
        }
        val stem = truncated.substringBeforeLast('.', truncated)
        return "${if (stem.isEmpty()) fallbackStem else stem}.$ext"
    }

    private fun isoNow(): String {
        val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US)
        fmt.timeZone = TimeZone.getTimeZone("UTC")
        return fmt.format(Date())
    }

    private fun writeErrorMetadata(id: String, name: String, source: String, error: String, itemDir: File) {
        writeMetadata(id, name, "", source, 0L, "", error, itemDir)
    }

    private fun writeMetadata(
        id: String,
        name: String,
        kind: String,
        source: String,
        size: Long,
        file: String,
        error: String,
        itemDir: File
    ) {
        val json = JSONObject().apply {
            put("id", id)
            put("name", name)
            put("kind", kind)
            put("source", source)
            put("createdAt", isoNow())
            put("size", size)
            put("file", file)
            if (error.isNotEmpty()) put("error", error)
        }
        val tmp = File(itemDir, ".meta.json.tmp")
        tmp.writeText(json.toString(), Charsets.UTF_8)
        val meta = File(itemDir, "meta.json")
        if (!tmp.renameTo(meta)) {
            tmp.copyTo(meta, overwrite = true)
            tmp.delete()
        }
    }

    private fun drainIncomingFiles(): List<Map<String, Any>> {
        val results = mutableListOf<Map<String, Any>>()
        val children = inboxDir().listFiles() ?: return results
        val now = System.currentTimeMillis()
        for (entry in children) {
            if (!entry.isDirectory) continue
            val metaFile = File(entry, "meta.json")
            if (!metaFile.exists()) {
                if (now - entry.lastModified() > 120_000L) {
                    entry.deleteRecursively()
                }
                continue
            }
            try {
                val parsed = JSONObject(metaFile.readText(Charsets.UTF_8))
                val id = parsed.optString("id", entry.name)
                val name = parsed.optString("name", "外部单据")
                val kind = parsed.optString("kind", "")
                val source = parsed.optString("source", "android_share")
                val createdAt = parsed.optString("createdAt", "")
                val size = parsed.optInt("size", 0)
                val error = parsed.optString("error", "")
                val fileName = parsed.optString("file", "")

                if (error.isNotEmpty()) {
                    results.add(
                        mapOf(
                            "id" to id,
                            "path" to "",
                            "name" to name,
                            "kind" to kind,
                            "source" to source,
                            "createdAt" to createdAt,
                            "size" to size,
                            "error" to error
                        )
                    )
                    continue
                }

                val payload = File(entry, fileName)
                if (fileName.isEmpty() || !payload.exists()) {
                    results.add(
                        mapOf(
                            "id" to id,
                            "path" to "",
                            "name" to name,
                            "kind" to kind,
                            "source" to source,
                            "createdAt" to createdAt,
                            "size" to 0,
                            "error" to "$name 文件不完整，未能导入"
                        )
                    )
                    continue
                }

                results.add(
                    mapOf(
                        "id" to id,
                        "path" to payload.absolutePath,
                        "name" to name,
                        "kind" to kind,
                        "source" to source,
                        "createdAt" to createdAt,
                        "size" to size,
                        "error" to ""
                    )
                )
            } catch (_: Exception) {
                // Ignore unreadable staging entry; it can be retried or cleaned up later.
            }
        }
        results.sortBy { it["createdAt"] as? String ?: "" }
        return results
    }

    private fun acknowledgeIncomingFile(id: String): Boolean {
        if (id.contains("/") || id.contains("\\") || id.contains("..")) return false
        val target = File(inboxDir(), id)
        return if (target.exists()) target.deleteRecursively() else false
    }
}
