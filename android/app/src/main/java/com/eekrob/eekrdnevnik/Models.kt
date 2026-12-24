package com.eekrob.eekrdnevnik

import kotlinx.serialization.Serializable
import java.net.URI
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.time.DayOfWeek
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.temporal.TemporalAdjusters
import kotlin.math.ceil

@Serializable data class Institution(val id: String, val name: String, val offsetSeconds: Int? = null)
@Serializable data class Group(val id: String, val name: String, val schoolId: String)
@Serializable data class Account(
    val id: String, val person: String, val name: String, val groups: List<Group>,
    val schools: List<Institution>, val schoolId: String, val groupId: String
) { val cacheKey get() = "$id-$groupId-$schoolId" }

@Serializable data class Lesson(
    val id: String, val date: String, val number: Int, val name: String, val start: String = "",
    val end: String = "", val room: String = "", val teacher: String = "", val cancelled: Boolean = false,
    val teacherIds: String? = null, val topic: String? = null, val subjectId: String? = null, val statusKnown: Boolean? = null
) {
    fun startAt(zone: ZoneId) = timeAt(start, zone)
    fun endAt(zone: ZoneId): Instant? {
        val finish = timeAt(end, zone) ?: return null
        return if (start.isNotBlank() && end < start) runCatching {
            LocalDate.parse(date).plusDays(1).atTime(LocalTime.parse(end)).atZone(zone).toInstant()
        }.getOrNull() else finish
    }
    private fun timeAt(time: String, zone: ZoneId): Instant? =
        runCatching { LocalDate.parse(date).atTime(LocalTime.parse(time)).atZone(zone).toInstant() }.getOrNull()
    val details get() = listOf(listOf(start, end).filter(String::isNotBlank).joinToString("–"), room, teacher)
        .filter(String::isNotBlank).joinToString(" · ")
}

@Serializable data class Grade(
    val id: String, val subject: String, val value: String, val date: String,
    val weight: Double? = null, val included: Boolean = true,
    val lessonId: String? = null, val lessonDate: String? = null, val subjectId: String? = null,
    val teacher: String? = null, val workType: String? = null, val gradingType: String? = null,
    val localizedValue: String? = null, val number: Int? = null
)
@Serializable data class Attachment(
    val name: String, val url: String, val id: String? = null,
    val browserUrl: String? = null, val downloadAvailable: Boolean = true, val fileType: String? = null
)
@Serializable data class Homework(
    val id: String, val subject: String, val text: String, val date: String,
    val attachments: List<Attachment> = emptyList(), val priority: Int = 0, val fileIds: List<String> = emptyList()
) {
    val hasUnresolvedFiles get() = fileIds.any { id -> attachments.none { it.id == id && it.downloadAvailable } }
}
@Serializable data class Change(val date: Long, val kinds: List<String>, val before: Lesson?, val after: Lesson?)
@Serializable data class Week(val source: String, val rows: List<Lesson>, val fetched: Long)
@Serializable data class Diagnostic(val method: String, val status: Int, val durationMs: Long)
@Serializable data class ReportingPeriod(val id: String, val name: String, val start: String, val end: String, val number: Int? = null, val type: String? = null)
@Serializable data class GroupRank(val id: String, val subject: String, val position: Int, val participants: Int)
@Serializable data class PeriodAnalytics(
    val marks: List<Grade>? = null, val final: List<Grade>? = null,
    val attendance: Map<String, Int>? = null, val ranks: List<GroupRank>? = null,
    val officialAverages: Map<String, Double>? = null, val subjects: List<String>? = null,
    val attendanceRecords: List<AttendanceRecord>? = null, val marksFrom: String? = null, val marksTo: String? = null, val marksComplete: Boolean? = null
)
@Serializable data class AttendanceRecord(val lessonId: String, val status: String, val date: String? = null,
    val created: String? = null, val subject: String? = null, val comment: String? = null)
@Serializable data class ScheduleAppearance(val anchor: String = "", val odd: Boolean = true, val colors: Map<String, String> = emptyMap()) {
    fun weekLabel(date: LocalDate): String? {
        val fixed = runCatching { LocalDate.parse(anchor) }.getOrNull() ?: return null
        val weeks = java.time.temporal.ChronoUnit.WEEKS.between(monday(fixed), monday(date))
        return if ((weeks % 2L == 0L) == odd) "Нечётная неделя" else "Чётная неделя"
    }
}
@Serializable data class StudyEntryItem(
    val title: String, val detail: String = "", val id: String = java.util.UUID.randomUUID().toString(),
    val done: Boolean = false, val count: Int = 0, val target: Int = 0, val deadline: Long? = null
)
@Serializable data class StudyWorkspace(
    val notebook: List<StudyEntryItem> = emptyList(), val checklists: Map<String, List<StudyEntryItem>> = emptyMap(),
    val reminders: List<StudyEntryItem> = emptyList(), val goals: List<StudyEntryItem> = emptyList(),
    val flashcards: List<StudyEntryItem> = emptyList(), val timerEnd: Long? = null,
    val timerStarted: Long? = null, val timerIsBreak: Boolean = false, val completedStudySeconds: Long = 0
)
@Serializable data class Snapshot(
    val weeks: Map<String, Week> = emptyMap(), val grades: List<Grade> = emptyList(),
    val homework: List<Homework> = emptyList(), val changes: List<Change> = emptyList(),
    val notes: Map<String, String> = emptyMap(), val done: Set<String> = emptySet(),
    val localTasks: List<Homework> = emptyList(), val lastSync: Long = 0, val optionalSync: Long = 0,
    val reportingPeriods: List<ReportingPeriod> = emptyList(), val analytics: Map<String, PeriodAnalytics> = emptyMap(),
    val scheduleAppearance: ScheduleAppearance = ScheduleAppearance(), val directory: List<String> = emptyList(),
    val study: StudyWorkspace = StudyWorkspace(),
    val syncSections: Map<String, SectionSync> = emptyMap(), val events: List<AcademicEvent> = emptyList(),
    val deadlineWatch: Map<String, Long> = emptyMap(), val deadlineChecked: Long = 0, val lastKnownReleaseTag: String? = null
) {
    val lessons get() = weeks.values.flatMap(Week::rows).sortedWith(lessonOrder)
    val tasks get() = (homework + localTasks).sortedBy(Homework::date)

    fun withoutDemoData(): Snapshot = copy(
        weeks = weeks.filterValues { it.source != "demo" }.mapValues { (_, week) ->
            week.copy(rows = week.rows.filterNot { it.id.startsWith("demo-") })
        },
        grades = grades.filterNot { it.id.startsWith("demo-") },
        homework = homework.filterNot { it.id.startsWith("demo-") },
        changes = changes.filterNot { it.before?.id?.startsWith("demo-") == true || it.after?.id?.startsWith("demo-") == true },
        notes = notes.filterKeys { !it.startsWith("demo-") },
        done = done.filterNot { it.startsWith("demo-") }.toSet(),
        study = study.copy(checklists = study.checklists.filterKeys { !it.startsWith("demo-") })
    )

}
@Serializable data class Preferences(
    val theme: String = "System", val zone: String = "", val pairs: Boolean = true,
    val notifications: Boolean = false, val leadMinutes: Int = 10, val quiet: Boolean = false,
    val biometric: Boolean = false, val accent: String = "", val opacity: Float = 1f,
    val compact: Boolean = false, val motion: Boolean = true, val haptics: Boolean = true,
    val dashboard: List<String> = listOf("live", "schedule", "changes", "grades", "homework", "events"),
    val syncMode: String = "automatic", val gradeColors: Map<String, String> = emptyMap(),
    val historyDays: Int = 90, val enabledEvents: List<EventCategory> = EventCategory.entries,
    val hideEventDetails: Boolean = true, val carouselLimit: Int = 12,
    val quietStart: Int? = null, val quietEnd: Int? = null, val groupGradeNotifications: Boolean = false,
    val showFinalInCarousel: Boolean = true, val showGradeWeight: Boolean = true, val showGradeDate: Boolean = true,
    val offlineWeeks: Int = 2, val dailySummary: Boolean = false, val weeklySummary: Boolean = false,
    val summaryHour: Int = 18, val homeworkLead: Int = 60,
    val glassEnabled: Boolean = true, val glassProfile: String = "Automatic", val glassQuality: String = "automatic",
    val glassBlur: Float = 8f, val glassRefraction: Float = 24f, val glassOpacity: Float = .5f,
    val glassRadius: Float = 30f, val glassHighlights: Boolean = true, val glassMotion: Boolean = true, val glassNav: Boolean = true,
    val glassCards: Boolean = true, val glassButtons: Boolean = false, val glassHeader: Boolean = false,
    val glassHighlightStrength: Float = .75f, val glassTint: Float = .12f,
    val disabledNoticeTypes: List<String> = emptyList(), val dashboardDensity: String = "system",
    val journalMode: String = "Таблица", val carouselSize: String = "Стандартный",
    val showGradeWork: Boolean = true, val showGradeAverage: Boolean = true, val showGradeAttendance: Boolean = true,
    val showGradeRank: Boolean = false, val carouselDateGroups: Boolean = false, val carouselHaptics: Boolean = true,
    val glassControls: Boolean = false, val glassDialogs: Boolean = false,
    val eventPreviewLimit: Int = 3, val eventPreviewCategories: List<EventCategory> = EventCategory.entries,
    val eventPreviewUnreadOnly: Boolean = false, val eventGroupMode: String = "date", val eventOldestFirst: Boolean = false,
    val notificationDays: List<Int> = (1..7).toList(), val hideGradeDetails: Boolean = true, val hideHomeworkDetails: Boolean = true,
    val hidePersonalDetails: Boolean = true, val noticeSound: Boolean = true
) {
    fun zoneId(schoolOffsetSeconds: Int? = null): ZoneId =
        zone.takeIf(String::isNotBlank)?.let { runCatching { ZoneId.of(it) }.getOrNull() }
            ?: schoolOffsetSeconds?.takeIf { it in -50_400..50_400 }?.let(ZoneOffset::ofTotalSeconds)
            ?: ZoneId.systemDefault()
}
val lessonOrder = compareBy<Lesson>({ it.date }, { it.start.ifBlank { "99:99" } }, { it.number }, { it.id })
fun monday(date: LocalDate): LocalDate = date.with(TemporalAdjusters.previousOrSame(DayOfWeek.MONDAY))

data class DayState(
    val current: Lesson?, val next: Lesson?, val nextDay: Lesson?, val active: List<Lesson>,
    val cancelled: Int, val target: Instant?, val progress: Float, val dayProgress: Float,
    val state: String, val remaining: Int, val breakMinutes: Long?, val untimed: Lesson?
) {
    val focus get() = current ?: next ?: untimed
    val upcoming get() = next ?: untimed ?: nextDay
}

fun dayState(rows: List<Lesson>, now: Instant, zone: ZoneId): DayState {
    val date = now.atZone(zone).toLocalDate().toString()
    val today = rows.filter { it.date == date || (it.date == LocalDate.parse(date).minusDays(1).toString() && it.endAt(zone)?.isAfter(now) == true) }
    val active = today.filterNot(Lesson::cancelled).sortedWith(lessonOrder)
    val starts = active.associateWith { it.startAt(zone) }
    val ends = active.associateWith { lesson ->
        val start = starts[lesson]
        lesson.endAt(zone)?.takeIf { start == null || it.isAfter(start) }
    }
    val current = active.firstOrNull { lesson ->
        val start = starts[lesson]
        val end = ends[lesson]
        start != null && end != null && now >= start && now < end
    }
    val next = active.firstOrNull { starts[it]?.isAfter(now) == true }
    val untimed = active.firstOrNull { lesson ->
        val start = starts[lesson]
        val end = ends[lesson]
        (start == null || end == null) && (end == null || end.isAfter(now))
    }
    val nextDay = rows.filter { it.date > date && !it.cancelled }.minWithOrNull(lessonOrder)
    val end = ends.values.filterNotNull().maxOrNull()
    val start = starts.values.filterNotNull().minOrNull()
    val previous = ends.values.filterNotNull().filter { it <= now }.maxOrNull()
    val lastEnd = current?.endAt(zone) ?: previous
    val breakMinutes = if (lastEnd != null && next != null)
        starts[next]?.let { ((it.epochSecond - lastEnd.epochSecond) / 60).coerceAtLeast(0) } else null
    val state = when {
        current != null -> "Идёт занятие"
        next != null && previous != null -> "Перемена"
        next != null -> "До начала занятий"
        today.isEmpty() -> "На сегодня занятий нет"
        active.isEmpty() -> "Все занятия отменены"
        untimed != null -> "Время сегодняшних занятий не указано"
        else -> "Учебный день закончился"
    }
    val currentStart = current?.let { starts[it] }
    val currentEnd = current?.let { ends[it] }
    return DayState(current, next, nextDay, active, today.size - active.size,
        currentEnd ?: next?.let { starts[it] },
        fraction(currentStart, currentEnd, now), fraction(start, end, now),
        state, active.count { ends[it]?.isAfter(now) ?: true }, breakMinutes, untimed)
}

private fun fraction(start: Instant?, end: Instant?, now: Instant): Float {
    if (start == null || end == null || end <= start) return 0f
    return ((now.epochSecond - start.epochSecond).toFloat() / (end.epochSecond - start.epochSecond)).coerceIn(0f, 1f)
}

fun differences(before: List<Lesson>, after: List<Lesson>, at: Long): List<Change> {
    val old = before.associateBy(Lesson::id)
    val current = after.associateBy(Lesson::id)
    return after.mapNotNull { lesson ->
        val previous = old[lesson.id] ?: return@mapNotNull Change(at, listOf("Добавлено"), null, lesson)
        val kinds = buildList {
            if (lesson.cancelled != previous.cancelled) add(if (lesson.cancelled) "Отмена" else "Восстановление")
            if (lesson.date != previous.date || lesson.number != previous.number) add("Перенос")
            if (lesson.start != previous.start || lesson.end != previous.end) add("Время")
            if (lesson.name != previous.name) add("Замена предмета")
            if (lesson.room != previous.room) add("Кабинет")
            if (lesson.teacher != previous.teacher || lesson.teacherIds != previous.teacherIds) add("Преподаватель")
            if (lesson.topic != null && previous.topic != null && lesson.topic != previous.topic) add("Тема")
        }
        if (kinds.isEmpty()) null else Change(at, kinds, previous, lesson)
    } + before.filter { it.id !in current }.map { Change(at, listOf("Убрано из расписания"), it, null) }
}

fun average(grades: List<Grade>): Double? {
    val numeric = grades.filter { it.included && (it.gradingType == null || it.gradingType.equals("mark5", true)) }.mapNotNull { grade ->
        grade.value.toIntOrNull()?.takeIf { it in 1..5 }?.let { it to (grade.weight?.takeIf { w -> w > 0 && w.isFinite() } ?: 1.0) }
    }
    val scale = numeric.maxOfOrNull { it.second } ?: return null
    return numeric.sumOf { (mark, weight) -> mark * (weight / scale) } / numeric.sumOf { it.second / scale }
}

data class JournalRow(val subject: String, val marks: List<Grade>, val finalMarks: List<Grade>)

fun journalRows(marks: List<Grade>, final: List<Grade> = emptyList(), subjects: List<String> = emptyList()): List<JournalRow> {
    val bySubject = marks.groupBy(Grade::subject)
    val finalBySubject = final.groupBy(Grade::subject)
    return (bySubject.keys + finalBySubject.keys + subjects).distinct().sorted().map { subject ->
        JournalRow(subject, bySubject[subject].orEmpty().sortedBy(Grade::date),
            finalBySubject[subject].orEmpty().sortedBy(Grade::date))
    }
}

data class WidgetListPlan(val capacity: Int, val rowHeight: Int, val detailed: Boolean)

fun widgetListPlan(height: Int, count: Int, header: Int, footer: Int, preferCompact: Boolean,
                   compactHeight: Int = 20, detailHeight: Int = 34): WidgetListPlan {
    val available = (height - header).coerceAtLeast(0)
    val detail = !preferCompact && count <= available / detailHeight
    val row = if (detail) detailHeight else compactHeight
    val space = if (count > available / row) available - footer else available
    return WidgetListPlan((space / row).coerceIn(1, 80), row, detail)
}

fun pageCount(size: Int, capacity: Int): Int = maxOf(1, (size + capacity - 1) / capacity)
fun <T> pageOf(rows: List<T>, page: Int, capacity: Int): List<T> =
    rows.drop(page.coerceIn(0, pageCount(rows.size, capacity) - 1) * capacity).take(capacity)

fun countdown(seconds: Long): String {
    val value = seconds.coerceAtLeast(0)
    return if (value < 3600) "%02d:%02d".format(java.util.Locale.ROOT, value / 60, value % 60)
    else "%d:%02d:%02d".format(java.util.Locale.ROOT, value / 3600, value / 60 % 60, value % 60)
}
fun minutesUntil(now: Instant, target: Instant?): Long? =
    target?.let { ceil((it.epochSecond - now.epochSecond).coerceAtLeast(0) / 60.0).toLong() }

object OAuth {
    const val CLIENT_ID = "b8006d75-70a9-4291-885c-13d8511bb2ae"
    const val CALLBACK = "eekrdnevnik://oauth/callback"

    enum class Access(val label: String, val scope: String?) {
        PROVIDER("По умолчанию", null),
        PROFILE("Только профиль", "CommonInfo"),
        STUDY("Профиль и учёба", "CommonInfo,EducationalInfo")
    }

    fun authorizationUrl(clientId: String = CLIENT_ID, state: String? = null, access: Access = Access.PROVIDER): String? {
        val client = clientId.trim().takeIf { it.matches(Regex("[A-Za-z0-9._-]{6,128}")) } ?: return null
        val params = linkedMapOf("response_type" to "token", "client_id" to client)
        access.scope?.let { params["scope"] = it }
        if (state != null) {
            params["redirect_uri"] = CALLBACK
            params["state"] = state
        }
        return "https://login.dnevnik.ru/oauth2?" + params.entries.joinToString("&") { (key, value) ->
            "$key=${java.net.URLEncoder.encode(value, StandardCharsets.UTF_8.name())}"
        }
    }

    private fun params(raw: String?): Map<String, List<String>> = raw.orEmpty().split("&")
        .mapNotNull {
            val (k, v) = (it.split("=", limit = 2) + "").take(2)
            if (k.isBlank()) null else k to URLDecoder.decode(v.replace("+", "%2B"), StandardCharsets.UTF_8.name())
        }.groupBy({ it.first }, { it.second })

    fun token(input: String, expectedState: String? = null): String? = runCatching {
        val source = input.trim()
        val candidate = if (source.contains("://")) {
            val url = URI(source)
            if (expectedState != null && (url.scheme != "eekrdnevnik" || url.host != "oauth" || url.path != "/callback" || url.userInfo != null || url.port != -1)) return null
            val query = params(url.rawQuery)
            val fragment = params(url.rawFragment)
            fun entries(key: String) = query[key].orEmpty() + fragment[key].orEmpty()
            if (entries("error").isNotEmpty() || (expectedState != null && entries("state").singleOrNull() != expectedState)) return null
            entries("access_token").singleOrNull()
        } else if (expectedState == null) source else null
        candidate?.takeIf { it.length in 8..4096 && it.none { c -> c.isWhitespace() || c in ":/&?#" || c.isISOControl() } }
    }.getOrNull()
}
