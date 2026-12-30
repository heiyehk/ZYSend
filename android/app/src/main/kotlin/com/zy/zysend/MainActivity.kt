package com.zy.zysend

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Color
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
import java.util.UUID
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.zy.zysend/platform"
        private const val REQUEST_PICK_FILES = 9401
        private const val REQUEST_INSTALL_PACKAGES_PERMISSION = 9402
        private const val BUFFER_SIZE = 64 * 1024
    }

    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var platformChannel: MethodChannel? = null
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingSharePayload: Map<String, Any>? = null
    private var dartReadyForShares = false
    private var pendingInstallUri: Uri? = null
    private var pendingInstallMime: String = "application/vnd.android.package-archive"
    private var multicastLock: WifiManager.MulticastLock? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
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
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleShareIntent(intent, isWarmStart = true)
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

                        mainHandler.post {
                            result.success(
                                mapOf(
                                    "displayPath" to "Download/ZYSend/$sanitizedName",
                                    "contentUri" to uri.toString()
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
                    mainHandler.post {
                        result.success(
                            mapOf(
                                "displayPath" to dest.absolutePath,
                                "contentUri" to ""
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

    private fun resolveSharableUri(filePath: String?, contentUri: String?): Uri? {
        if (!filePath.isNullOrBlank()) {
            val file = File(filePath)
            if (file.exists()) {
                try {
                    return FileProvider.getUriForFile(this, "${packageName}.fileprovider", file)
                } catch (_: Exception) {
                    // Fall back to contentUri if path is outside FileProvider roots.
                }
            }
        }
        if (!contentUri.isNullOrBlank()) {
            return Uri.parse(contentUri)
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

    private fun openFile(
        filePath: String?,
        contentUri: String?,
        mimeType: String,
        result: MethodChannel.Result
    ) {
        try {
            val isApk = isApkTarget(filePath, contentUri, mimeType)
            val uri: Uri = if (isApk && !filePath.isNullOrBlank() && File(filePath).exists()) {
                FileProvider.getUriForFile(this, "${packageName}.fileprovider", File(filePath))
            } else if (!contentUri.isNullOrBlank()) {
                Uri.parse(contentUri)
            } else if (!filePath.isNullOrBlank()) {
                val file = File(filePath)
                if (!file.exists()) {
                    result.error("NOT_FOUND", "File does not exist", null)
                    return
                }
                FileProvider.getUriForFile(this, "${packageName}.fileprovider", file)
            } else {
                result.error("INVALID_ARGS", "Missing file path", null)
                return
            }

            val resolvedMime = if (isApk) {
                "application/vnd.android.package-archive"
            } else if (mimeType.isBlank()) {
                "*/*"
            } else {
                mimeType
            }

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

    override fun onDestroy() {
        releaseMulticastLock()
        ioExecutor.shutdown()
        super.onDestroy()
    }
}
