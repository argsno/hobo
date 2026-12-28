package com.hobo.app

import android.Manifest
import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Android 标准通知的原生桥接，供 Flutter 侧 `lib/data/notifications.dart` 调用。
 * Channel 名：`hobo/notifications`。
 */
object NotificationsBridge {
    const val CHANNEL = "hobo/notifications"
    const val CHANNEL_INTERACTIONS = "hobo_interactions"
    private const val EXTRA_PAYLOAD = "hobo_notification_payload"
    private const val REQ_POST_NOTIFICATIONS = 8412

    private var appContext: Context? = null
    private var activity: Activity? = null
    private var channel: MethodChannel? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingTapPayload: String? = null

    fun attachApplication(app: Context) {
        appContext = app.applicationContext
    }

    fun register(engine: FlutterEngine, host: Activity, intent: Intent?) {
        appContext = host.applicationContext
        activity = host
        onNewIntent(intent)
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(::onMethodCall)
        }
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
        activity = null
    }

    fun onNewIntent(intent: Intent?) {
        val payload = intent?.getStringExtra(EXTRA_PAYLOAD)
        if (!payload.isNullOrBlank()) {
            pendingTapPayload = payload
            channel?.invokeMethod("onNotificationTap", mapOf("payload" to payload))
        }
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (requestCode != REQ_POST_NOTIFICATIONS) return
        val result = pendingPermissionResult ?: return
        pendingPermissionResult = null
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        result.success(granted)
    }

    fun createChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        val interactions = NotificationChannel(
            CHANNEL_INTERACTIONS,
            "互动消息",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "评论、点赞等新互动提醒"
            enableVibration(true)
        }
        manager.createNotificationChannel(interactions)
    }

    /** 应用进程在前台时由 Dart 侧通知中心实时提醒，后台补拉任务据此避免重复提醒。 */
    fun setForeground(context: Context, foreground: Boolean) {
        NotificationPollWorker.prefs(context).edit()
            .putBoolean(NotificationPollWorker.KEY_FOREGROUND, foreground)
            .apply()
    }

    /** 后台补拉任务已经通知过的通知 id，交给 Dart 侧记为「已提醒」，避免进应用后重复弹。 */
    fun consumeBackgroundNotified(context: Context): List<String> {
        val prefs = NotificationPollWorker.prefs(context)
        val ids = prefs.getStringSet(NotificationPollWorker.KEY_NOTIFIED, emptySet())
            .orEmpty()
            .filter { it.isNotBlank() }
        if (ids.isNotEmpty()) {
            prefs.edit().remove(NotificationPollWorker.KEY_NOTIFIED).apply()
        }
        return ids
    }

    private fun isEnabled(context: Context): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = context.getSystemService(NotificationManager::class.java)
            manager != null && manager.areNotificationsEnabled()
        } else {
            true
        }
    }

    /** 系统通知是否可用（未授权 / 用户在系统设置里关掉时为 false）。 */
    fun areNotificationsAllowed(context: Context): Boolean = isEnabled(context)

    private fun openSystemSettings(context: Context) {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, context.packageName)
                putExtra(android.provider.Settings.EXTRA_CHANNEL_ID, CHANNEL_INTERACTIONS)
            }
        } else {
            Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = android.net.Uri.parse("package:${context.packageName}")
            }
        }
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        runCatching { context.startActivity(intent) }
    }

    private fun showNotification(call: MethodCall, result: MethodChannel.Result) {
        val context = appContext
        if (context == null) {
            result.success(false)
            return
        }
        val title = call.argument<String>("title") ?: "Hobo"
        val body = call.argument<String>("body") ?: ""
        val payload = call.argument<String>("payload") ?: ""
        val id = call.argument<Int>("id") ?: (System.currentTimeMillis() / 1000).toInt()
        val channelId = call.argument<String>("channelId") ?: CHANNEL_INTERACTIONS
        result.success(postNotification(context, id, title, body, payload, channelId))
    }

    /** 发一条通知栏消息；Dart 侧与后台补拉任务共用同一条路径。 */
    fun postNotification(
        context: Context,
        id: Int,
        title: String,
        body: String,
        payload: String,
        channelId: String = CHANNEL_INTERACTIONS,
    ): Boolean {
        if (!isEnabled(context)) return false
        createChannels(context)

        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
            ?: Intent(context, MainActivity::class.java)
        launch.apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            putExtra(EXTRA_PAYLOAD, payload)
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
        val pi = PendingIntent.getActivity(context, id, launch, flags)
        val builder = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.ic_stat_notify)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setContentIntent(pi)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)

        return try {
            NotificationManagerCompat.from(context).notify(id, builder.build())
            true
        } catch (e: SecurityException) {
            false
        }
    }

    @Suppress("DEPRECATION")
    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val context = appContext
        when (call.method) {
            "isEnabled" -> result.success(context != null && isEnabled(context!!))
            "requestPermission" -> {
                if (context == null) {
                    result.success(false)
                } else if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                    result.success(isEnabled(context))
                } else if (ContextCompat.checkSelfPermission(
                        context,
                        Manifest.permission.POST_NOTIFICATIONS,
                    ) == PackageManager.PERMISSION_GRANTED
                ) {
                    result.success(true)
                } else {
                    val host = activity
                    if (host == null) {
                        result.success(false)
                    } else {
                        pendingPermissionResult = result
                        host.requestPermissions(
                            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                            REQ_POST_NOTIFICATIONS,
                        )
                    }
                }
            }
            "openSettings" -> {
                if (context != null) openSystemSettings(context)
                result.success(null)
            }
            "showNotification" -> showNotification(call, result)
            "consumeBackgroundNotified" -> {
                result.success(context?.let { consumeBackgroundNotified(it) } ?: emptyList<String>())
            }
            "consumeNotificationTap" -> {
                val payload = pendingTapPayload
                pendingTapPayload = null
                result.success(payload)
            }
            "cancelAll" -> {
                runCatching {
                    context?.let { NotificationManagerCompat.from(it).cancelAll() }
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }
}
