package app.pockettavern.pocket_tavern

import android.app.Activity
import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.app.usage.UsageStatsManager
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.os.Debug
import android.os.PowerManager
import android.os.StatFs
import android.provider.Settings
import android.webkit.WebView
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/// 报错检测的原生一侧：只读「这台手机和 App 进程的状况」，不碰任何用户内容。
///
/// - environment：机型、系统、内存、存储、省电/后台限制、WebView 版本、屏幕与动画设置、网络类型。
/// - exitReasons：系统记下的本 App 最近几次进程退出原因（Android 11+）。闪退、ANR（卡死被系统杀）、
///   内存不足被杀、用户划掉，都在这里分得清——Dart 侧自己记不到「整个进程没了」的那一下。
/// - share：把生成好的报告文件交给系统分享（邮箱等），附件走 FileProvider。
class Diagnostics(private val activity: Activity, messenger: BinaryMessenger) {
    private val worker = Executors.newSingleThreadExecutor()
    private val channel = MethodChannel(messenger, "deeply/diag")

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "environment" -> background(result) { environment() }
                "exitReasons" -> background(result) { exitReasons() }
                "share" -> share(
                    call.argument<String>("path"),
                    call.argument<String>("email"),
                    call.argument<String>("subject") ?: "",
                    call.argument<String>("text") ?: "",
                    result,
                )
                else -> result.notImplemented()
            }
        }
    }

    private fun background(result: MethodChannel.Result, block: () -> Any?) {
        worker.execute {
            val out = try {
                Result.success(block())
            } catch (e: Throwable) {
                Result.failure(e)
            }
            activity.runOnUiThread {
                out.fold(
                    { result.success(it) },
                    // 原样把异常类名和原话交回 Dart，报告里如实写「这一项读不到：原因」
                    { result.error("diag_failed", "${it.javaClass.simpleName}: ${it.message ?: ""}", null) },
                )
            }
        }
    }

    /// 每一项单独 try：某个系统接口在某些 ROM 上抛异常，只让那一项写「读不到：原因」，不拖垮整份报告。
    private fun environment(): Map<String, Any?> {
        val out = linkedMapOf<String, Any?>()
        fun put(key: String, read: () -> Any?) {
            out[key] = try {
                read()
            } catch (e: Throwable) {
                "读不到（${e.javaClass.simpleName}${e.message?.let { "：$it" } ?: ""}）"
            }
        }
        val ctx: Context = activity
        val am = ctx.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager

        put("manufacturer") { Build.MANUFACTURER }
        put("brand") { Build.BRAND }
        put("model") { Build.MODEL }
        put("device") { Build.DEVICE }
        put("androidRelease") { Build.VERSION.RELEASE }
        put("sdkInt") { Build.VERSION.SDK_INT }
        put("securityPatch") { Build.VERSION.SECURITY_PATCH }
        put("romDisplay") { Build.DISPLAY }
        put("romIncremental") { Build.VERSION.INCREMENTAL }
        put("abis") { Build.SUPPORTED_ABIS.joinToString(", ") }
        put("hardware") { Build.HARDWARE }
        put("socModel") { if (Build.VERSION.SDK_INT >= 31) "${Build.SOC_MANUFACTURER} ${Build.SOC_MODEL}" else null }

        put("appVersion") {
            @Suppress("DEPRECATION")
            val info = ctx.packageManager.getPackageInfo(ctx.packageName, 0)
            @Suppress("DEPRECATION")
            val code = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
            "${info.versionName} ($code)"
        }
        put("installer") {
            if (Build.VERSION.SDK_INT >= 30) ctx.packageManager.getInstallSourceInfo(ctx.packageName).installingPackageName
            else @Suppress("DEPRECATION") ctx.packageManager.getInstallerPackageName(ctx.packageName)
        }

        // 内存：整机 + 本进程。闪退常见原因之一是被系统按内存杀掉。
        val mem = ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
        put("ramTotalMb") { mem.totalMem / MB }
        put("ramAvailMb") { mem.availMem / MB }
        put("ramLowThresholdMb") { mem.threshold / MB }
        put("ramLowNow") { mem.lowMemory }
        put("heapClassMb") { am.memoryClass }
        put("heapLargeClassMb") { am.largeMemoryClass }
        put("lowRamDevice") { am.isLowRamDevice }
        put("processPssMb") {
            val info = Debug.MemoryInfo().also { Debug.getMemoryInfo(it) }
            info.totalPss / 1024
        }
        put("javaHeapUsedMb") { (Runtime.getRuntime().totalMemory() - Runtime.getRuntime().freeMemory()) / MB }
        put("nativeHeapUsedMb") { Debug.getNativeHeapAllocatedSize() / MB }

        // 存储：手机快满时数据库写不进去、图片解码失败，都会表现成卡或闪退。
        put("storageFreeMb") { StatFs(ctx.filesDir.path).let { it.availableBytes / MB } }
        put("storageTotalMb") { StatFs(ctx.filesDir.path).let { it.totalBytes / MB } }
        put("appFilesMb") { dirSize(ctx.filesDir) / MB }
        put("appCacheMb") { dirSize(ctx.cacheDir) / MB }

        // 后台与省电：OPPO/vivo/小米的后台限制是「切出去回来就重启/卡住」的常见原因。
        put("powerSaveMode") { pm.isPowerSaveMode }
        put("ignoringBatteryOptimizations") { pm.isIgnoringBatteryOptimizations(ctx.packageName) }
        put("backgroundRestricted") { if (Build.VERSION.SDK_INT >= 28) am.isBackgroundRestricted else null }
        put("standbyBucket") {
            if (Build.VERSION.SDK_INT >= 28) {
                when (val b = (ctx.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager).appStandbyBucket) {
                    UsageStatsManager.STANDBY_BUCKET_ACTIVE -> "active"
                    UsageStatsManager.STANDBY_BUCKET_WORKING_SET -> "working_set"
                    UsageStatsManager.STANDBY_BUCKET_FREQUENT -> "frequent"
                    UsageStatsManager.STANDBY_BUCKET_RARE -> "rare"
                    45 -> "restricted"
                    else -> b.toString()
                }
            } else null
        }
        put("thermalStatus") { if (Build.VERSION.SDK_INT >= 29) pm.currentThermalStatus else null }
        put("batteryPercent") {
            (ctx.getSystemService(Context.BATTERY_SERVICE) as BatteryManager).getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
        }

        // 渲染相关：WebView 太旧会让插件面板白屏/卡；动画缩放、刷新率影响「卡」的体感。
        put("webViewPackage") {
            if (Build.VERSION.SDK_INT >= 26) WebView.getCurrentWebViewPackage()?.let { "${it.packageName} ${it.versionName}" } else null
        }
        put("refreshRateHz") {
            @Suppress("DEPRECATION")
            activity.windowManager.defaultDisplay.refreshRate
        }
        put("screen") {
            val dm = ctx.resources.displayMetrics
            "${dm.widthPixels}x${dm.heightPixels} @${dm.densityDpi}dpi"
        }
        put("fontScale") { ctx.resources.configuration.fontScale }
        put("animatorScale") { Settings.Global.getFloat(ctx.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) }
        put("darkUi") {
            (ctx.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK) ==
                android.content.res.Configuration.UI_MODE_NIGHT_YES
        }

        // 网络：只看「有没有网、什么类型、系统验证过没有」，不看连到哪、IP 是什么。
        put("network") {
            val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val caps = cm.getNetworkCapabilities(cm.activeNetwork)
            if (caps == null) "无网络"
            else buildList {
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) add("Wi-Fi")
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) add("移动数据")
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) add("VPN")
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) add("有线")
                add(if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) "已验证可上网" else "未通过系统联网验证")
                if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)) add("计流量")
                add("下行约 ${caps.linkDownstreamBandwidthKbps / 1000} Mbps")
            }.joinToString("，")
        }
        return out
    }

    /// 系统记下的最近 16 次退出。ANR 的线程堆栈只取前 120 行（只有代码位置，没有用户内容）。
    private fun exitReasons(): List<Map<String, Any?>> {
        if (Build.VERSION.SDK_INT < 30) return emptyList()
        val am = activity.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        return am.getHistoricalProcessExitReasons(activity.packageName, 0, 16).map { info ->
            val trace = if (info.reason == ApplicationExitInfo.REASON_ANR) {
                try {
                    info.traceInputStream?.bufferedReader()?.useLines { lines -> lines.take(120).joinToString("\n") }
                } catch (e: Throwable) {
                    "读不到 ANR 堆栈（${e.javaClass.simpleName}）"
                }
            } else null
            mapOf(
                "time" to info.timestamp,
                "reason" to reasonName(info.reason),
                "status" to info.status,
                "importance" to importanceName(info.importance),
                "description" to info.description,
                "pssMb" to info.pss / 1024,
                "rssMb" to info.rss / 1024,
                "process" to info.processName,
                "trace" to trace,
            )
        }
    }

    private fun share(path: String?, email: String?, subject: String, text: String, result: MethodChannel.Result) {
        val src = path?.let { File(it) }
        if (src == null || !src.isFile) {
            result.error("share_failed", "报告文件不存在：$path", null)
            return
        }
        try {
            // 拷进 FileProvider 允许的目录；旧报告一天后清掉
            val root = File(activity.cacheDir, "diag-share")
            val cutoff = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
            root.listFiles()?.filter { it.lastModified() < cutoff }?.forEach { it.deleteRecursively() }
            root.mkdirs()
            val file = File(root, src.name)
            src.copyTo(file, overwrite = true)
            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.knowledge-share", file)
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                if (!email.isNullOrBlank()) putExtra(Intent.EXTRA_EMAIL, arrayOf(email))
                putExtra(Intent.EXTRA_SUBJECT, subject)
                putExtra(Intent.EXTRA_TEXT, text)
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = ClipData.newUri(activity.contentResolver, file.name, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            activity.startActivity(Intent.createChooser(send, "把报告发给我们"))
            result.success(null)
        } catch (e: Exception) {
            result.error("share_failed", "${e.javaClass.simpleName}: ${e.message ?: ""}", null)
        }
    }

    private fun dirSize(dir: File): Long = dir.walkTopDown().filter { it.isFile }.sumOf { it.length() }

    private fun reasonName(r: Int): String = when (r) {
        ApplicationExitInfo.REASON_EXIT_SELF -> "自己退出"
        ApplicationExitInfo.REASON_SIGNALED -> "被信号结束"
        ApplicationExitInfo.REASON_LOW_MEMORY -> "内存不足被系统杀"
        ApplicationExitInfo.REASON_CRASH -> "闪退（Java/Kotlin 崩溃）"
        ApplicationExitInfo.REASON_CRASH_NATIVE -> "闪退（原生层崩溃）"
        ApplicationExitInfo.REASON_ANR -> "卡死无响应（ANR）"
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "启动初始化失败"
        ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "权限变更"
        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "资源占用过高被杀"
        ApplicationExitInfo.REASON_USER_REQUESTED -> "用户强行停止/划掉"
        ApplicationExitInfo.REASON_USER_STOPPED -> "用户停止"
        ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "依赖进程退出"
        ApplicationExitInfo.REASON_OTHER -> "系统其他原因（常见于厂商后台清理）"
        ApplicationExitInfo.REASON_FREEZER -> "被系统冻结后结束"
        ApplicationExitInfo.REASON_PACKAGE_STATE_CHANGE -> "应用状态变更"
        ApplicationExitInfo.REASON_PACKAGE_UPDATED -> "应用更新"
        else -> "未知（$r）"
    }

    private fun importanceName(i: Int): String = when {
        i <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND -> "前台"
        i <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_VISIBLE -> "可见"
        i <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_SERVICE -> "后台服务"
        i <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_CACHED -> "后台缓存"
        else -> "已不在（$i）"
    }

    companion object {
        private const val MB = 1024L * 1024L
    }
}
