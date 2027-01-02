package io.github.heiyehk.zysend

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.drawable.Icon
import android.media.ExifInterface
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.lang.ref.WeakReference
import java.util.UUID
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "io.github.heiyehk.zysend/platform"
        private const val REQUEST_PICK_FILES = 9401
        private const val REQUEST_INSTALL_PACKAGES_PERMISSION = 9402
        private const val REQUEST_NOTIFICATION_PERMISSION = 9403
        private const val BUFFER_SIZE = 512 * 1024

        const val CHANNEL_REQUESTS = "zysend_requests"
        const val CHANNEL_PROGRESS = "zysend_progress"
        const val CHANNEL_ALERTS = "zysend_alerts"
        const val ACTION_NOTIFICATION_TAP = "io.github.heiyehk.zysend.NOTIFICATION_TAP"
        const val EXTRA_NOTIFICATION_ID = "notificationId"
        const val EXTRA_ACTION_ID = "actionId"
        const val EXTRA_ANDROID_ID = "androidId"
        const val EXTRA_PAYLOAD_KEYS = "payloadKeys"
        const val EXTRA_PAYLOAD_VALUES = "payloadValues"

        @Volatile
        private var activeInstance: WeakReference<MainActivity>? = null

        fun notificationIntId(logicalId: String): Int =
            logicalId.hashCode() and 0x7FFFFFFF

        fun dispatchNotificationAction(
            notificationId: String,
            actionId: String,
            payload: Map<String, String>
        ) {
            val activity = activeInstance?.get() ?: return
            activity.handleNotificationActionFromReceiver(notificationId, actionId, payload)
        }
    }

    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var platformChannel: MethodChannel? = null
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingNotificationPermResult: MethodChannel.Result? = null
    private var pendingSharePayload: Map<String, Any>? = null
    private var pendingNotificationAction: Map<String, Any>? = null
    private var dartReadyForShares = false
    private var pendingInstallUri: Uri? = null
    private var pendingInstallMime: String = "application/vnd.android.package-archive"
    private var multicastLock: WifiManager.MulticastLock? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        activeInstance = WeakReference(this)
        ensureNotificationChannels()
        WindowCompat.setDecorFitsSystemWindows(window, false)
        @Suppress("DEPRECATION")
        window.statusBarColor = Color.TRANSPARENT
        @Suppress("DEPRECATION")
        window.navigationBarColor = Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
            window.isStatusBarContrastEnforced = false
        }
        handleShareIntent(intent, isWarmStart = false)
        handleNotificationIntent(intent, isWarmStart = false)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleShareIntent(intent, isWarmStart = true)
        handleNotificationIntent(intent, isWarmStart = true)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        platformChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "pickFiles" -> {
                    val mimeType = call.argument<String>("mimeType") ?: "*/*"
                    startFilePicker(mimeType, result)
                }
                "saveToDownloads" -> {
                    val sourcePath = call.argument<String>("sourcePath")
                    val fileName = call.argument<String>("fileName")
                    val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                    if (sourcePath.isNullOrEmpty() || fileName.isNullOrEmpty()) {
                        result.error("INVALID_ARGS", "sourcePath and fileName are required", null)
                    } else {
                        saveToDownloadsAsync(sourcePath, fileName, mimeType, result)
                    }
                }
                "openFile" -> {
                    val filePath = call.argument<String>("filePath")
                    val contentUri = call.argument<String>("contentUri")
                    val mimeType = call.argument<String>("mimeType") ?: "*/*"
                    openFile(filePath, contentUri, mimeType, result)
                }
                "openUrl" -> {
                    val url = call.argument<String>("url")
                    if (url.isNullOrBlank()) {
                        result.error("INVALID_ARGS", "url is required", null)
                    } else {
                        openUrl(url, result)
                    }
                }
                "getAppDataDir" -> {
                    result.success(filesDir.absolutePath)
                }
                "getCacheDir" -> {
                    result.success(cacheDir.absolutePath)
                }
                "createImageThumbnail" -> {
                    val sourcePath = call.argument<String>("sourcePath")
                    val maxDimension = call.argument<Int>("maxDimension") ?: 720
                    val quality = call.argument<Int>("quality") ?: 78
                    if (sourcePath.isNullOrBlank()) {
                        result.success(null)
                    } else {
                        ioExecutor.execute {
                            val thumb = createImageThumbnailSync(
                                File(sourcePath),
                                maxDimension,
                                quality
                            )
                            mainHandler.post { result.success(thumb) }
                        }
                    }
                }
                "deletePublicFile" -> {
                    val contentUri = call.argument<String>("contentUri")
                    if (contentUri.isNullOrBlank()) {
                        result.success(false)
                    } else {
                        val deleted = try {
                            contentResolver.delete(Uri.parse(contentUri), null, null) > 0
                        } catch (_: Exception) {
                            false
                        }
                        result.success(deleted)
                    }
                }
                "getDeviceInfo" -> {
                    result.success(queryDeviceInfo())
                }
                "consumePendingShare" -> {
                    dartReadyForShares = true
                    val payload = pendingSharePayload
                    pendingSharePayload = null
                    result.success(payload)
                }
                "copyImageToClipboard" -> {
                    val filePath = call.argument<String>("filePath")
                    val contentUri = call.argument<String>("contentUri")
                    val mimeType = call.argument<String>("mimeType") ?: "image/*"
                    result.success(copyImageToClipboard(filePath, contentUri, mimeType))
                }
                "shareFile" -> {
                    val filePath = call.argument<String>("filePath")
                    val contentUri = call.argument<String>("contentUri")
                    val mimeType = call.argument<String>("mimeType") ?: "*/*"
                    shareFile(filePath, contentUri, mimeType, result)
                }
                "acquireMulticastLock" -> {
                    acquireMulticastLock()
                    result.success(true)
                }
                "releaseMulticastLock" -> {
                    releaseMulticastLock()
                    result.success(true)
                }
                "requestNotificationPermission" -> {
                    requestNotificationPermission(result)
                }
                "consumePendingNotificationAction" -> {
                    val action = pendingNotificationAction
                    pendingNotificationAction = null
                    result.success(action)
                }
                "showNotification" -> {
                    result.success(showSystemNotification(call.arguments as? Map<*, *>))
                }
                "cancelNotification" -> {
                    val logicalId = call.argument<String>("id")
                    if (!logicalId.isNullOrEmpty()) {
                        cancelSystemNotification(logicalId)
                    }
                    result.success(null)
                }
                "updateTaskbarProgress" -> {
                    result.success(true)
                }
                "bringToFront" -> {
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun queryDeviceInfo(): Map<String, String> {
        val rawName = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N_MR1) {
                Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
        val manufacturer = Build.MANUFACTURER?.trim().orEmpty()
        val model = Build.MODEL?.trim().orEmpty()
        val formattedModel = when {
            model.isEmpty() -> manufacturer.ifEmpty { "Android" }
            manufacturer.isEmpty() -> model
            model.startsWith(manufacturer, ignoreCase = true) -> model
            else -> "${manufacturer.replaceFirstChar { it.uppercase() }} $model"
        }
        return mapOf(
            "deviceName" to (rawName?.trim().orEmpty()),
            "deviceModel" to formattedModel
        )
    }

    private fun handleShareIntent(intent: Intent?, isWarmStart: Boolean) {
        if (intent == null) return
        val action = intent.action ?: return
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return

        val uris = LinkedHashSet<Uri>()
        if (action == Intent.ACTION_SEND) {
            val streamUri: Uri? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }
            if (streamUri != null) {
                uris.add(streamUri)
            }
            val clip = intent.clipData
            if (clip != null) {
                for (i in 0 until clip.itemCount) {
                    clip.getItemAt(i)?.uri?.let { uris.add(it) }
                }
            }
            if (uris.isEmpty()) {
                intent.data?.let { uris.add(it) }
            }
        } else {
            val streamUris: ArrayList<Uri>? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            }
            if (streamUris != null) {
                uris.addAll(streamUris)
            }
            val clip = intent.clipData
            if (clip != null) {
                for (i in 0 until clip.itemCount) {
                    clip.getItemAt(i)?.uri?.let { uris.add(it) }
                }
            }
            if (uris.isEmpty()) {
                intent.data?.let { uris.add(it) }
            }
        }

        if (uris.isNotEmpty()) {
            copyUrisToOutgoingAsync(
                uris = uris.toList(),
                onSuccess = { picked ->
                    if (picked.isEmpty()) return@copyUrisToOutgoingAsync
                    val payload = mapOf<String, Any>(
                        "type" to "files",
                        "files" to picked
                    )
                    dispatchIncomingShare(payload, isWarmStart)
                },
                onError = { _ -> }
            )
            return
        }

        val sharedText = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.trim()
        if (!sharedText.isNullOrEmpty()) {
            val payload = mapOf<String, Any>(
                "type" to "text",
                "text" to sharedText
            )
            dispatchIncomingShare(payload, isWarmStart)
        }
    }

    private fun dispatchIncomingShare(payload: Map<String, Any>, isWarmStart: Boolean) {
        val channel = platformChannel
        if (dartReadyForShares && channel != null) {
            channel.invokeMethod("onIncomingShare", payload)
        } else if (isWarmStart && channel != null) {
            pendingSharePayload = payload
            channel.invokeMethod("onIncomingShare", payload)
        } else {
            pendingSharePayload = payload
        }
    }

    private fun startFilePicker(mimeType: String, result: MethodChannel.Result) {
        if (pendingPickResult != null) {
            result.error("BUSY", "File picker is already open", null)
            return
        }
        pendingPickResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = mimeType
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQUEST_PICK_FILES)
        } catch (e: Exception) {
            val callback = pendingPickResult
            pendingPickResult = null
            callback?.error("PICK_ERROR", e.message ?: "Unable to open file picker", null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_INSTALL_PACKAGES_PERMISSION) {
            val uri = pendingInstallUri
            val mime = pendingInstallMime
            pendingInstallUri = null
            if (uri != null &&
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                packageManager.canRequestPackageInstalls()
            ) {
                try {
                    launchViewIntent(uri, mime)
                } catch (_: Exception) {
                    // User can tap Install again if system rejected the launch.
                }
            }
            return
        }
        if (requestCode != REQUEST_PICK_FILES) return

        val callback = pendingPickResult ?: return
        pendingPickResult = null

        if (resultCode != Activity.RESULT_OK || data == null) {
            callback.success(emptyList<Map<String, Any>>())
            return
        }

        val uris = mutableListOf<Uri>()
        val clipData = data.clipData
        if (clipData != null) {
            for (i in 0 until clipData.itemCount) {
                clipData.getItemAt(i)?.uri?.let { uris.add(it) }
            }
        } else {
            data.data?.let { uris.add(it) }
        }

        if (uris.isEmpty()) {
            callback.success(emptyList<Map<String, Any>>())
            return
        }

        copyUrisToOutgoingAsync(
            uris = uris,
            onSuccess = { picked -> callback.success(picked) },
            onError = { message -> callback.error("COPY_ERROR", message, null) }
        )
    }

    private fun copyUrisToOutgoingAsync(
        uris: List<Uri>,
        onSuccess: (List<Map<String, Any>>) -> Unit,
        onError: (String) -> Unit
    ) {
        ioExecutor.execute {
            val outgoingDir = File(cacheDir, "outgoing").apply { mkdirs() }
            val picked = mutableListOf<Map<String, Any>>()
            val buffer = ByteArray(BUFFER_SIZE)
            var lastError: String? = null

            for (uri in uris) {
                try {
                    val info = queryUriMeta(uri)
                    val sanitizedName = sanitizeFileName(info.name)
                    val target = File(outgoingDir, "${UUID.randomUUID()}_$sanitizedName")

                    var copiedBytes = 0L
                    val stream = contentResolver.openInputStream(uri)
                    if (stream == null) {
                        lastError = "Unable to open selected file stream"
                        continue
                    }
                    stream.use { input ->
                        FileOutputStream(target).use { output ->
                            while (true) {
                                val read = input.read(buffer)
                                if (read <= 0) break
                                output.write(buffer, 0, read)
                                copiedBytes += read
                            }
                            output.flush()
                        }
                    }

                    val size = if (copiedBytes > 0L) copiedBytes else info.size
                    picked.add(
                        mapOf(
                            "path" to target.absolutePath,
                            "name" to sanitizedName,
                            "size" to size,
                            "mimeType" to info.mimeType
                        )
                    )
                } catch (e: Exception) {
                    lastError = e.message ?: "Failed to read selected file"
                }
            }

            mainHandler.post {
                if (picked.isEmpty() && lastError != null) {
                    onError(lastError)
                } else {
                    onSuccess(picked)
                }
            }
        }
    }

    private data class UriMeta(val name: String, val size: Long, val mimeType: String)

    private fun queryUriMeta(uri: Uri): UriMeta {
        var displayName: String? = null
        var size = 0L
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (nameIdx >= 0 && !cursor.isNull(nameIdx)) {
                            displayName = cursor.getString(nameIdx)
                        }
                        val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                        if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                            size = cursor.getLong(sizeIdx)
                        }
                    }
                }
        } catch (_: Exception) {
            // Fall back to URI metadata below.
        }

        var resolvedName = displayName?.takeIf { it.isNotBlank() }
            ?: uri.lastPathSegment?.substringAfterLast('/')
            ?: "file_${System.currentTimeMillis()}"

        val detectedMime = contentResolver.getType(uri)
            ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension(
                resolvedName.substringAfterLast('.', "").lowercase()
            )
            ?: "application/octet-stream"

        // Append extension when Gallery content URIs omit it (e.g. media/12345).
        if (!resolvedName.contains('.') &&
            detectedMime != "*/*" &&
            detectedMime != "application/octet-stream"
        ) {
            val ext = MimeTypeMap.getSingleton().getExtensionFromMimeType(detectedMime)
            if (!ext.isNullOrBlank()) {
                resolvedName = "$resolvedName.$ext"
            }
        }

        return UriMeta(resolvedName, size, detectedMime)
    }

    private fun sanitizeFileName(raw: String): String {
        val cleaned = raw.replace(Regex("[\\\\/:*?\"<>|\\x00-\\x1f]"), "_").trim()
        return if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") {
            "file_${System.currentTimeMillis()}"
        } else {
            cleaned
        }
    }

    private fun saveToDownloadsAsync(
        sourcePath: String,
        fileName: String,
        mimeType: String,
        result: MethodChannel.Result
    ) {
        ioExecutor.execute {
            val sourceFile = File(sourcePath)
            if (!sourceFile.exists()) {
                mainHandler.post {
                    result.error("NOT_FOUND", "Source file not found", null)
                }
                return@execute
            }

            val sanitizedName = sanitizeFileName(fileName)
            val resolvedMime = if (mimeType.isBlank()) "application/octet-stream" else mimeType
            val buffer = ByteArray(BUFFER_SIZE)

            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val values = ContentValues().apply {
                        put(MediaStore.Downloads.DISPLAY_NAME, sanitizedName)
                        put(MediaStore.Downloads.MIME_TYPE, resolvedMime)
                        put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/ZYSend")
                        put(MediaStore.Downloads.IS_PENDING, 1)
                    }
                    val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                        ?: throw IllegalStateException("Failed to create download entry")

                    try {
                        contentResolver.openOutputStream(uri)?.use { output ->
                            FileInputStream(sourceFile).use { input ->
                                while (true) {
                                    val read = input.read(buffer)
                                    if (read <= 0) break
                                    output.write(buffer, 0, read)
                                }
                                output.flush()
                            }
                        } ?: throw IllegalStateException("Failed to open download output stream")

                        val doneValues = ContentValues().apply {
                            put(MediaStore.Downloads.IS_PENDING, 0)
                        }
                        contentResolver.update(uri, doneValues, null, null)

                        val thumbPath = if (isImageMimeOrName(resolvedMime, sanitizedName)) {
                            createImageThumbnailSync(sourceFile)
                        } else {
                            null
                        }
                        val sourceDeleted = try {
                            sourceFile.delete() || !sourceFile.exists()
                        } catch (_: Exception) {
                            !sourceFile.exists()
                        }

                        mainHandler.post {
                            result.success(
                                mapOf(
                                    "displayPath" to "Download/ZYSend/$sanitizedName",
                                    "contentUri" to uri.toString(),
                                    "localPath" to (thumbPath ?: ""),
                                    "sourceDeleted" to sourceDeleted
                                )
                            )
                        }
                    } catch (inner: Exception) {
                        contentResolver.delete(uri, null, null)
                        throw inner
                    }
                } else {
                    val dir = File(getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS), "ZYSend")
                    dir.mkdirs()
                    val dest = uniqueFile(dir, sanitizedName)
                    FileInputStream(sourceFile).use { input ->
                        FileOutputStream(dest).use { output ->
                            while (true) {
                                val read = input.read(buffer)
                                if (read <= 0) break
                                output.write(buffer, 0, read)
                            }
                            output.flush()
                        }
                    }
                    val sourceDeleted = try {
                        sourceFile.delete() || !sourceFile.exists()
                    } catch (_: Exception) {
                        !sourceFile.exists()
                    }
                    mainHandler.post {
                        result.success(
                            mapOf(
                                "displayPath" to dest.absolutePath,
                                "contentUri" to "",
                                "localPath" to dest.absolutePath,
                                "sourceDeleted" to sourceDeleted
                            )
                        )
                    }
                }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("SAVE_ERROR", e.message ?: "Failed to save to Downloads", null)
                }
            }
        }
    }

    private fun uniqueFile(dir: File, name: String): File {
        var candidate = File(dir, name)
        if (!candidate.exists()) return candidate
        val dot = name.lastIndexOf('.')
        val stem = if (dot > 0) name.substring(0, dot) else name
        val ext = if (dot > 0) name.substring(dot) else ""
        var index = 1
        while (candidate.exists()) {
            candidate = File(dir, "$stem ($index)$ext")
            index++
        }
        return candidate
    }

    private fun isApkTarget(filePath: String?, contentUri: String?, mimeType: String): Boolean {
        if (mimeType.equals("application/vnd.android.package-archive", ignoreCase = true)) {
            return true
        }
        if (!filePath.isNullOrBlank() && filePath.lowercase().endsWith(".apk")) {
            return true
        }
        if (!contentUri.isNullOrBlank()) {
            val name = queryUriMeta(Uri.parse(contentUri)).name
            if (name.lowercase().endsWith(".apk")) {
                return true
            }
        }
        return false
    }

    private fun launchViewIntent(uri: Uri, mimeType: String) {
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mimeType)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(intent)
    }

    private fun isImageMimeOrName(mimeType: String, fileName: String): Boolean {
        if (mimeType.startsWith("image/", ignoreCase = true)) return true
        val lower = fileName.lowercase()
        return lower.endsWith(".jpg") ||
            lower.endsWith(".jpeg") ||
            lower.endsWith(".png") ||
            lower.endsWith(".webp") ||
            lower.endsWith(".gif") ||
            lower.endsWith(".bmp") ||
            lower.endsWith(".heic") ||
            lower.endsWith(".heif")
    }

    private fun isContentUriReadable(uri: Uri): Boolean {
        return try {
            contentResolver.openAssetFileDescriptor(uri, "r")?.use { true } ?: false
        } catch (_: Exception) {
            false
        }
    }

    private fun createImageThumbnailSync(
        sourceFile: File,
        maxDimension: Int = 720,
        quality: Int = 78
    ): String? {
        if (!sourceFile.exists() || maxDimension <= 0) return null
        return try {
            val bounds = BitmapFactory.Options().apply {
                inJustDecodeBounds = true
            }
            BitmapFactory.decodeFile(sourceFile.absolutePath, bounds)
            val srcW = bounds.outWidth
            val srcH = bounds.outHeight
            if (srcW <= 0 || srcH <= 0) return null

            var sampleSize = 1
            while ((srcW / sampleSize) > maxDimension * 2 ||
                (srcH / sampleSize) > maxDimension * 2
            ) {
                sampleSize *= 2
            }

            val decodeOpts = BitmapFactory.Options().apply {
                inSampleSize = sampleSize
            }
            var bitmap = BitmapFactory.decodeFile(sourceFile.absolutePath, decodeOpts)
                ?: return null

            val orientation = try {
                ExifInterface(sourceFile.absolutePath).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL
                )
            } catch (_: Exception) {
                ExifInterface.ORIENTATION_NORMAL
            }

            val matrix = Matrix()
            when (orientation) {
                ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
                ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
                ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
                ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
                ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
                ExifInterface.ORIENTATION_TRANSPOSE -> {
                    matrix.postRotate(90f)
                    matrix.postScale(-1f, 1f)
                }
                ExifInterface.ORIENTATION_TRANSVERSE -> {
                    matrix.postRotate(270f)
                    matrix.postScale(-1f, 1f)
                }
            }
            if (!matrix.isIdentity) {
                val rotated = Bitmap.createBitmap(
                    bitmap,
                    0,
                    0,
                    bitmap.width,
                    bitmap.height,
                    matrix,
                    true
                )
                if (rotated != bitmap) {
                    bitmap.recycle()
                    bitmap = rotated
                }
            }

            val longest = maxOf(bitmap.width, bitmap.height)
            if (longest > maxDimension) {
                val scale = maxDimension.toFloat() / longest.toFloat()
                val targetW = maxOf(1, (bitmap.width * scale).toInt())
                val targetH = maxOf(1, (bitmap.height * scale).toInt())
                val scaled = Bitmap.createScaledBitmap(bitmap, targetW, targetH, true)
                if (scaled != bitmap) {
                    bitmap.recycle()
                    bitmap = scaled
                }
            }

            val thumbsDir = File(cacheDir, "thumbs").apply { mkdirs() }
            val thumbFile = File(thumbsDir, "${UUID.randomUUID()}.jpg")
            try {
                FileOutputStream(thumbFile).use { out ->
                    if (!bitmap.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(40, 95), out)) {
                        thumbFile.delete()
                        return null
                    }
                    out.flush()
                }
            } finally {
                bitmap.recycle()
            }
            if (thumbFile.exists() && thumbFile.length() > 0L) thumbFile.absolutePath else null
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveSharableUri(filePath: String?, contentUri: String?): Uri? {
        if (!contentUri.isNullOrBlank()) {
            val uri = Uri.parse(contentUri)
            return if (isContentUriReadable(uri)) uri else null
        }
        if (!filePath.isNullOrBlank()) {
            val file = File(filePath)
            if (file.exists()) {
                try {
                    return FileProvider.getUriForFile(this, "${packageName}.fileprovider", file)
                } catch (_: Exception) {
                    return null
                }
            }
        }
        return null
    }

    private fun copyImageToClipboard(
        filePath: String?,
        contentUri: String?,
        mimeType: String
    ): Boolean {
        return try {
            val uri = resolveSharableUri(filePath, contentUri) ?: return false
            val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                ?: return false
            val label = if (mimeType.startsWith("image/")) "ZYSend Image" else "ZYSend File"
            val clip = ClipData.newUri(contentResolver, label, uri)
            clipboard.setPrimaryClip(clip)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun shareFile(
        filePath: String?,
        contentUri: String?,
        mimeType: String,
        result: MethodChannel.Result
    ) {
        try {
            val uri = resolveSharableUri(filePath, contentUri)
            if (uri == null) {
                result.error("NOT_FOUND", "File not found", null)
                return
            }
            val resolvedMime = if (mimeType.isBlank()) "*/*" else mimeType
            val shareIntent = Intent(Intent.ACTION_SEND).apply {
                type = resolvedMime
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = ClipData.newRawUri("ZYSend", uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(shareIntent, null).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(chooser)
            result.success(true)
        } catch (_: ActivityNotFoundException) {
            result.error("NO_APP", "No app available to share this file", null)
        } catch (e: Exception) {
            result.error("SHARE_ERROR", e.message ?: "Failed to share file", null)
        }
    }

    private fun launchFileWithPermissionCheck(
        uri: Uri,
        resolvedMime: String,
        isApk: Boolean,
        result: MethodChannel.Result
    ) {
        try {
            if (isApk &&
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                !packageManager.canRequestPackageInstalls()
            ) {
                pendingInstallUri = uri
                pendingInstallMime = resolvedMime
                val permIntent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                )
                try {
                    @Suppress("DEPRECATION")
                    startActivityForResult(permIntent, REQUEST_INSTALL_PACKAGES_PERMISSION)
                } catch (_: Exception) {
                    @Suppress("DEPRECATION")
                    startActivityForResult(
                        Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES),
                        REQUEST_INSTALL_PACKAGES_PERMISSION
                    )
                }
                result.success(false)
                return
            }

            launchViewIntent(uri, resolvedMime)
            result.success(true)
        } catch (_: ActivityNotFoundException) {
            result.error("NO_APP", "No app found to open this file type", null)
        } catch (e: Exception) {
            result.error("OPEN_ERROR", e.message ?: "Failed to open file", null)
        }
    }

    private fun openFile(
        filePath: String?,
        contentUri: String?,
        mimeType: String,
        result: MethodChannel.Result
    ) {
        try {
            val isApk = isApkTarget(filePath, contentUri, mimeType)
            val resolvedMime = if (isApk) {
                "application/vnd.android.package-archive"
            } else if (mimeType.isBlank()) {
                "*/*"
            } else {
                mimeType
            }

            if (isApk) {
                if (!filePath.isNullOrBlank() && File(filePath).exists()) {
                    val uri = FileProvider.getUriForFile(
                        this,
                        "${packageName}.fileprovider",
                        File(filePath)
                    )
                    launchFileWithPermissionCheck(uri, resolvedMime, true, result)
                    return
                }
                if (!contentUri.isNullOrBlank()) {
                    val srcUri = Uri.parse(contentUri)
                    ioExecutor.execute {
                        try {
                            val inputStream = contentResolver.openInputStream(srcUri)
                                ?: run {
                                    mainHandler.post {
                                        result.error("NOT_FOUND", "File does not exist", null)
                                    }
                                    return@execute
                                }
                            val installDir = File(cacheDir, "install").apply { mkdirs() }
                            installDir.listFiles()?.forEach { old ->
                                try {
                                    old.deleteRecursively()
                                } catch (_: Exception) {}
                            }
                            var metaName = sanitizeFileName(queryUriMeta(srcUri).name)
                            if (!metaName.lowercase().endsWith(".apk")) {
                                metaName = "$metaName.apk"
                            }
                            val targetApk = File(installDir, metaName)
                            val buffer = ByteArray(BUFFER_SIZE)
                            inputStream.use { input ->
                                FileOutputStream(targetApk).use { output ->
                                    while (true) {
                                        val read = input.read(buffer)
                                        if (read <= 0) break
                                        output.write(buffer, 0, read)
                                    }
                                    output.flush()
                                }
                            }
                            mainHandler.post {
                                try {
                                    val apkUri = FileProvider.getUriForFile(
                                        this,
                                        "${packageName}.fileprovider",
                                        targetApk
                                    )
                                    launchFileWithPermissionCheck(
                                        apkUri,
                                        resolvedMime,
                                        true,
                                        result
                                    )
                                } catch (e: Exception) {
                                    result.error("OPEN_ERROR", e.message ?: "Failed to open file", null)
                                }
                            }
                        } catch (_: Exception) {
                            mainHandler.post {
                                result.error("NOT_FOUND", "File does not exist", null)
                            }
                        }
                    }
                    return
                }
                result.error("NOT_FOUND", "File does not exist", null)
                return
            }

            if (!contentUri.isNullOrBlank()) {
                val uri = Uri.parse(contentUri)
                if (!isContentUriReadable(uri)) {
                    result.error("NOT_FOUND", "File does not exist", null)
                    return
                }
                launchFileWithPermissionCheck(uri, resolvedMime, false, result)
                return
            }

            if (!filePath.isNullOrBlank()) {
                val file = File(filePath)
                if (!file.exists()) {
                    result.error("NOT_FOUND", "File does not exist", null)
                    return
                }
                val uri = FileProvider.getUriForFile(this, "${packageName}.fileprovider", file)
                launchFileWithPermissionCheck(uri, resolvedMime, false, result)
                return
            }

            result.error("INVALID_ARGS", "Missing file path", null)
        } catch (_: ActivityNotFoundException) {
            result.error("NO_APP", "No app found to open this file type", null)
        } catch (e: Exception) {
            result.error("OPEN_ERROR", e.message ?: "Failed to open file", null)
        }
    }

    private fun openUrl(url: String, result: MethodChannel.Result) {
        try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            result.success(true)
        } catch (_: ActivityNotFoundException) {
            result.error("NO_APP", "No browser found to open this link", null)
        } catch (e: Exception) {
            result.error("OPEN_ERROR", e.message ?: "Failed to open link", null)
        }
    }

    private fun acquireMulticastLock() {
        try {
            val wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            if (wifiManager != null) {
                if (multicastLock == null) {
                    multicastLock = wifiManager.createMulticastLock("ZYSendMulticast").apply {
                        setReferenceCounted(false)
                    }
                }
                if (multicastLock?.isHeld == false) {
                    multicastLock?.acquire()
                }
            }
        } catch (_: Exception) {
            // Some restricted devices or emulators may deny multicast locks.
        }
    }

    private fun releaseMulticastLock() {
        try {
            if (multicastLock?.isHeld == true) {
                multicastLock?.release()
            }
        } catch (_: Exception) {
            // Ignore cleanup errors.
        }
    }

    private fun ensureNotificationChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val requests = NotificationChannel(
            CHANNEL_REQUESTS,
            "Incoming Requests",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "Alerts for incoming file and message requests"
        }
        val progress = NotificationChannel(
            CHANNEL_PROGRESS,
            "Transfer Progress",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Ongoing file transfer progress"
            setSound(null, null)
            enableVibration(false)
        }
        val alerts = NotificationChannel(
            CHANNEL_ALERTS,
            "Messages & Completed Transfers",
            NotificationManager.IMPORTANCE_DEFAULT
        ).apply {
            description = "Background chat messages and completed transfers"
        }
        manager.createNotificationChannel(requests)
        manager.createNotificationChannel(progress)
        manager.createNotificationChannel(alerts)
    }

    private fun hasNotificationPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || hasNotificationPermission()) {
            result.success(true)
            return
        }
        if (pendingNotificationPermResult != null) {
            result.success(false)
            return
        }
        pendingNotificationPermResult = result
        requestPermissions(
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            REQUEST_NOTIFICATION_PERMISSION
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_NOTIFICATION_PERMISSION) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            val callback = pendingNotificationPermResult
            pendingNotificationPermResult = null
            callback?.success(granted)
        }
    }

    private fun handleNotificationIntent(intent: Intent?, isWarmStart: Boolean) {
        if (intent == null || intent.action != ACTION_NOTIFICATION_TAP) return
        val logicalId = intent.getStringExtra(EXTRA_NOTIFICATION_ID) ?: return
        val actionId = intent.getStringExtra(EXTRA_ACTION_ID) ?: "open"
        val keys = intent.getStringArrayListExtra(EXTRA_PAYLOAD_KEYS) ?: arrayListOf()
        val values = intent.getStringArrayListExtra(EXTRA_PAYLOAD_VALUES) ?: arrayListOf()
        val payload = HashMap<String, String>()
        val count = minOf(keys.size, values.size)
        for (i in 0 until count) {
            payload[keys[i]] = values[i]
        }
        intent.action = null
        val event = mapOf<String, Any>(
            "notificationId" to logicalId,
            "actionId" to actionId,
            "payload" to payload
        )
        val channel = platformChannel
        if (isWarmStart && channel != null) {
            mainHandler.post {
                channel.invokeMethod("onNotificationAction", event)
            }
        } else {
            pendingNotificationAction = event
        }
    }

    private fun handleNotificationActionFromReceiver(
        notificationId: String,
        actionId: String,
        payload: Map<String, String>
    ) {
        val event = mapOf<String, Any>(
            "notificationId" to notificationId,
            "actionId" to actionId,
            "payload" to payload
        )
        mainHandler.post {
            val channel = platformChannel
            if (channel != null) {
                channel.invokeMethod("onNotificationAction", event)
            } else {
                pendingNotificationAction = event
            }
        }
    }

    private fun showSystemNotification(args: Map<*, *>?): Boolean {
        if (args == null || !hasNotificationPermission()) return false
        val logicalId = args["id"] as? String ?: return false
        if (logicalId.isEmpty()) return false
        val category = args["category"] as? String ?: "chat_message"
        val title = args["title"] as? String ?: "ZYSend"
        val body = args["body"] as? String ?: ""
        val subText = args["subText"] as? String
        val progress = (args["progress"] as? Number)?.toInt()
        val ongoing = (args["ongoing"] as? Boolean) ?: false
        val silent = (args["silent"] as? Boolean) ?: false

        val payloadKeys = ArrayList<String>()
        val payloadValues = ArrayList<String>()
        val rawPayload = args["payload"] as? Map<*, *>
        rawPayload?.forEach { (k, v) ->
            if (k is String && v != null) {
                payloadKeys.add(k)
                payloadValues.add(v.toString())
            }
        }

        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return false
        ensureNotificationChannels()

        val channelId = when (category) {
            "incoming_request" -> CHANNEL_REQUESTS
            "transfer_progress" -> CHANNEL_PROGRESS
            else -> CHANNEL_ALERTS
        }
        val androidId = notificationIntId(logicalId)
        val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE

        val tapIntent = Intent(this, MainActivity::class.java).apply {
            action = ACTION_NOTIFICATION_TAP
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_NOTIFICATION_ID, logicalId)
            putExtra(EXTRA_ACTION_ID, "open")
            putStringArrayListExtra(EXTRA_PAYLOAD_KEYS, payloadKeys)
            putStringArrayListExtra(EXTRA_PAYLOAD_VALUES, payloadValues)
        }
        val tapPendingIntent = PendingIntent.getActivity(
            this,
            androidId,
            tapIntent,
            piFlags
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        builder.setSmallIcon(R.drawable.ic_stat_zysend)
            .setContentTitle(title)
            .setContentText(body)
            .setContentIntent(tapPendingIntent)
            .setOngoing(ongoing)
            .setOnlyAlertOnce(silent || ongoing)
            .setAutoCancel(!ongoing)

        if (!subText.isNullOrEmpty()) {
            builder.setSubText(subText)
        }
        if (category != "transfer_progress" && body.isNotEmpty()) {
            builder.setStyle(Notification.BigTextStyle().bigText(body))
        }
        if (progress != null) {
            val clamped = if (progress < 0) 0 else progress.coerceIn(0, 100)
            builder.setProgress(100, clamped, progress < 0)
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            @Suppress("DEPRECATION")
            when (category) {
                "incoming_request" -> builder.setPriority(Notification.PRIORITY_HIGH)
                "transfer_progress" -> builder.setPriority(Notification.PRIORITY_LOW)
                else -> builder.setPriority(Notification.PRIORITY_DEFAULT)
            }
        }

        val rawActions = args["actions"] as? List<*>
        rawActions?.forEachIndexed { index, item ->
            val map = item as? Map<*, *> ?: return@forEachIndexed
            val actionId = map["id"] as? String ?: return@forEachIndexed
            val label = map["label"] as? String ?: return@forEachIndexed
            val actionIntent = Intent(this, NotificationActionReceiver::class.java).apply {
                putExtra(EXTRA_NOTIFICATION_ID, logicalId)
                putExtra(EXTRA_ACTION_ID, actionId)
                putExtra(EXTRA_ANDROID_ID, androidId)
                putStringArrayListExtra(EXTRA_PAYLOAD_KEYS, payloadKeys)
                putStringArrayListExtra(EXTRA_PAYLOAD_VALUES, payloadValues)
            }
            val requestCode = (androidId + index * 31 + 17) and 0x7FFFFFFF
            val actionPi = PendingIntent.getBroadcast(
                this,
                requestCode,
                actionIntent,
                piFlags
            )
            builder.addAction(
                Notification.Action.Builder(null as Icon?, label, actionPi).build()
            )
        }

        return try {
            manager.notify(androidId, builder.build())
            true
        } catch (_: SecurityException) {
            false
        }
    }

    private fun cancelSystemNotification(logicalId: String) {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        manager.cancel(notificationIntId(logicalId))
    }

    override fun onDestroy() {
        if (activeInstance?.get() === this) {
            activeInstance = null
        }
        releaseMulticastLock()
        ioExecutor.shutdown()
        super.onDestroy()
    }
}
