package com.hobo.app

import android.app.Application

/**
 * 在 Application 阶段初始化系统通知渠道，并排上后台定时补拉任务。
 *
 * 只使用 Android 标准通知（NotificationChannel + NotificationManager），不接任何厂商推送通道：
 * 应用进程存活时由 Dart 侧的通知中心实时提醒，进程被系统回收后由
 * [NotificationPollWorker] 每 15 分钟检查一次新评论 / 新赞并补发通知栏消息。
 */
class HoboApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        NotificationsBridge.attachApplication(this)
        NotificationsBridge.createChannels(this)
        NotificationPollWorker.schedule(this)
    }
}
