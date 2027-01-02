package io.github.suzuka_suzuka.esora

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/** Only protects the live Flutter transfer. Never restart or replay a paid task. */
class GenerationService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = latest ?: run {
            stopSelfResult(startId)
            return START_NOT_STICKY
        }
        try {
            startForeground(PROGRESS, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            running = true
        } catch (_: RuntimeException) {
            // The OS may have exhausted this app's background time budget.
            latest = null
            running = false
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        latest = null
        running = false
        stopSelf()
    }

    companion object {
        private const val PROGRESS = 1
        private const val RESULT = 2
        private const val PROGRESS_CHANNEL = "esora.generation"
        private const val RESULT_CHANNEL = "esora.generation.result"

        // Activity 和 Service 同进程、同主线程。服务启动和授权弹窗期间只保留最新一帧。
        private var latest: Notification? = null
        private var running = false

        private fun builder(context: Context, channel: String, title: String, text: String): Notification.Builder {
            val open = PendingIntent.getActivity(
                context, 0, Intent(context, MainActivity::class.java).apply {
                    addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                }, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            return Notification.Builder(context, channel)
                .setSmallIcon(R.drawable.ic_generation)
                .setContentTitle(title)
                .setContentText(text)
                .setContentIntent(open)
                .setOnlyAlertOnce(true)
        }

        fun progress(
            context: Context, channel: String, title: String, text: String, percent: Int?, update: Boolean,
        ) {
            if (update && latest == null) return
            if (!update) {
                val manager = context.getSystemService(NotificationManager::class.java)
                manager.createNotificationChannel(
                    NotificationChannel(PROGRESS_CHANNEL, channel, NotificationManager.IMPORTANCE_LOW)
                )
            }
            latest = builder(context, PROGRESS_CHANNEL, title, text)
                .setOngoing(true)
                .setShowWhen(false)
                .setCategory(Notification.CATEGORY_PROGRESS)
                .setProgress(100, percent ?: 0, percent == null)
                .apply {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
                    }
                }.build()
            if (update) {
                refresh(context)
            } else {
                context.startForegroundService(Intent(context, GenerationService::class.java))
            }
        }

        fun refresh(context: Context) {
            val notification = latest ?: return
            val manager = context.getSystemService(NotificationManager::class.java)
            if (running && manager.areNotificationsEnabled()) manager.notify(PROGRESS, notification)
        }

        fun stop(context: Context) {
            latest = null
            running = false
            context.stopService(Intent(context, GenerationService::class.java))
        }

        // 用独立的通知 ID，避免系统在撤销前台服务时连同结果一起清掉。
        fun result(context: Context, channel: String, title: String, text: String) {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (!manager.areNotificationsEnabled()) return
            manager.createNotificationChannel(
                NotificationChannel(RESULT_CHANNEL, channel, NotificationManager.IMPORTANCE_DEFAULT)
            )
            manager.notify(RESULT, builder(context, RESULT_CHANNEL, title, text).setAutoCancel(true).build())
        }

        fun clearResult(context: Context) {
            context.getSystemService(NotificationManager::class.java).cancel(RESULT)
        }
    }
}
