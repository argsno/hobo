package com.hobo.app

import android.content.Context
import android.content.SharedPreferences
import android.webkit.CookieManager
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.TimeUnit

/**
 * 应用进程被系统回收后的通知补拉：每 15 分钟检查一次「收到的评论 / 收到的赞」，
 * 发现新的就在通知栏补一条本地通知，把用户引回应用看详情。
 *
 * 为什么不用厂商推送：OPPO / 华为 / 小米等离线通道都要求企业开发者账号 + 应用上架各自商店，
 * 且需要自有服务端下发，开源项目走不通。WorkManager 是 Android 系统自带的后台调度，
 * 不需要任何平台注册；代价是系统会按 Doze / 电池策略延后执行，时效性不如推送。
 *
 * 没有自己的服务端，所以这里直接复用 App 登录后的 WebView Cookie 调微博 H5 接口，
 * 只读、只比对 id 集合，不落地任何内容。
 */
class NotificationPollWorker(
    appContext: Context,
    params: WorkerParameters,
) : Worker(appContext, params) {

    companion object {
        private const val WORK_NAME = "hobo_notification_poll"
        private const val PREFS = "hobo_bg_notify"
        const val KEY_SEEN = "seen_ids"
        const val KEY_SEEDED = "seeded"
        const val KEY_NOTIFIED = "notified_ids"
        const val KEY_FOREGROUND = "foreground"

        /** 已见 / 已提醒 id 最多各留多少条，避免 SharedPreferences 无限增长。 */
        private const val MAX_IDS = 300
        private const val NOTIFY_ID = 9001
        private const val INTERVAL_MINUTES = 15L
        private const val TIMEOUT_MS = 12_000

        private const val UA =
            "Mozilla/5.0 (Linux; Android 13; MI 9) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36"

        fun prefs(context: Context): SharedPreferences =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

        /** 排一个周期任务；已排过就保持（系统重启、应用升级后由 WorkManager 自动恢复）。 */
        fun schedule(context: Context) {
            runCatching {
                val request = PeriodicWorkRequestBuilder<NotificationPollWorker>(
                    INTERVAL_MINUTES,
                    TimeUnit.MINUTES,
                )
                    .setConstraints(
                        Constraints.Builder()
                            .setRequiredNetworkType(NetworkType.CONNECTED)
                            .build(),
                    )
                    .build()
                WorkManager.getInstance(context.applicationContext)
                    .enqueueUniquePeriodicWork(
                        WORK_NAME,
                        ExistingPeriodicWorkPolicy.KEEP,
                        request,
                    )
            }
        }

        private fun readLong(prefs: SharedPreferences, key: String, fallback: Long): Long {
            return runCatching { prefs.getLong(key, fallback) }
                .recoverCatching { prefs.getInt(key, fallback.toInt()).toLong() }
                .getOrDefault(fallback)
        }

        private fun readBool(prefs: SharedPreferences, key: String, fallback: Boolean): Boolean {
            return runCatching { prefs.getBoolean(key, fallback) }.getOrDefault(fallback)
        }
    }

    private data class Entry(val id: String, val who: String, val action: String, val text: String)

    override fun doWork(): Result {
        val ctx = applicationContext
        val prefs = prefs(ctx)
        // 进程在前台时 Dart 侧通知中心会实时提醒，这里不重复发。
        if (prefs.getBoolean(KEY_FOREGROUND, false)) return Result.success()
        if (!NotificationsBridge.areNotificationsAllowed(ctx)) return Result.success()
        if (!wantsNotifications(ctx)) return Result.success()

        val cookie = runCatching {
            CookieManager.getInstance().getCookie("https://m.weibo.cn")
        }.getOrNull().orEmpty()
        // 未登录（没有 SUB 会话 Cookie）时没有可查的通知。
        if (!cookie.contains("SUB=")) return Result.success()

        val titles = mutableListOf<Entry>()
        if (readBool(flutterPrefs(ctx), "flutter.notify_comments", true)) {
            titles += fetchComments(cookie)
        }
        if (readBool(flutterPrefs(ctx), "flutter.notify_likes", true)) {
            titles += fetchLikes(cookie)
        }
        if (titles.isEmpty()) return Result.success()

        val fetchedIds = titles.map { it.id }.toSet()
        val oldSeen = prefs.getStringSet(KEY_SEEN, emptySet()).orEmpty()
        val seeded = prefs.getBoolean(KEY_SEEDED, false)
        val newEntries = if (seeded) titles.filter { it.id !in oldSeen } else emptyList()

        val seen = LinkedHashSet<String>()
        seen.addAll(titles.map { it.id })
        seen.addAll(oldSeen.filter { it !in fetchedIds })
        val trimmedSeen = seen.take(MAX_IDS).toSet()

        val editor = prefs.edit()
            .putStringSet(KEY_SEEN, trimmedSeen)
            .putBoolean(KEY_SEEDED, true)
        if (newEntries.isEmpty()) {
            editor.apply()
            return Result.success()
        }

        val first = newEntries.first()
        val text = if (first.text.isBlank()) "" else "：${first.text}"
        val body = if (newEntries.size == 1) {
            "${first.who} ${first.action}$text"
        } else {
            "${first.who} ${first.action}，还有 ${newEntries.size - 1} 条新互动"
        }
        val posted = NotificationsBridge.postNotification(
            ctx,
            NOTIFY_ID,
            "Hobo 新通知",
            body,
            "notice_center",
        )
        if (posted) {
            val notified = LinkedHashSet<String>()
            notified.addAll(prefs.getStringSet(KEY_NOTIFIED, emptySet()).orEmpty())
            notified.addAll(newEntries.map { it.id })
            editor.putStringSet(KEY_NOTIFIED, notified.take(MAX_IDS).toSet())
        }
        editor.apply()
        return Result.success()
    }

    /** Flutter 侧 shared_preferences 落盘的文件与键前缀。 */
    private fun flutterPrefs(context: Context): SharedPreferences =
        context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)

    /** 设置里关掉通知或把频率设为「关闭」时不再轮询。 */
    private fun wantsNotifications(context: Context): Boolean {
        val sp = flutterPrefs(context)
        if (readLong(sp, "flutter.notify_interval", 15L) <= 0L) return false
        val comments = readBool(sp, "flutter.notify_comments", true)
        val likes = readBool(sp, "flutter.notify_likes", true)
        return comments || likes
    }

    private fun fetchComments(cookie: String): List<Entry> {
        val data = fetch("https://m.weibo.cn/message/cmt?page=1", cookie)
        val out = mutableListOf<Entry>()
        for (i in 0 until data.length()) {
            val item = data.optJSONObject(i) ?: continue
            val id = idOf(item) ?: continue
            out.add(
                Entry(
                    id = "c:$id",
                    who = userName(item),
                    action = "评论了你的微博",
                    text = plainText(item.optString("text")),
                ),
            )
        }
        return out
    }

    private fun fetchLikes(cookie: String): List<Entry> {
        val data = fetch("https://m.weibo.cn/message/attitude?page=1", cookie)
        val out = mutableListOf<Entry>()
        for (i in 0 until data.length()) {
            val item = data.optJSONObject(i) ?: continue
            val id = idOf(item) ?: continue
            val comment = item.optJSONObject("comment")
            out.add(
                Entry(
                    id = "l:$id",
                    who = userName(item),
                    action = if (comment != null) "赞了你的评论" else "赞了你的微博",
                    text = "",
                ),
            )
        }
        return out
    }

    /** m.weibo.cn 通知接口返回 `{"ok":1,"data":[...]}`，翻到底时 data 是 false。 */
    private fun fetch(url: String, cookie: String): JSONArray {
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(url).openConnection() as HttpURLConnection).apply {
                connectTimeout = TIMEOUT_MS
                readTimeout = TIMEOUT_MS
                setRequestProperty("User-Agent", UA)
                setRequestProperty("Accept", "application/json")
                setRequestProperty("Referer", "https://m.weibo.cn/")
                setRequestProperty("X-Requested-With", "XMLHttpRequest")
                setRequestProperty("MWeibo-Pwa", "1")
                setRequestProperty("Cookie", cookie)
            }
            if (conn.responseCode !in 200..299) return JSONArray()
            val body = conn.inputStream.bufferedReader().use { it.readText() }
            val root = JSONObject(body)
            if (root.optInt("ok", 0) != 1) return JSONArray()
            root.optJSONArray("data") ?: JSONArray()
        } catch (_: Throwable) {
            JSONArray()
        } finally {
            runCatching { conn?.disconnect() }
        }
    }

    private fun idOf(item: JSONObject): String? {
        val raw = item.optString("idstr").ifBlank { item.optString("id") }
        return raw.takeIf { it.isNotBlank() && it != "null" }
    }

    private fun userName(item: JSONObject): String {
        val user = item.optJSONObject("user") ?: return "有人"
        val name = user.optString("screen_name").ifBlank { user.optString("name") }
        return name.ifBlank { "有人" }
    }

    /** 评论正文是微博富文本，通知栏只放纯文本摘要。 */
    private fun plainText(html: String): String {
        if (html.isBlank()) return ""
        val text = html
            .replace(Regex("<[^>]+>"), "")
            .replace("&nbsp;", " ")
            .replace("&amp;", "&")
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&quot;", "\"")
            .replace(Regex("\\s+"), " ")
            .trim()
        return if (text.length > 80) text.take(80) + "…" else text
    }
}
