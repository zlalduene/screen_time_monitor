package com.demo.screen_time_monitor

import android.app.AppOpsManager
import android.app.NotificationManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.PowerManager
import android.util.Base64
import android.util.LruCache
import java.io.ByteArrayOutputStream

/**
 * 应用使用时长与权限状态查询。
 */
object MonitorRepository {

    private const val DAY_MS = 24L * 60L * 60L * 1000L

    // UsageEvents 的事件类型。用常量值而不是静态字段，避免低版本 API 引用报错。
    private const val EVENT_RESUMED = 1 // ACTIVITY_RESUMED / MOVE_TO_FOREGROUND
    private const val EVENT_PAUSED = 2 // ACTIVITY_PAUSED / MOVE_TO_BACKGROUND
    private const val EVENT_STOPPED = 23 // ACTIVITY_STOPPED
    private const val EVENT_SCREEN_NON_INTERACTIVE = 16 // 息屏
    private const val EVENT_KEYGUARD_SHOWN = 18 // 锁屏
    private const val EVENT_DEVICE_SHUTDOWN = 26 // 关机

    private val iconCache = LruCache<String, String>(64)

    // ---------------------------------------------------------------- 权限

    fun hasUsageAccess(context: Context): Boolean {
        val appOps = context.getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
        val mode = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                appOps.unsafeCheckOpNoThrow(
                    AppOpsManager.OPSTR_GET_USAGE_STATS,
                    android.os.Process.myUid(),
                    context.packageName
                )
            } else {
                appOps.checkOpNoThrow(
                    AppOpsManager.OPSTR_GET_USAGE_STATS,
                    android.os.Process.myUid(),
                    context.packageName
                )
            }
        } catch (t: Throwable) {
            AppOpsManager.MODE_DEFAULT
        }
        if (mode == AppOpsManager.MODE_ALLOWED) return true
        if (mode != AppOpsManager.MODE_DEFAULT) return false
        // 部分 ROM 会返回 MODE_DEFAULT，这里用一次真实查询兜底判断。
        return try {
            val manager = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
            val end = System.currentTimeMillis()
            !manager.queryUsageStats(UsageStatsManager.INTERVAL_DAILY, end - 60_000, end).isNullOrEmpty()
        } catch (t: Throwable) {
            false
        }
    }

    fun hasNotificationAccess(context: Context): Boolean {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        return manager.areNotificationsEnabled()
    }

    fun ignoresBatteryOptimizations(context: Context): Boolean {
        val powerManager = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        return powerManager.isIgnoringBatteryOptimizations(context.packageName)
    }

    fun permissionStatus(context: Context): Map<String, Any?> = mapOf(
        "usage" to hasUsageAccess(context),
        "notification" to hasNotificationAccess(context),
        "battery" to ignoresBatteryOptimizations(context),
        "sdk" to Build.VERSION.SDK_INT
    )

    // ------------------------------------------------------------ 应用使用

    /**
     * 今日各应用前台使用时长，按使用时长倒序。
     *
     * 不用 queryUsageStats 的日聚合：日聚合要等应用退到后台或系统定时刷盘才落库，
     * 正在使用的应用时长会一直停在旧值，看起来就“不是实时的”。
     * 这里改为回放 UsageEvents（进入前台 / 退到后台 / 息屏 / 锁屏 / 关机），
     * 并把仍在进行中的那一段结算到当前时刻，和系统「健康使用设备」的口径一致。
     */
    fun todayAppUsage(context: Context, limit: Int = 15): List<Map<String, Any?>> {
        if (!hasUsageAccess(context)) return emptyList()

        val now = System.currentTimeMillis()
        val start = ScreenTimeline.todayStart(now)
        // 多回看一天，才能知道零点时哪个应用已经在前台。
        val totals = foregroundTotals(context, start - DAY_MS, start, now)

        val packageManager = context.packageManager
        val result = ArrayList<Map<String, Any?>>()
        for ((packageName, totalMs) in totals) {
            if (packageName == context.packageName) continue
            if (totalMs <= 0) continue
            val appInfo = try {
                packageManager.getApplicationInfo(packageName, 0)
            } catch (t: Throwable) {
                null
            } ?: continue
            if (packageManager.getLaunchIntentForPackage(packageName) == null) continue

            val label = try {
                packageManager.getApplicationLabel(appInfo).toString()
            } catch (t: Throwable) {
                packageName
            }
            result.add(
                mapOf(
                    "package" to packageName,
                    "label" to label,
                    "ms" to totalMs,
                    "icon" to loadIconBase64(context, packageName)
                )
            )
        }
        return result.sortedByDescending { (it["ms"] as? Long) ?: 0L }.take(limit)
    }

    /** 回放事件流，统计 [start, now] 区间内每个应用处于前台的总时长。 */
    private fun foregroundTotals(
        context: Context,
        queryFrom: Long,
        start: Long,
        now: Long
    ): Map<String, Long> {
        val totals = HashMap<String, Long>()
        // 支持分屏等多应用同时在前台，所以这里是一组而不是单个包名。
        val foreground = LinkedHashMap<String, Long>()

        fun accumulate(packageName: String, from: Long, to: Long) {
            val begin = maxOf(from, start)
            val end = minOf(to, now)
            if (end > begin) totals[packageName] = (totals[packageName] ?: 0L) + (end - begin)
        }

        fun closeAll(at: Long) {
            for ((packageName, since) in foreground) accumulate(packageName, since, at)
            foreground.clear()
        }

        try {
            val manager = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
            val buffer = UsageEvents.Event()
            val cursor = manager.queryEvents(queryFrom, now)
            while (cursor.hasNextEvent()) {
                cursor.getNextEvent(buffer)
                val ts = buffer.timeStamp
                val packageName = buffer.packageName ?: ""
                when (buffer.eventType) {
                    EVENT_RESUMED -> {
                        if (packageName.isEmpty()) continue
                        foreground[packageName]?.let { accumulate(packageName, it, ts) }
                        foreground[packageName] = ts
                    }

                    EVENT_PAUSED, EVENT_STOPPED -> {
                        if (packageName.isEmpty()) {
                            closeAll(ts)
                        } else {
                            foreground.remove(packageName)?.let { accumulate(packageName, it, ts) }
                        }
                    }

                    // 息屏、锁屏、关机都会让应用离开前台。
                    EVENT_SCREEN_NON_INTERACTIVE, EVENT_KEYGUARD_SHOWN, EVENT_DEVICE_SHUTDOWN ->
                        closeAll(ts)
                }
            }
            closeAll(now)
        } catch (t: Throwable) {
            // 读不到事件时返回已统计到的部分
        }
        return totals
    }

    private fun loadIconBase64(context: Context, packageName: String): String? {
        iconCache.get(packageName)?.let { return it }
        return try {
            val drawable = context.packageManager.getApplicationIcon(packageName)
            val encoded = drawableToBase64(context, drawable)
            if (encoded != null) iconCache.put(packageName, encoded)
            encoded
        } catch (t: Throwable) {
            null
        }
    }

    private fun drawableToBase64(context: Context, drawable: Drawable): String? = try {
        val size = (56 * context.resources.displayMetrics.density).toInt().coerceIn(56, 192)
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, size, size)
        drawable.draw(canvas)
        val stream = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
        bitmap.recycle()
        Base64.encodeToString(stream.toByteArray(), Base64.NO_WRAP)
    } catch (t: Throwable) {
        null
    }
}
