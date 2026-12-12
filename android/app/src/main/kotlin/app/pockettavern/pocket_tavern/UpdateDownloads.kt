package app.pockettavern.pocket_tavern

import android.app.DownloadManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.FileProvider
import java.io.File
import java.io.IOException
import java.security.MessageDigest

/**
 * 后台下载更新：交给系统下载服务（DownloadManager），App 切走、关掉弹窗都照常下，通知栏有进度。
 *
 * 下完由 [UpdateDownloadReceiver] 核对 sha256：对上了才发「点一下安装」的通知，对不上删掉并记下原因。
 * 系统下载自己的「下载完成」通知不显示（点它会绕过校验直接装），完成提示只走我们自己的通知。
 * 一条地址失败就换清单里的下一条（镜像），全失败才算失败。状态存在 SharedPreferences，App 重启也接得上。
 */
object UpdateDownloads {
    const val ACTION_INSTALL = "app.pockettavern.pocket_tavern.INSTALL_UPDATE"
    private const val PREFS = "deeply_update_download"
    private const val CHANNEL = "update"
    private const val NOTIFY_ID = 4301

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** 下载到 App 自己的外部目录（系统下载服务只能写外部存储；这个目录不需要存储权限，卸载即删）。 */
    fun dir(ctx: Context): File = File(ctx.getExternalFilesDir(null) ?: throw IOException("外部存储不可用"), "update")

    fun file(ctx: Context, versionCode: Int) = File(dir(ctx), "Deeply-$versionCode.apk")

    /** 开始下载；同一版本已经在下或已下好就不重复开。返回当前状态。 */
    fun start(ctx: Context, urls: List<String>, sha256: String, versionCode: Int, versionName: String): Map<String, Any?> {
        val p = prefs(ctx)
        if (p.getInt("versionCode", -1) == versionCode && p.getString("sha256", null) == sha256) {
            val now = status(ctx)
            if (now["state"] in setOf("running", "pending", "paused", "verifying", "verified")) return now
        }
        cancel(ctx)
        dir(ctx).mkdirs()
        dir(ctx).listFiles()?.forEach { it.delete() }
        p.edit()
            .putInt("versionCode", versionCode)
            .putString("versionName", versionName)
            .putString("sha256", sha256)
            .putString("urls", urls.joinToString("\n"))
            .putInt("urlIndex", 0)
            .putString("state", "running")
            .remove("reason")
            .apply()
        enqueue(ctx, 0)
        return status(ctx)
    }

    private fun enqueue(ctx: Context, index: Int) {
        val p = prefs(ctx)
        val urls = p.getString("urls", "")!!.split("\n").filter { it.isNotBlank() }
        val versionCode = p.getInt("versionCode", 0)
        val target = file(ctx, versionCode)
        target.delete()
        val request = DownloadManager.Request(Uri.parse(urls[index]))
            .setTitle("Deeply ${p.getString("versionName", "")} 更新")
            .setDescription("下载完会提醒你安装")
            .setMimeType("application/vnd.android.package-archive")
            .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE)
            .setDestinationUri(Uri.fromFile(target))
        val id = manager(ctx).enqueue(request)
        p.edit().putLong("id", id).putInt("urlIndex", index).putString("state", "running").apply()
    }

    private fun manager(ctx: Context) = ctx.getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager

    fun cancel(ctx: Context) {
        val p = prefs(ctx)
        val id = p.getLong("id", -1)
        if (id >= 0) runCatching { manager(ctx).remove(id) }
        p.edit().remove("id").putString("state", "none").apply()
        (ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(NOTIFY_ID)
    }

    /** state：none / running / pending / paused / verifying / verified / failed。 */
    fun status(ctx: Context): Map<String, Any?> {
        val p = prefs(ctx)
        val base = mutableMapOf<String, Any?>(
            "versionCode" to p.getInt("versionCode", -1),
            "state" to (p.getString("state", "none") ?: "none"),
            "reason" to p.getString("reason", null),
        )
        val state = base["state"]
        if (state == "verified") base["path"] = file(ctx, p.getInt("versionCode", 0)).absolutePath
        if (state != "running") return base
        val id = p.getLong("id", -1)
        manager(ctx).query(DownloadManager.Query().setFilterById(id)).use { c ->
            if (c == null || !c.moveToFirst()) {
                // 下载记录被系统或用户清掉了（比如在系统下载管理里删了）
                p.edit().putString("state", "failed").putString("reason", "下载任务不见了，可能在系统下载管理里被删掉了").apply()
                return base + mapOf("state" to "failed", "reason" to "下载任务不见了，可能在系统下载管理里被删掉了")
            }
            val done = c.getLong(c.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR))
            val total = c.getLong(c.getColumnIndexOrThrow(DownloadManager.COLUMN_TOTAL_SIZE_BYTES))
            val s = c.getInt(c.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS))
            val reason = c.getInt(c.getColumnIndexOrThrow(DownloadManager.COLUMN_REASON))
            base["downloaded"] = done
            base["total"] = total
            base["state"] = when (s) {
                DownloadManager.STATUS_PENDING -> "pending"
                DownloadManager.STATUS_PAUSED -> "paused"
                // 成功 / 失败由广播接收器收尾（校验、换镜像）；这一刻还没处理完就先报 verifying / running
                DownloadManager.STATUS_SUCCESSFUL -> "verifying"
                else -> "running"
            }
            if (s == DownloadManager.STATUS_PAUSED) base["reason"] = pausedReason(reason)
        }
        return base
    }

    /** 系统下载完成（成功或失败）时由接收器调用，在后台线程跑。 */
    fun onComplete(ctx: Context, id: Long) {
        val p = prefs(ctx)
        if (p.getLong("id", -2) != id) return
        val (status, reason) = manager(ctx).query(DownloadManager.Query().setFilterById(id)).use { c ->
            if (c == null || !c.moveToFirst()) return@use DownloadManager.STATUS_FAILED to -1
            c.getInt(c.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS)) to
                c.getInt(c.getColumnIndexOrThrow(DownloadManager.COLUMN_REASON))
        }
        val versionCode = p.getInt("versionCode", 0)
        val target = file(ctx, versionCode)
        val urls = p.getString("urls", "")!!.split("\n").filter { it.isNotBlank() }
        val index = p.getInt("urlIndex", 0)
        if (status != DownloadManager.STATUS_SUCCESSFUL) {
            val why = failedReason(reason)
            Log.w("Deeply", "update download failed at ${urls.getOrNull(index)}: $why")
            if (index + 1 < urls.size) {
                enqueue(ctx, index + 1)
                return
            }
            fail(ctx, "下载失败：$why")
            return
        }
        p.edit().putString("state", "verifying").apply()
        val actual = try {
            sha256(target)
        } catch (e: Exception) {
            fail(ctx, "读不了下载好的安装包（${e.javaClass.simpleName}）")
            return
        }
        if (actual != p.getString("sha256", null)) {
            target.delete()
            if (index + 1 < urls.size) {
                enqueue(ctx, index + 1)
                return
            }
            fail(ctx, "安装包校验没通过（下载的文件和清单对不上），已删掉，请重试")
            return
        }
        p.edit().putString("state", "verified").remove("reason").apply()
        notify(ctx, "Deeply ${p.getString("versionName", "")} 下载好了", "点一下安装", install = true)
    }

    private fun fail(ctx: Context, reason: String) {
        prefs(ctx).edit().putString("state", "failed").putString("reason", reason).apply()
        notify(ctx, "Deeply 更新没下载成功", reason, install = false)
    }

    /** 安装已校验过的包。只在用户点了通知或在 App 里点了安装时调用（前台）。 */
    fun install(ctx: Context): Boolean {
        val p = prefs(ctx)
        if (p.getString("state", null) != "verified") return false
        val target = file(ctx, p.getInt("versionCode", 0))
        if (!target.isFile) return false
        val uri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.knowledge-share", target)
        ctx.startActivity(Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        })
        return true
    }

    private fun notify(ctx: Context, title: String, text: String, install: Boolean) {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "应用更新", NotificationManager.IMPORTANCE_DEFAULT))
        }
        val open = Intent(ctx, MainActivity::class.java).apply {
            if (install) action = ACTION_INSTALL
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val pending = PendingIntent.getActivity(ctx, 0, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val n = NotificationCompat.Builder(ctx, CHANNEL)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(text)
            .setContentIntent(pending)
            .setAutoCancel(true)
            .build()
        // 没给通知权限时系统会丢掉这条；回到 App 时弹窗会按状态接着走，不靠通知。
        runCatching { nm.notify(NOTIFY_ID, n) }
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                digest.update(buffer, 0, n)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
    }

    private fun pausedReason(code: Int) = when (code) {
        DownloadManager.PAUSED_WAITING_FOR_NETWORK -> "等网络连上"
        DownloadManager.PAUSED_QUEUED_FOR_WIFI -> "系统设置了大文件只用 Wi-Fi 下载，等连上 Wi-Fi"
        DownloadManager.PAUSED_WAITING_TO_RETRY -> "网络出错，系统稍后自动重试"
        else -> "系统暂停了下载（代码 $code）"
    }

    private fun failedReason(code: Int) = when (code) {
        DownloadManager.ERROR_INSUFFICIENT_SPACE -> "手机存储空间不够"
        DownloadManager.ERROR_DEVICE_NOT_FOUND -> "找不到存储位置"
        DownloadManager.ERROR_CANNOT_RESUME -> "下载中断后没法续上"
        DownloadManager.ERROR_HTTP_DATA_ERROR -> "网络数据出错"
        DownloadManager.ERROR_TOO_MANY_REDIRECTS -> "跳转次数太多"
        DownloadManager.ERROR_FILE_ERROR -> "写文件出错"
        in 400..599 -> "服务器返回 HTTP $code"
        -1 -> "下载记录不见了"
        else -> "系统下载服务报错（代码 $code）"
    }
}

/** 系统下载完成的广播（成功和失败都会发）。 */
class UpdateDownloadReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != DownloadManager.ACTION_DOWNLOAD_COMPLETE) return
        val id = intent.getLongExtra(DownloadManager.EXTRA_DOWNLOAD_ID, -1)
        val pending = goAsync()
        Thread {
            try {
                UpdateDownloads.onComplete(context.applicationContext, id)
            } catch (e: Exception) {
                Log.w("Deeply", "update download completion failed", e)
            } finally {
                pending.finish()
            }
        }.start()
    }
}
