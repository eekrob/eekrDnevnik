package com.eekrob.eekrdnevnik

import android.Manifest
import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.service.quicksettings.TileService
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import androidx.work.*
import kotlinx.coroutines.flow.first
import java.time.Instant
import java.time.LocalDate
import java.util.concurrent.TimeUnit

fun screenIntent(context: Context, route: String): Intent =
    Intent(context, MainActivity::class.java).setAction(Intent.ACTION_VIEW)
        .setData(Uri.parse("eekrdnevnik://open/$route"))

private fun screenPending(context: Context, route: String, id: Int): PendingIntent = PendingIntent.getActivity(
    context, id, screenIntent(context, route), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
)

object Shortcuts {
    fun install(context: Context) {
        ShortcutManagerCompat.setDynamicShortcuts(context, listOf("schedule" to "Расписание", "grades" to "Оценки").map { (route, name) ->
            ShortcutInfoCompat.Builder(context, route).setShortLabel(name).setIntent(screenIntent(context, route))
                .setIcon(IconCompat.createWithResource(context, R.drawable.ic_mark)).build()
        })
    }
}

class ScheduleTile : TileService() {
    override fun onClick() {
        super.onClick()
        unlockAndRun {
            if (Build.VERSION.SDK_INT >= 34) startActivityAndCollapse(screenPending(this, "schedule", 920))
            else openLegacy()
        }
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    @Suppress("DEPRECATION")
    private fun openLegacy() {
        if (Build.VERSION.SDK_INT < 34) {
            startActivityAndCollapse(screenIntent(this, "schedule").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }
}

class StopStudyLive : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        Notifications.stopLive(context)
    }
}

object Notifications {
    private const val REMINDERS = "study"
    private const val LIVE = "live"
    private const val QUIET = "study-quiet"
    private const val LIVE_ID = 301
    private const val REMINDER_TAG = "study-reminders"
    private const val PERIODIC = "study-periodic-sync"
    private const val REFRESH = "study-user-sync"

    fun prepare(context: Context) {
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannels(listOf(
            NotificationChannel(REMINDERS, "Учебные события", NotificationManager.IMPORTANCE_DEFAULT),
            NotificationChannel(LIVE, "eekr Live", NotificationManager.IMPORTANCE_LOW),
            NotificationChannel(QUIET, "Тихие напоминания", NotificationManager.IMPORTANCE_LOW)
        ))
    }

    fun canPost(context: Context): Boolean = Build.VERSION.SDK_INT < 33 ||
        ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    fun notice(context: Context, id: Int, title: String, text: String, route: String, quiet: Boolean = false) {
        if (!canPost(context)) return
        val notification = NotificationCompat.Builder(context, if (quiet) QUIET else REMINDERS)
            .setSmallIcon(R.drawable.ic_mono).setContentTitle(title).setContentText(text)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE).setAutoCancel(true)
            .setContentIntent(screenPending(context, route, id)).build()
        try { NotificationManagerCompat.from(context).notify(id, notification) } catch (_: SecurityException) {}
    }

    fun events(context: Context, events: List<AcademicEvent>, state: AppState) {
        val prefs = state.prefs
        if (!prefs.notifications || prefs.quiet || !prefs.allowsDay(Instant.now(), state.zoneId())) return
        val allowed = events.filter { prefs.allowsNotice(it) && !(it.title == "Приближается срок задания" && prefs.allowsNotice("homework", EventCategory.HOMEWORK)) }
        val grades = allowed.filter { it.category == EventCategory.GRADES }
        val grouped = if (prefs.groupGradeNotifications && grades.size > 1) grades else emptyList()
        val notices = allowed.filter { it !in grouped }.map { listOf(it) } + if (grouped.isEmpty()) emptyList() else grouped.chunked(40)
        val delayedUntil = NotificationEngine.quietEnd(Instant.now(), state.zoneId(), prefs.quietStart, prefs.quietEnd)
        notices.forEach { group ->
            if (delayedUntil != null) {
                val owner = state.account?.cacheKey ?: return@forEach
                val ids = group.map(AcademicEvent::id).toTypedArray()
                val request = OneTimeWorkRequestBuilder<AcademicNoticeWorker>().addTag("academic-notice")
                    .setInputData(workDataOf("owner" to owner, "ids" to ids))
                    .setInitialDelay((delayedUntil.toEpochMilli() - System.currentTimeMillis()).coerceAtLeast(1000), TimeUnit.MILLISECONDS).build()
                WorkManager.getInstance(context).enqueueUniqueWork("academic-" + ids.first(), ExistingWorkPolicy.KEEP, request)
            } else postAcademic(context, group, prefs)
        }
    }
    fun postAcademic(context: Context, events: List<AcademicEvent>, prefs: Preferences) {
        val first = events.firstOrNull() ?: return
        val multiple = events.size > 1
        notice(context, first.id.hashCode(), if (multiple) "Изменения оценок" else first.title,
            if (prefs.redact(first.category)) "Открой eekrDnevnik для подробностей"
            else if (multiple) "Записей: ${events.size}" else first.detail,
            if (multiple) "events" else "events/" + Uri.encode(first.id), quiet = !prefs.noticeSound)
    }

    fun startLive(context: Context, state: AppState, homework: Boolean = false) {
        if (state.prefs.biometric) return
        val current = dayState(state.data.lessons, Instant.now(), state.zoneId())
        val target = if (homework) state.data.study.timerEnd?.let(Instant::ofEpochMilli) else current.target
        if (target == null || !target.isAfter(Instant.now())) {
            android.widget.Toast.makeText(context, "Нет ближайшего занятия с известным временем", android.widget.Toast.LENGTH_SHORT).show()
            return
        }
        if (!canPost(context)) {
            android.widget.Toast.makeText(context, "Разреши уведомления и нажми кнопку ещё раз", android.widget.Toast.LENGTH_SHORT).show()
            return
        }
        context.getSharedPreferences(LIVE, Context.MODE_PRIVATE).edit().putBoolean("active", true).putBoolean("homework", homework).remove("boundary").apply()
        updateLive(context, state)
    }

    fun stopLive(context: Context) {
        context.getSharedPreferences(LIVE, Context.MODE_PRIVATE).edit().remove("active").remove("boundary").remove("homework").apply()
        NotificationManagerCompat.from(context).cancel(LIVE_ID)
        WorkManager.getInstance(context).cancelAllWorkByTag("study-live-boundary")
    }

    fun updateLive(context: Context, state: AppState) {
        val prefs = context.getSharedPreferences(LIVE, Context.MODE_PRIVATE)
        if (!prefs.getBoolean("active", false) || !canPost(context)) return
        if (state.prefs.biometric || !state.linked) { stopLive(context); return }
        val now = Instant.now()
        val zone = state.zoneId()
        val day = dayState(state.data.lessons, now, zone)
        val current = day.current ?: day.next
        val homework = prefs.getBoolean("homework", false)
        val target = if (homework) state.data.study.timerEnd?.let(Instant::ofEpochMilli) else day.target
        if (target == null || !target.isAfter(now) || (!homework && current == null)) { stopLive(context); return }
        val title = if (homework) "Таймер задания" else "№${current?.number} · ${current?.name}"
        val text = if (homework) "Время на учёбу" else listOfNotNull(day.state, current?.room?.takeIf(String::isNotBlank),
            "Осталось занятий: ${day.remaining}", day.next?.takeIf { it.id != current?.id }?.let { "Далее ${it.start} · ${it.name}" }).joinToString(" · ")
        val stop = PendingIntent.getBroadcast(context, LIVE_ID, Intent(context, StopStudyLive::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notice = NotificationCompat.Builder(context, LIVE).setSmallIcon(R.drawable.ic_mono)
            .setContentTitle(title).setContentText(text).setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setWhen(target.toEpochMilli()).setShowWhen(true).setUsesChronometer(true).setChronometerCountDown(true)
            .setOngoing(true).setOnlyAlertOnce(true).setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .addAction(R.drawable.ic_mono, "Остановить", stop)
            .setContentIntent(screenPending(context, if (homework) "homework" else "home", LIVE_ID))
            .apply { if (!homework) setProgress(100, (day.progress * 100).toInt(), false) }.build()
        try { NotificationManagerCompat.from(context).notify(LIVE_ID, notice) } catch (_: SecurityException) {}
        val boundary = target.toEpochMilli()
        if (prefs.getLong("boundary", 0) == boundary) return
        prefs.edit().putLong("boundary", boundary).apply()
        WorkManager.getInstance(context).cancelAllWorkByTag("study-live-boundary")
        val next = OneTimeWorkRequestBuilder<LocalEventWorker>().addTag("study-live-boundary").setInitialDelay(
            (boundary - now.toEpochMilli()).coerceAtLeast(500), TimeUnit.MILLISECONDS
        ).setInputData(workDataOf("mode" to "live")).build()
        WorkManager.getInstance(context).enqueueUniqueWork("study-live-$boundary", ExistingWorkPolicy.KEEP, next)
    }

    fun clear(context: Context) {
        WorkManager.getInstance(context).cancelAllWorkByTag(REMINDER_TAG)
        WorkManager.getInstance(context).cancelAllWorkByTag("academic-notice")
        NotificationManagerCompat.from(context).cancelAll()
    }

    fun plan(context: Context, state: AppState) {
        val manager = WorkManager.getInstance(context)
        manager.cancelAllWorkByTag(REMINDER_TAG)
        if (!state.prefs.notifications || !state.linked || state.demo) return
        val now = Instant.now()
        val zone = state.zoneId()
        val today = LocalDate.now(zone)
        val source = state.account?.cacheKey ?: "manual"
        fun enqueue(id: String, at: Instant?, kind: String) {
            if (at == null || !at.isAfter(now) || !state.prefs.allowsDay(at, zone)) return
            val request = OneTimeWorkRequestBuilder<LocalEventWorker>().addTag(REMINDER_TAG)
                .setInitialDelay(at.toEpochMilli() - now.toEpochMilli(), TimeUnit.MILLISECONDS)
                .setInputData(workDataOf("owner" to source, "id" to id, "kind" to kind, "at" to at.toEpochMilli())).build()
            manager.enqueueUniqueWork("study-reminder-$source-$kind-$id", ExistingWorkPolicy.REPLACE, request)
        }
        val schedule = state.data.lessons.filter { it.date in today.minusDays(1).toString()..today.plusDays(3).toString() }
        lessonNotices(schedule, zone, state.prefs.leadMinutes).filter { state.prefs.allowsNotice(it.kind, EventCategory.SCHEDULE) }
            .forEach { enqueue(it.id, it.at, it.kind) }
        if (state.prefs.allowsNotice("homework", EventCategory.HOMEWORK)) state.data.tasks.filter { it.id !in state.data.done }.forEach { task ->
            val deadline = runCatching { LocalDate.parse(task.date).atTime(23, 59).atZone(zone).toInstant().minusSeconds(state.prefs.homeworkLead.coerceIn(1, 1440) * 60L) }.getOrNull()
            enqueue(task.id, deadline, "homework")
        }
        if (state.prefs.allowsNotice("personal", EventCategory.HOMEWORK)) state.data.study.reminders.forEach { reminder ->
            enqueue(reminder.id, reminder.deadline?.let(Instant::ofEpochMilli), "personal")
        }
        if (state.prefs.allowsNotice("timer", EventCategory.SYSTEM)) enqueue("timer", state.data.study.timerEnd?.let(Instant::ofEpochMilli), "timer")
        if (state.prefs.dailySummary) enqueue("daily", nextSummary(now, zone, state.prefs.summaryHour, false), "summary")
        if (state.prefs.weeklySummary) enqueue("weekly", nextSummary(now, zone, state.prefs.summaryHour, true), "summary")
    }

    fun schedulePeriodic(context: Context, state: AppState) {
        val manager = WorkManager.getInstance(context)
        val mode = state.prefs.syncMode
        if (state.account == null || mode in listOf("manual", "foreground")) {
            manager.cancelUniqueWork(PERIODIC)
            return
        }
        val work = PeriodicWorkRequestBuilder<SyncWorker>(if (mode == "economy") 120L else 30L, TimeUnit.MINUTES)
            .setConstraints(Constraints.Builder().setRequiredNetworkType(if (mode == "wifi") NetworkType.UNMETERED else NetworkType.CONNECTED)
                .setRequiresBatteryNotLow(mode == "economy").build()).build()
        manager.enqueueUniquePeriodicWork(PERIODIC, ExistingPeriodicWorkPolicy.UPDATE, work)
    }

    suspend fun backgroundStatus(context: Context): String = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
        runCatching {
            WorkManager.getInstance(context).getWorkInfosForUniqueWork(PERIODIC).get(3, TimeUnit.SECONDS)
                .joinToString(" · ") { it.state.name }.ifBlank { "Нет запланированной задачи" }
        }.getOrDefault("Не удалось прочитать состояние")
    }

    fun refresh(context: Context) {
        val work = OneTimeWorkRequestBuilder<SyncWorker>().setInputData(workDataOf("force" to true))
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build()
        WorkManager.getInstance(context).enqueueUniqueWork(REFRESH, ExistingWorkPolicy.KEEP, work)
    }
}

class SyncWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        val store = applicationContext.dnevnik
        store.state.first { it.ready }
        store.refresh(force = inputData.getBoolean("force", false), background = true)
        store.checkDeadlines()
        DnevnikWidget().updateAllSafely(applicationContext)
        return Result.success()
    }
}

class LocalEventWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        val state = applicationContext.dnevnik.state.first { it.ready }
        if (inputData.getString("mode") == "live") {
            DnevnikWidget().updateAllSafely(applicationContext)
            Notifications.updateLive(applicationContext, state)
            return Result.success()
        }
        if (!state.prefs.notifications || (state.account?.cacheKey ?: if (state.manual) "manual" else "") != inputData.getString("owner"))
            return Result.success()
        val at = inputData.getLong("at", 0)
        if (System.currentTimeMillis() - at > 35 * 60_000) return Result.success()
        if (!state.prefs.allowsDay(Instant.now(), state.zoneId())) return Result.success()
        val silent = !state.prefs.noticeSound || state.prefs.quiet || NotificationEngine.quietEnd(Instant.now(), state.zoneId(), state.prefs.quietStart, state.prefs.quietEnd) != null
        val id = inputData.getString("id")
        val kind = inputData.getString("kind")
        if (kind == "summary") {
            val weekly = id == "weekly"
            if (!(if (weekly) state.prefs.weeklySummary else state.prefs.dailySummary)) return Result.success()
            val period = if (weekly) 604_800_000L else 86_400_000L
            val count = state.data.events.count { !it.read && !it.archived && it.detected >= at - period }
            if (count > 0) Notifications.notice(applicationContext, "summary-$id".hashCode(), if (weekly) "Недельная сводка" else "Учебная сводка", "Непрочитанных событий: $count", "events", silent)
        } else if (kind == "homework") {
            if (!state.prefs.allowsNotice("homework", EventCategory.HOMEWORK)) return Result.success()
            state.data.tasks.firstOrNull { it.id == id && it.id !in state.data.done }?.let {
                Notifications.notice(applicationContext, "due-$id".hashCode(), "Напоминание о задании", if (state.prefs.redact(EventCategory.HOMEWORK)) "Открой приложение" else it.subject, "homework", silent)
            }
        } else if (kind == "personal") {
            if (!state.prefs.allowsNotice("personal", EventCategory.HOMEWORK)) return Result.success()
            state.data.study.reminders.firstOrNull { it.id == id && it.deadline == at }?.let {
                Notifications.notice(applicationContext, "personal-$id".hashCode(), "Учебное напоминание", if (state.prefs.redact(EventCategory.HOMEWORK)) "Открой приложение" else it.title, "homework", silent)
            }
        } else if (kind == "timer") {
            if (!state.prefs.allowsNotice("timer", EventCategory.SYSTEM)) return Result.success()
            if (state.data.study.timerEnd == at) Notifications.notice(applicationContext, "homework-timer".hashCode(),
                "Таймер задания", "Время вышло", "homework", silent)
        } else {
            if (kind == null || !state.prefs.allowsNotice(kind, EventCategory.SCHEDULE)) return Result.success()
            val notice = lessonNotices(state.data.lessons, state.zoneId(), state.prefs.leadMinutes)
                .firstOrNull { it.id == id && it.kind == kind && it.at.toEpochMilli() == at } ?: return Result.success()
            if (System.currentTimeMillis() - at <= 5 * 60_000L)
                Notifications.notice(applicationContext, "$kind-$id".hashCode(), notice.title,
                    if (state.prefs.redact(EventCategory.SCHEDULE)) "Открой приложение" else notice.detail, "schedule", silent)

        }
        return Result.success()
    }
}

object NetworkStatus {
    fun wifi(context: Context): Boolean {
        val manager = context.getSystemService(android.net.ConnectivityManager::class.java)
        return manager.getNetworkCapabilities(manager.activeNetwork)?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) == true
    }
}


class AcademicNoticeWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val state = applicationContext.dnevnik.state.first { it.ready }
        if (state.account?.cacheKey != inputData.getString("owner") || !state.prefs.notifications || state.prefs.quiet || !state.prefs.allowsDay(Instant.now(), state.zoneId())) return Result.success()
        val ids = inputData.getStringArray("ids").orEmpty().toSet()
        val events = state.data.events.filter { it.id in ids && !it.archived && !it.read && state.prefs.allowsNotice(it) }
        if (NotificationEngine.quietEnd(Instant.now(), state.zoneId(), state.prefs.quietStart, state.prefs.quietEnd) == null) {
            Notifications.postAcademic(applicationContext, events, state.prefs)
        }
        return Result.success()
    }
}
