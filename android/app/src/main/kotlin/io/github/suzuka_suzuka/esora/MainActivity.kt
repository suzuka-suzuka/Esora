package io.github.suzuka_suzuka.esora

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentUris
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.view.WindowInsets
import android.view.WindowInsetsController
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Android side of lib/core/android_bridge.dart (channel "esora/android"):
 * Keystore encryption for the API key, the shared Pictures folder, media scanning,
 * photo permission, moving images to the system trash, the share sheet, and the status bar.
 */
class MainActivity : FlutterActivity() {
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    private lateinit var channel: MethodChannel
    private var folderResult: MethodChannel.Result? = null
    private val incoming = ArrayDeque<List<Uri>>()
    private var restored = false

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        restored = savedInstanceState != null
        super.onCreate(savedInstanceState)
        // 系统的启动画面直接撤掉，不淡出：底下已经是一样的开屏页（lib/app/startup_splash.dart）。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            splashScreen.setOnExitAnimationListener { it.remove() }
        }
    }

    private var permissionResult: MethodChannel.Result? = null
    private data class PhotoRequest(
        val result: MethodChannel.Result,
        val directory: File,
        val multiple: Boolean,
    )
    private var photoRequest: PhotoRequest? = null
    private var trashResult: MethodChannel.Result? = null
    private var trashPaths: List<String> = emptyList()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "esora/android")
        if (!restored) receiveShare(intent)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "chooseImageFolder" -> chooseImageFolder(result)
                "takeSharedPhotos" -> takeSharedPhotos(call.arguments as String, result)
                "generationService", "generationProgress" -> {
                    val update = call.method == "generationProgress"
                    val started = runCatching {
                        if (call.arguments == null) {
                            GenerationService.stop(this)
                        } else {
                            GenerationService.progress(
                                this, call.argument<String>("channel")!!, call.argument<String>("title")!!,
                                call.argument<String>("text")!!, call.argument<Int>("progress"), update,
                            )
                        }
                    }.isSuccess
                    result.success(started)
                    if (started && !update && call.arguments != null) {
                        runCatching { requestGenerationNotifications() }
                    }
                }
                "generationResult" -> {
                    runCatching {
                        GenerationService.result(
                            this, call.argument<String>("channel")!!, call.argument<String>("title")!!,
                            call.argument<String>("text")!!,
                        )
                    }
                    result.success(null)
                }
                "seal" -> background(result) { seal(call.arguments as String) }
                "open" -> background(result) { open(call.arguments as String) }
                "picturesDir" -> result.success(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES).absolutePath
                )
                "downloadsDir" -> result.success(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS).absolutePath
                )
                "hideStatusBar" -> {
                    window.insetsController?.run {
                        // 藏着时从顶上往下划，临时露出来，过一会儿自己收回去。
                        systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                        val bar = WindowInsets.Type.statusBars()
                        if (call.arguments as Boolean) hide(bar) else show(bar)
                    }
                    result.success(null)
                }
                "scanFiles" -> scan(call.arguments as List<String>) { result.success(null) }
                "hasPhotoAccess" -> result.success(hasPhotoAccess())
                "pickPhotos" -> pickPhotos(PhotoRequest(
                    result, File(call.argument<String>("directory")!!), call.argument<Boolean>("multiple") == true,
                ))
                "requestPhotoAccess" -> requestPhotoAccess(result)
                "trash" -> trash(call.arguments as List<String>, result)
                "share" -> share(call.arguments as String, result)
                "installUpdate" -> installUpdate(call.arguments as String, result)
                "openReleases" -> result.success(runCatching {
                    startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(call.arguments as String)))
                }.isSuccess)
                else -> result.notImplemented()
            }
        }
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        io.execute {
            val value = try {
                work()
            } catch (e: Exception) {
                null
            }
            main.post { result.success(value) }
        }
    }

    // 只把缓存中同包名、同签名且构建号更高的 APK 交给系统。安装仍需用户确认。
    @Suppress("DEPRECATION")
    private fun installUpdate(path: String, result: MethodChannel.Result) {
        io.execute {
            val apk = runCatching {
                val file = File(path).canonicalFile
                require(file.parentFile == File(cacheDir, "esora-updates").canonicalFile &&
                    file.extension == "apk")
                val flags = PackageManager.GET_SIGNING_CERTIFICATES
                val current = packageManager.getPackageInfo(packageName, flags)
                val next = requireNotNull(packageManager.getPackageArchiveInfo(file.path, flags))
                val signers = requireNotNull(current.signingInfo).apkContentsSigners.toSet()
                require(next.packageName == packageName && next.longVersionCode > current.longVersionCode &&
                    signers.isNotEmpty() && next.signingInfo?.apkContentsSigners?.toSet() == signers)
                FileProvider.getUriForFile(this, "$packageName.provider", file)
            }.getOrNull()
            main.post {
                if (apk == null) {
                    result.success("invalid")
                } else try {
                    if (!packageManager.canRequestPackageInstalls()) {
                        startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                        result.success("permission")
                    } else {
                        startActivity(Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(apk, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        })
                        result.success("opened")
                    }
                } catch (_: Exception) {
                    result.success(null)
                }
            }
        }
    }

    // ---- Keystore ----

    private val keyAlias = "esora_settings_v1"

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(keyAlias, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(
                keyAlias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return generator.generateKey()
    }

    /** base64(iv + ciphertext). */
    private fun seal(plain: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val out = cipher.iv + cipher.doFinal(plain.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(out, Base64.NO_WRAP)
    }

    private fun open(sealed: String): String? {
        val data = Base64.decode(sealed, Base64.NO_WRAP)
        if (data.size <= 12) return null
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val key = store.getKey(keyAlias, null) as? SecretKey ?: return null
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, data, 0, 12))
        return String(cipher.doFinal(data, 12, data.size - 12), Charsets.UTF_8)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (receiveShare(intent)) channel.invokeMethod("imagesShared", null)
    }

    override fun onResume() {
        super.onResume()
        GenerationService.clearResult(this)
    }

    override fun onDestroy() {
        GenerationService.stop(this)
        io.shutdown()
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    private fun receiveShare(intent: Intent): Boolean {
        if (intent.type?.startsWith("image/") != true ||
            intent.action !in listOf(Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE) ||
            intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return false
        val uris = runCatching {
            val images = linkedSetOf<Uri>()
            if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
                intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let { images.addAll(it) }
            } else {
                intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let { images.add(it) }
            }
            intent.clipData?.let { clip ->
                for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let { images.add(it) }
            }
            require(images.size in 1..16 && images.all { it.scheme == "content" })
            images.toList()
        }.getOrElse { emptyList() }
        incoming.addLast(uris)
        return true
    }

    // Keep URI grants native. Only copy into a fresh Flutter-owned cache directory.
    private fun takeSharedPhotos(directory: String, result: MethodChannel.Result) {
        val uris = incoming.removeFirstOrNull() ?: return result.success(null)
        io.execute {
            try {
                require(uris.isNotEmpty())
                var remaining = 128L * 1024 * 1024
                val paths = uris.mapIndexed { index, uri ->
                    val ext = when (contentResolver.getType(uri)) {
                        "image/jpeg" -> "jpg"
                        "image/webp" -> "webp"
                        "image/gif" -> "gif"
                        else -> "png"
                    }
                    val file = File(directory, "shared-$index.$ext")
                    checkNotNull(contentResolver.openInputStream(uri)).use { input ->
                        file.outputStream().use { output ->
                            val buffer = ByteArray(65536)
                            while (true) {
                                val n = input.read(buffer)
                                if (n < 0) break
                                remaining -= n
                                require(remaining >= 0)
                                output.write(buffer, 0, n)
                            }
                        }
                    }
                    require(file.length() > 0)
                    file.absolutePath
                }
                main.post { result.success(paths) }
            } catch (_: Exception) {
                main.post { result.error("photo_read", null, null) }
            }
        }
    }

    private fun chooseImageFolder(result: MethodChannel.Result) {
        if (folderResult != null) return result.error("busy", null, null)
        val picker = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            putExtra(DocumentsContract.EXTRA_INITIAL_URI, DocumentsContract.buildDocumentUri(
                "com.android.externalstorage.documents", "primary:Pictures"
            ))
        }
        folderResult = result
        try {
            startActivityForResult(picker, REQUEST_FOLDER)
        } catch (_: Exception) {
            folderResult = null
            result.error("unavailable", null, null)
        }
    }

    // The gallery and file history need filesystem paths, not arbitrary document providers.
    private fun finishFolderPick(code: Int, uri: Uri?) {
        val result = folderResult ?: return
        folderResult = null
        if (code != Activity.RESULT_OK || uri == null) return result.success(null)
        val path = runCatching {
            require(uri.authority == "com.android.externalstorage.documents")
            val id = DocumentsContract.getTreeDocumentId(uri)
            require(id.startsWith("primary:"))
            val parts = id.substringAfter(':').split('/')
            require(parts.size > 1 && parts.first() in listOf("Pictures", "DCIM"))
            require(parts.none { it.isBlank() || it == "." || it == ".." })
            val base = Environment.getExternalStoragePublicDirectory(parts.first()).canonicalFile
            val folder = File(base, parts.drop(1).joinToString("/")).canonicalFile
            require(folder.path.startsWith(base.path + "/"))
            folder.path
        }.getOrNull()
        if (path == null) result.error("invalid_folder", null, null) else result.success(path)
    }

    // ---- Media ----

    @Suppress("DEPRECATION")
    private fun pickPhotos(request: PhotoRequest) {
        // 界面语言可以与 Android 系统语言不同，交给 Flutter 按错误码显示提示。
        if (photoRequest != null) return request.result.error("busy", null, null)
        val pick = Intent(Intent.ACTION_PICK).setType("image/*").apply {
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, request.multiple)
        }
        // ACTION_PICK routes to the manufacturer's gallery. GET_CONTENT often opens DocumentsUI.
        val flags = PackageManager.MATCH_SYSTEM_ONLY or PackageManager.MATCH_DEFAULT_ONLY
        val gallery = packageManager.queryIntentActivities(pick, flags).firstOrNull()?.activityInfo
        val intents = buildList {
            if (gallery != null) add(Intent(pick).setPackage(gallery.packageName))
            if (Build.VERSION.SDK_INT >= 33) {
                add(Intent(MediaStore.ACTION_PICK_IMAGES).setType("image/*").apply {
                    if (request.multiple) {
                        putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, MediaStore.getPickImagesMaxLimit())
                    }
                })
            }
            add(pick)
        }
        photoRequest = request
        for (intent in intents) {
            try {
                startActivityForResult(intent, REQUEST_PICK_PHOTOS)
                return
            } catch (_: ActivityNotFoundException) {
                // The gallery may be disabled or absent.
            } catch (_: SecurityException) {
                // A vendor may restrict its gallery to system callers.
            }
        }
        photoRequest = null
        request.result.error("unavailable", null, null)
    }

    private fun finishPhotoPick(resultCode: Int, data: Intent?) {
        val request = photoRequest ?: return
        photoRequest = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            return request.result.success(emptyList<String>())
        }
        val uris = linkedSetOf<Uri>()
        data.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let { uris.add(it) }
        }
        data.data?.let { uris.add(it) }
        io.execute {
            try {
                require(uris.isNotEmpty())
                val selected = if (request.multiple) uris.toList() else listOf(uris.first())
                val paths = selected.mapIndexed { index, uri ->
                    require(uri.scheme == "content")
                    val name = runCatching {
                        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                            ?.use { if (it.moveToFirst()) it.getString(0) else null }
                    }.getOrNull()?.takeIf {
                        it.isNotBlank() && it != "." && it != ".." && '/' !in it && '\\' !in it
                    } ?: "photo-$index"
                    // Keep original PNG metadata and handle duplicate names in separate directories.
                    val dir = File(request.directory, index.toString())
                    check(dir.mkdir())
                    val file = File(dir, name)
                    checkNotNull(contentResolver.openInputStream(uri)).use { input ->
                        file.outputStream().use { output -> check(input.copyTo(output) > 0) }
                    }
                    file.absolutePath
                }
                main.post { request.result.success(paths) }
            } catch (_: Exception) {
                main.post { request.result.error("photo_read", null, null) }
            }
        }
    }

    /** Scans files so the gallery app sees them; calls back with each file's content uri (or null). */
    private fun scan(all: List<String>, done: (Map<String, Uri?>) -> Unit) {
        val paths = all.distinct()
        if (paths.isEmpty()) return done(emptyMap())
        val uris = HashMap<String, Uri?>()
        MediaScannerConnection.scanFile(applicationContext, paths.toTypedArray(), null) { path, uri ->
            synchronized(uris) {
                uris[path] = uri
                if (uris.size == paths.size) main.post { done(HashMap(uris)) }
            }
        }
    }

    private val photoPermission: String
        get() = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_IMAGES
        else Manifest.permission.READ_EXTERNAL_STORAGE

    private fun hasPhotoAccess(): Boolean =
        checkSelfPermission(photoPermission) == PackageManager.PERMISSION_GRANTED

    private fun requestPhotoAccess(result: MethodChannel.Result) {
        if (hasPhotoAccess()) return result.success(true)
        permissionResult?.success(false)
        permissionResult = result
        requestPermissions(arrayOf(photoPermission), REQUEST_PHOTOS)
    }

    // 通知授权只决定通知栏可见性。先启动服务，不让拒绝、关闭弹窗或旧系统阻塞生成。
    private fun requestGenerationNotifications() {
        if (Build.VERSION.SDK_INT < 33 || !hasWindowFocus() || permissionResult != null ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        ) return
        val prefs = getPreferences(MODE_PRIVATE)
        if (prefs.getBoolean("askedGenerationNotifications", false)) return
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATIONS)
        prefs.edit().putBoolean("askedGenerationNotifications", true).apply()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_NOTIFICATIONS) {
            if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
                runCatching { GenerationService.refresh(this) }
            }
            return
        }
        if (requestCode != REQUEST_PHOTOS) return
        permissionResult?.success(hasPhotoAccess())
        permissionResult = null
    }

    /**
     * Moves images to the system trash (restorable from the Photos app for 30 days).
     * Android asks the user to confirm. Returns the paths that were not moved.
     */
    private fun trash(paths: List<String>, result: MethodChannel.Result) {
        if (paths.isEmpty()) return result.success(emptyList<String>())
        // Scan first so files that were never indexed still get a media store row.
        scan(paths) {
            io.execute {
                val found = HashMap<String, Uri>()
                for (path in paths) imageUri(path)?.let { found[path] = it }
                main.post {
                    // Files outside the media store (not images) are deleted directly.
                    val failed = paths.filter { it !in found && !File(it).delete() }
                    if (found.isEmpty()) return@post result.success(failed)
                    try {
                        val request = MediaStore.createTrashRequest(contentResolver, found.values.toList(), true)
                        trashResult?.success(trashPaths)
                        trashResult = result
                        trashPaths = found.keys.toList() + failed
                        startIntentSenderForResult(request.intentSender, REQUEST_TRASH, null, 0, 0, 0)
                    } catch (e: Exception) {
                        result.success(paths)
                    }
                }
            }
        }
    }

    private fun imageUri(path: String): Uri? {
        val collection = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
        contentResolver.query(
            collection,
            arrayOf(MediaStore.MediaColumns._ID),
            "${MediaStore.MediaColumns.DATA} = ?",
            arrayOf(path),
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) return ContentUris.withAppendedId(collection, cursor.getLong(0))
        }
        return null
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_FOLDER) return finishFolderPick(resultCode, data?.data)
        if (requestCode == REQUEST_PICK_PHOTOS) return finishPhotoPick(resultCode, data)
        if (requestCode != REQUEST_TRASH) return
        val result = trashResult ?: return
        trashResult = null
        val paths = trashPaths
        if (resultCode != Activity.RESULT_OK) return result.success(paths)
        result.success(paths.filter { File(it).exists() })
    }

    /** Opens the share sheet for one file: app-private files go through the FileProvider, the rest through the media store. */
    private fun share(path: String, result: MethodChannel.Result) {
        val file = File(path)
        val type = when (file.extension.lowercase()) {
            "png" -> "image/png"
            "jpg", "jpeg" -> "image/jpeg"
            "webp" -> "image/webp"
            "zip" -> "application/zip"
            else -> "text/plain"
        }
        fun send(uri: Uri?) {
            if (uri == null) return result.success(false)
            val intent = Intent(Intent.ACTION_SEND).apply {
                this.type = type
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            result.success(runCatching {
                startActivity(Intent.createChooser(intent, null))
            }.isSuccess)
        }
        val private = path.startsWith(filesDir.parent ?: filesDir.path) || path.startsWith(cacheDir.path)
        if (private) {
            send(FileProvider.getUriForFile(this, "$packageName.provider", file))
        } else {
            scan(listOf(path)) { send(it[path]) }
        }
    }

    companion object {
        private const val REQUEST_PHOTOS = 0xE501
        private const val REQUEST_TRASH = 0xE502
        private const val REQUEST_PICK_PHOTOS = 0xE503
        private const val REQUEST_FOLDER = 0xE504
        private const val REQUEST_NOTIFICATIONS = 0xE505
    }
}
