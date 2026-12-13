package app.pockettavern.pocket_tavern

import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Parcelable
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private val pending = mutableListOf<Map<String, String>>()
    private var channel: MethodChannel? = null
    private var dartReady = false
    private var lightChannel: EventChannel? = null
    private var lightMotion: LightMotion? = null
    private var diagnostics: Diagnostics? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        diagnostics = Diagnostics(this, flutterEngine.dartExecutor.binaryMessenger)
        lightMotion = LightMotion(this)
        lightChannel = EventChannel(flutterEngine.dartExecutor.binaryMessenger, "deeply/light_motion").apply {
            setStreamHandler(lightMotion)
        }
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "deeply/incoming").apply {
            setMethodCallHandler { call, result ->
                if (call.method == "getPending") {
                    dartReady = true
                    result.success(pending.toList())
                    pending.clear()
                } else if (call.method == "pick") {
                    // 备份包可能很大（带图片），恢复时不限大小；其他导入仍按 30 MB 拦
                    pick(result, limit = if (call.argument<Boolean>("noLimit") == true) Long.MAX_VALUE else PICK_LIMIT)
                } else if (call.method == "saveFile") {
                    val path = call.argument<String>("path")
                    val name = call.argument<String>("name")
                    if (path == null || name == null) result.error("bad_args", "缺少 path 或 name", null)
                    else saveFile(result, File(path), name, call.argument<String>("mime") ?: "application/octet-stream")
                } else if (call.method == "pickMany") {
                    pick(result, multiple = true)
                } else if (call.method == "getAppIcon") {
                    result.success(currentIcon())
                } else if (call.method == "setAppIcon") {
                    val id = call.argument<String>("id") ?: "a"
                    if (id !in ICONS) {
                        result.error("bad_icon", id, null)
                    } else {
                        setIcon(id)
                        result.success(currentIcon())
                    }
                } else if (call.method == "appVersion") {
                    @Suppress("DEPRECATION")
                    val info = packageManager.getPackageInfo(packageName, 0)
                    result.success(info.versionName)
                } else if (call.method == "appBuild") {
                    @Suppress("DEPRECATION")
                    val info = packageManager.getPackageInfo(packageName, 0)
                    @Suppress("DEPRECATION")
                    val build = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        info.longVersionCode
                    } else {
                        info.versionCode.toLong()
                    }
                    result.success(build)
                } else if (call.method == "sha256File") {
                    sha256File(call.argument<String>("path"), result)
                } else if (call.method == "canInstallApk") {
                    try {
                        result.success(
                            Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                                packageManager.canRequestPackageInstalls()
                        )
                    } catch (_: Exception) {
                        result.error("install_permission_failed", null, null)
                    }
                } else if (call.method == "openInstallPermission") {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startActivity(
                                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.fromParts("package", packageName, null))
                            )
                        }
                        result.success(null)
                    } catch (_: Exception) {
                        result.error("install_settings_failed", null, null)
                    }
                } else if (call.method == "updateDownloadStart") {
                    val urls = call.argument<List<String>>("urls").orEmpty()
                    val sha = call.argument<String>("sha256")
                    val code = call.argument<Int>("versionCode")
                    val name = call.argument<String>("versionName") ?: ""
                    if (urls.isEmpty() || sha == null || code == null) {
                        result.error("bad_args", "缺少下载地址、校验码或版本号", null)
                    } else {
                        askNotificationPermission()
                        worker.execute {
                            val out: Map<String, Any?> = try {
                                UpdateDownloads.start(this@MainActivity, urls, sha, code, name)
                            } catch (e: Exception) {
                                // 有的系统把「下载管理」停用了：如实报，Dart 侧改走 App 内下载
                                mapOf("state" to "unavailable", "reason" to "系统下载服务用不了（${e.javaClass.simpleName}${e.message?.let { "：$it" } ?: ""}）")
                            }
                            runOnUiThread { result.success(out) }
                        }
                    }
                } else if (call.method == "updateDownloadStatus") {
                    worker.execute {
                        val out: Map<String, Any?> = try {
                            UpdateDownloads.status(this@MainActivity)
                        } catch (e: Exception) {
                            mapOf("state" to "unavailable", "reason" to "读不到下载状态（${e.javaClass.simpleName}）")
                        }
                        runOnUiThread { result.success(out) }
                    }
                } else if (call.method == "updateDownloadCancel") {
                    try {
                        UpdateDownloads.cancel(this@MainActivity)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("cancel_failed", "取消下载没成功：${e.javaClass.simpleName}${e.message?.let { "：$it" } ?: ""}", null)
                    }
                } else if (call.method == "updateDownloadInstall") {
                    try {
                        result.success(UpdateDownloads.install(this@MainActivity))
                    } catch (e: Exception) {
                        result.error("install_failed", "拉起安装没成功：${e.javaClass.simpleName}${e.message?.let { "：$it" } ?: ""}", null)
                    }
                } else if (call.method == "installApk") {
                    installApk(call.argument<String>("path"), result)
                } else if (call.method == "shareKnowledge") {
                    shareKnowledge(call.argument<String>("name"), call.argument<String>("text"), result)
                } else if (call.method == "pdfText") {
                    val bytes = call.argument<ByteArray>("bytes") ?: ByteArray(0)
                    worker.execute {
                        val out: Map<String, String> = try {
                            com.tom_roush.pdfbox.android.PDFBoxResourceLoader.init(applicationContext)
                            com.tom_roush.pdfbox.pdmodel.PDDocument.load(bytes).use { doc ->
                                mapOf("text" to com.tom_roush.pdfbox.text.PDFTextStripper().getText(doc))
                            }
                        } catch (_: com.tom_roush.pdfbox.pdmodel.encryption.InvalidPasswordException) {
                            mapOf("error" to "password")
                        } catch (e: Throwable) {
                            Log.w(TAG, "pdf text failed", e)
                            mapOf("error" to "broken")
                        }
                        runOnUiThread { result.success(out) }
                    }
                } else if (call.method == "decode") {
                    // 附件里的 GBK / GB18030 文字（Dart 没有这类解码器）
                    try {
                        val bytes = call.argument<ByteArray>("bytes") ?: ByteArray(0)
                        val name = call.argument<String>("charset") ?: "GB18030"
                        result.success(String(bytes, java.nio.charset.Charset.forName(name)))
                    } catch (_: Exception) {
                        result.success(null)
                    }
                } else if (call.method == "unseal") {
                    val kind = call.argument<Int>("kind") ?: 0
                    val data = call.argument<ByteArray>("data") ?: ByteArray(0)
                    worker.execute {
                        val out = ShieldBridge.unseal(applicationContext, kind, data)
                        runOnUiThread { result.success(out) }
                    }
                } else {
                    result.notImplemented()
                }
            }
        }
    }

    private fun iconComponent(id: String) =
        android.content.ComponentName(packageName, "app.pockettavern.pocket_tavern.Icon${id.uppercase()}")

    /// 现在桌面上是哪个版本：manifest 默认只有 A 启用，切换过就以 PackageManager 的记录为准。
    private fun currentIcon(): String = ICONS.firstOrNull { id ->
        when (packageManager.getComponentEnabledSetting(iconComponent(id))) {
            android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_ENABLED -> true
            android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DEFAULT -> id == "a"
            else -> false
        }
    } ?: "a"

    /// 先启用新的再停用旧的，任何时刻桌面上至少有一个入口；DONT_KILL_APP 让当前界面不被关掉。
    private fun setIcon(id: String) {
        val pm = packageManager
        val flags = android.content.pm.PackageManager.DONT_KILL_APP
        pm.setComponentEnabledSetting(iconComponent(id), android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_ENABLED, flags)
        for (other in ICONS) {
            if (other == id) continue
            pm.setComponentEnabledSetting(iconComponent(other), android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DISABLED, flags)
        }
    }

    private var pickResult: MethodChannel.Result? = null
    private var pickMultiple = false
    private var pickLimit = PICK_LIMIT
    private var saveResult: MethodChannel.Result? = null
    private var saveSource: File? = null

    private fun updateApk(path: String?): File {
        val root = File(cacheDir, "update").canonicalFile
        val file = File(path ?: throw IOException()).canonicalFile
        if (file.parentFile != root || file.extension != "apk" || !file.isFile) {
            throw IOException("Invalid update APK")
        }
        return file
    }

    private fun sha256File(path: String?, result: MethodChannel.Result) {
        worker.execute {
            try {
                val digest = MessageDigest.getInstance("SHA-256")
                updateApk(path).inputStream().use { input ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val count = input.read(buffer)
                        if (count == -1) break
                        digest.update(buffer, 0, count)
                    }
                }
                val hex = digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
                runOnUiThread { result.success(hex) }
            } catch (_: Exception) {
                runOnUiThread { result.error("apk_hash_failed", null, null) }
            }
        }
    }

    private fun installApk(path: String?, result: MethodChannel.Result) {
        try {
            val file = updateApk(path)
            val uri = FileProvider.getUriForFile(this, "$packageName.knowledge-share", file)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            result.success(null)
        } catch (_: Exception) {
            result.error("install_apk_failed", null, null)
        }
    }

    private fun shareKnowledge(name: String?, text: String?, result: MethodChannel.Result) {
        if (name.isNullOrBlank() || !name.endsWith(".md") || name.contains('/') || name.contains('\\') || text == null) {
            result.error("share_failed", null, null)
            return
        }
        worker.execute {
            try {
                val root = File(cacheDir, "knowledge-share")
                val cutoff = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
                root.listFiles()?.filter { it.lastModified() < cutoff }?.forEach { it.deleteRecursively() }
                val directory = File(root, UUID.randomUUID().toString())
                if (!directory.mkdirs()) throw IOException()
                val file = File(directory, name).apply { writeText(text, Charsets.UTF_8) }
                val uri = FileProvider.getUriForFile(this, "$packageName.knowledge-share", file)
                runOnUiThread {
                    try {
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = "text/markdown"
                            putExtra(Intent.EXTRA_STREAM, uri)
                            clipData = ClipData.newUri(contentResolver, name, uri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(Intent.createChooser(send, null))
                        result.success(null)
                    } catch (_: Exception) {
                        result.error("share_failed", null, null)
                    }
                }
            } catch (_: Exception) {
                runOnUiThread { result.error("share_failed", null, null) }
            }
        }
    }

    /// 自己开系统文件选择器再自己读：分身微信等别的空间里的文件，第三方选择插件读不到会悄悄失败。
    /// 让用户在系统「保存到」里选位置，再把 [source] 按流拷过去：文件不经过 Dart 内存，多大都行。
    /// 结果：用户取消 → null；写完 → {"saved": true}；失败 → {"error": 原因}。
    private fun saveFile(result: MethodChannel.Result, source: File, name: String, mime: String) {
        if (saveResult != null) {
            result.success(mapOf("error" to "上一次保存还没结束"))
            return
        }
        if (!source.isFile) {
            result.success(mapOf("error" to "要保存的文件不存在：${source.path}"))
            return
        }
        saveResult = result
        saveSource = source
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mime
            putExtra(Intent.EXTRA_TITLE, name)
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, SAVE_REQUEST)
        } catch (e: Exception) {
            saveResult = null
            saveSource = null
            result.success(mapOf("error" to "打不开系统的保存页（${e.javaClass.simpleName}）"))
        }
    }

    private fun finishSave(resultCode: Int, data: Intent?) {
        val result = saveResult ?: return
        val source = saveSource
        saveResult = null
        saveSource = null
        val target = data?.data
        if (resultCode != RESULT_OK || target == null || source == null) {
            result.success(null)
            return
        }
        worker.execute {
            val outcome: Map<String, Any> = try {
                val output = contentResolver.openOutputStream(target, "w") ?: throw IOException("系统没给可写的位置")
                output.use { out -> source.inputStream().use { it.copyTo(out) } }
                mapOf("saved" to true)
            } catch (e: Exception) {
                Log.w(TAG, "save failed: $target", e)
                mapOf("error" to "写入失败（${e.javaClass.simpleName}${e.message?.let { "：$it" } ?: ""}）")
            }
            runOnUiThread { result.success(outcome) }
        }
    }

    private fun pick(result: MethodChannel.Result, multiple: Boolean = false, limit: Long = PICK_LIMIT) {
        if (pickResult != null) {
            result.success(null)
            return
        }
        pickResult = result
        pickMultiple = multiple
        pickLimit = limit
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            if (multiple) putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, PICK_REQUEST)
        } catch (_: Exception) {
            pickResult = null
            if (multiple) {
                result.error("picker_unavailable", "打不开文件选择器", null)
            } else {
                result.success(mapOf("error" to "打不开文件选择器"))
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == SAVE_REQUEST) {
            finishSave(resultCode, data)
            return
        }
        if (requestCode != PICK_REQUEST) return
        val result = pickResult ?: return
        val multiple = pickMultiple
        val limit = pickLimit
        pickResult = null
        if (resultCode != RESULT_OK || data == null) {
            result.success(null)
            return
        }
        if (multiple) {
            val clip = data.clipData
            val uris: List<Uri?> = if (clip != null && clip.itemCount > 0) {
                List(clip.itemCount) { clip.getItemAt(it).uri }
            } else {
                listOfNotNull(data.data)
            }
            worker.execute {
                val items = uris.map { uri ->
                    if (uri == null) mapOf("error" to "读不了这个文件", "name" to "文件")
                    else copyPicked(uri, data.type, includeName = true, limit = limit)
                }
                runOnUiThread {
                    if (isDestroyed) items.forEach(::discard) else result.success(items)
                }
            }
            return
        }
        val uri = data.data
        if (uri == null) {
            result.success(null)
            return
        }
        worker.execute {
            val item = copyPicked(uri, data.type, limit = limit)
            runOnUiThread { result.success(item) }
        }
    }

    private fun copyPicked(uri: Uri, mime: String?, includeName: Boolean = false, limit: Long = PICK_LIMIT): Map<String, String> {
        val error = try {
            return copyIncoming(uri, mime, picked = true, limit = limit)
        } catch (_: TooLarge) {
            "文件太大了（超过 ${limit / 1024 / 1024} MB）"
        } catch (e: Exception) {
            Log.w(TAG, "pick failed: $uri", e)
            // 分身空间（如分身微信）里的文件，部分系统选择器只给一个空地址，谁也读不到
            val emptyDoc = uri.lastPathSegment?.substringAfter(':', "x").isNullOrEmpty()
            if (emptyDoc) {
                "系统没把这个文件交给 Deeply，分身微信里的文件常会这样。技能可以复制文字，点「导入 › 粘贴文字」"
            } else {
                "读不了这个文件（${e.javaClass.simpleName}）"
            }
        }
        if (!includeName) return mapOf("error" to error)
        val name = (if (uri.scheme == "content") displayName(uri) else null)
            ?: uri.lastPathSegment?.let(::safeName) ?: "文件"
        return mapOf("error" to error, "name" to name)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) receive(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        receive(intent)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channel?.setMethodCallHandler(null)
        channel = null
        dartReady = false
        lightMotion?.stop()
        lightMotion = null
        lightChannel?.setStreamHandler(null)
        lightChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        worker.shutdownNow()
        pending.forEach(::discard)
        pending.clear()
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    private fun askNotificationPermission() {
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), NOTIFY_REQUEST)
        }
    }

    private fun receive(intent: Intent) {
        val action = intent.action
        if (action == UpdateDownloads.ACTION_INSTALL) {
            // 用户点了「下载好了，点一下安装」的通知：此时 App 在前台，可以直接拉起安装
            runCatching { UpdateDownloads.install(this) }
            return
        }
        if (action != Intent.ACTION_VIEW && action != Intent.ACTION_SEND) return
        worker.execute {
            val item = try {
                val uri = if (action == Intent.ACTION_VIEW) {
                    intent.data
                } else {
                    (intent.getParcelableExtra<Parcelable>(Intent.EXTRA_STREAM) as? Uri)
                        ?: intent.data ?: intent.clipData?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.uri
                }
                require(uri != null && (uri.scheme == "content" || uri.scheme == "file"))
                copyIncoming(uri, intent.type)
            } catch (_: TooLarge) {
                mapOf("error" to "文件太大了（超过 30 MB）")
            } catch (_: Exception) {
                mapOf("error" to "这个文件 Deeply 读不了")
            }
            runOnUiThread {
                if (isDestroyed) {
                    discard(item)
                } else {
                    pending.add(item)
                    if (dartReady) channel?.invokeMethod("pendingChanged", null)
                }
            }
        }
    }

    private fun copyIncoming(uri: Uri, mime: String?, picked: Boolean = false, limit: Long = PICK_LIMIT): Map<String, String> {
        // 用户在系统选择器里亲手选的文件：有些系统（如分身空间）直接给 file:// 路径，且不在本机主存储下
        val source = if (uri.scheme == "file") (if (picked) pickedFileUri(uri) else sharedFileUri(uri)) else uri
        val segment = source.lastPathSegment?.let(::safeName)
        val name = if (source.scheme == "file") {
            segment
        } else {
            // 文档提供方的 URI 末段通常是文档 ID，显示名称才是原文件名。
            displayName(source) ?: segment?.takeIf { '.' in it }
        } ?: (System.currentTimeMillis().toString() + if (mime == "text/markdown") ".md" else "")
        val incoming = File(cacheDir, "incoming")
        incoming.mkdirs()
        val dir = File(incoming, UUID.randomUUID().toString())
        if (!dir.mkdir()) throw IOException()
        val file = File(dir, name.takeIf { it.toByteArray().size <= 255 } ?: "incoming")
        try {
            val input = open(source)
            input.use {
                file.outputStream().use { output ->
                    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                    var total = 0L
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        if (total > limit) throw TooLarge()
                        output.write(buffer, 0, count)
                    }
                }
            }
            return mapOf("path" to file.absolutePath, "name" to name)
        } catch (e: Exception) {
            file.delete()
            dir.delete()
            throw e
        }
    }

    /// 依次试几种读法：不同厂商的文档提供方只实现了其中一部分。
    private fun open(uri: Uri): java.io.InputStream {
        if (uri.scheme == "file") return File(uri.path ?: throw IOException("no path")).inputStream()
        var last: Exception? = null
        for (way in 0..2) {
            try {
                val s = when (way) {
                    0 -> contentResolver.openInputStream(uri)
                    1 -> contentResolver.openAssetFileDescriptor(uri, "r")?.createInputStream()
                    else -> contentResolver.openTypedAssetFileDescriptor(uri, "*/*", null)?.createInputStream()
                }
                if (s != null) return s
            } catch (e: Exception) {
                if (e is SecurityException && way == 0) throw e
                last = e
            }
        }
        throw last ?: IOException("provider returned no stream")
    }

    /// 选择器给的 file:// ：只拒绝本应用自己的私有目录，其余按用户的选择读。
    private fun pickedFileUri(uri: Uri): Uri {
        val file = File(uri.path ?: throw IOException("no path")).canonicalFile
        val own = File(applicationInfo.dataDir).canonicalFile
        if (file.startsWith(own) || file.path.startsWith("/data/")) throw IOException("private path")
        return Uri.fromFile(file)
    }

    @Suppress("DEPRECATION")
    private fun sharedFileUri(uri: Uri): Uri {
        val file = File(uri.path ?: throw IOException()).canonicalFile
        val shared = Environment.getExternalStorageDirectory().canonicalFile
        val relative = file.relativeToOrNull(shared) ?: throw IOException()
        // file:// 没有临时读取授权，只接受共享存储上的公开路径。
        val first = relative.path.substringBefore(File.separatorChar)
        if (first.isEmpty() || first == ".." || first.equals("Android", true)) {
            throw IOException()
        }
        return Uri.fromFile(file)
    }

    private fun displayName(uri: Uri): String? = try {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            val column = it.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (column >= 0 && it.moveToFirst()) it.getString(column)?.let(::safeName) else null
        }
    } catch (_: Exception) {
        null
    }

    private fun safeName(name: String): String? = name.substringAfterLast('/').substringAfterLast('\\')
        .takeIf { it.isNotBlank() && it != "." && it != ".." && '\u0000' !in it }

    private fun discard(item: Map<String, String>) {
        val file = item["path"]?.let(::File) ?: return
        file.delete()
        file.parentFile?.delete()
    }

    private class TooLarge : IOException()

    private companion object {
        const val PICK_REQUEST = 4242
        const val SAVE_REQUEST = 4243
        const val NOTIFY_REQUEST = 4244
        const val PICK_LIMIT = 30L * 1024 * 1024
        val ICONS = listOf("a", "b", "c", "d", "e", "f", "g")
        const val TAG = "Deeply"
    }
}
