package com.eekrob.eekrdnevnik

import kotlinx.serialization.Serializable

enum class SyncSection(val key: String, val label: String) {
    SCHEDULE("schedule", "Расписание"), BELLS("bells", "Звонки"), GRADES("grades", "Оценки"),
    FINAL("final", "Итоговые оценки"), HOMEWORK("homework", "Домашние задания"),
    ATTENDANCE("attendance", "Посещаемость"), ANALYTICS("analytics", "Аналитика"),
    ATTACHMENTS("attachments", "Вложения"), PERIODS("periods", "Учебные периоды")
}
@Serializable data class SectionSync(val attempted: Long = 0, val succeeded: Long = 0,
    val status: Int? = null, val from: String? = null, val to: String? = null, val complete: Boolean? = null) {
    val available get() = status?.let { it !in listOf(403, 404) }
    fun due(now: Long, interval: Long = 1_200_000) = now - maxOf(attempted, succeeded) >= interval
}
enum class SyncMode(val key: String, val label: String) {
    AUTOMATIC("automatic", "Автоматический"), ECONOMY("economy", "Энергосберегающий"),
    WIFI("wifi", "Только Wi-Fi"), FOREGROUND("foreground", "При открытии"), MANUAL("manual", "Ручной")
}
@Serializable enum class EventCategory(val label: String) {
    @kotlinx.serialization.SerialName("grades") GRADES("Оценки"),
    @kotlinx.serialization.SerialName("schedule") SCHEDULE("Расписание"),
    @kotlinx.serialization.SerialName("homework") HOMEWORK("Задания"),
    @kotlinx.serialization.SerialName("attendance") ATTENDANCE("Посещаемость"),
    @kotlinx.serialization.SerialName("system") SYSTEM("Система")
}
@Serializable data class AcademicEvent(val id: String, val category: EventCategory, val objectId: String,
    val title: String, val detail: String, val detected: Long, val date: String? = null,
    val before: String? = null, val after: String? = null, val read: Boolean = false,
    val archived: Boolean = false, val pinned: Boolean = false, val favorite: Boolean = false) {
    val important: Boolean get() = when (category) {
        EventCategory.SYSTEM -> objectId in listOf("auth","sync") && title != "Синхронизация восстановлена"
        EventCategory.SCHEDULE -> title.split(" · ").any { it in listOf("Отмена", "Перенос", "Время", "Убрано из расписания") }
        else -> title in listOf("Оценка удалена", "Изменился срок задания")
    }
}
object EventEngine {
    private fun stable(id: String) = id.isNotEmpty() && id.all { it in '0'..'9' }
    fun grades(previous: List<Grade>, incoming: List<Grade>, baseline: SectionSync, at: Long,
               from: String, to: String, complete: Boolean = false): List<AcademicEvent> {
        val oldFrom = baseline.from ?: return emptyList()
        val oldTo = baseline.to ?: return emptyList()
        if (baseline.succeeded <= 0) return emptyList()
        val old = previous.filter { stable(it.id) }.associateBy(Grade::id)
        val events = incoming.filter { stable(it.id) }.mapNotNull { grade ->
            val date = grade.date.take(10)
            if (date.isBlank() || date !in maxOf(oldFrom, from)..to) return@mapNotNull null
            val prior = old[grade.id]
            if (prior?.value == grade.value) return@mapNotNull null
            AcademicEvent("grades-$at-${grade.id}", EventCategory.GRADES, grade.id,
                if (prior == null) "Новая оценка" else "Оценка изменена",
                grade.subject + " · " + (prior?.let { "${it.value} → " } ?: "") + grade.value,
                at, grade.date, prior?.value, grade.value)
        }
        if (!complete || oldFrom != from || oldTo != to || incoming.any { !stable(it.id) }) return events
        val ids = incoming.map(Grade::id).toSet()
        return events + old.values.filter { it.id !in ids && it.date.take(10) in from..to }.map { grade ->
            AcademicEvent("grades-$at-${grade.id}-removed", EventCategory.GRADES, grade.id,
                "Оценка удалена", "${grade.subject} · ${grade.value}", at, grade.date, grade.value)
        }
    }
    fun homework(previous: List<Homework>, incoming: List<Homework>, baseline: SectionSync, at: Long): List<AcademicEvent> {
        val from = baseline.from ?: return emptyList()
        val to = baseline.to ?: return emptyList()
        if (baseline.succeeded <= 0) return emptyList()
        val old = previous.associateBy(Homework::id)
        return incoming.filter { stable(it.id) }.mapNotNull { task ->
            val prior = old[task.id]
            if (prior == null && task.date !in from..to) return@mapNotNull null
            val title = when {
                prior == null -> "Новое задание"
                prior.date != task.date -> "Изменился срок задания"
                prior.text != task.text -> "Задание изменено"
                (task.fileIds.toSet() - prior.fileIds.toSet()).isNotEmpty() -> "Добавлено вложение"
                else -> return@mapNotNull null
            }
            AcademicEvent("homework-$at-${task.id}", EventCategory.HOMEWORK, task.id, title, task.subject,
                at, task.date, prior?.date, task.date)
        }
    }
    fun schedule(changes: List<Change>) = changes.mapNotNull { change ->
        val lesson = change.after ?: change.before ?: return@mapNotNull null
        AcademicEvent("schedule-${change.date}-${lesson.id}-${change.kinds.joinToString()}", EventCategory.SCHEDULE,
            lesson.id, change.kinds.joinToString(" · "), "${lesson.name} · ${lesson.details}", change.date,
            lesson.date, change.before?.details, change.after?.details)
    }
}
fun Snapshot.section(section: SyncSection) = syncSections[section.key] ?: SectionSync()
fun Snapshot.record(section: SyncSection, at: Long, status: Int, from: String? = null, to: String? = null, complete: Boolean? = null): Snapshot {
    val info = section(section)
    val next = if (status == 200) SectionSync(at, at, status, from, to, complete) else info.copy(attempted = at, status = status)
    return copy(syncSections = syncSections + (section.key to next))
}
fun Snapshot.appendEvents(incoming: List<AcademicEvent>, at: Long, retention: Int) = copy(events =
    (incoming + events).filter { it.pinned || it.favorite || it.detected >= at - retention.coerceIn(1, 365) * 86_400_000L }
        .distinctBy { it.id }.sortedWith(compareByDescending<AcademicEvent> { it.detected }.thenByDescending { it.id }))
fun mergeGrades(previous: List<Grade>, incoming: List<Grade>) = (incoming + previous).distinctBy(Grade::id).sortedByDescending(Grade::date)
val defaultGradeColors = mapOf("5" to "4CAF70", "4" to "9ACC78", "3" to "F6AE52", "2" to "F06464", "1" to "B55375", "other" to "8197AC")
fun gradeColorHex(value: String, custom: Map<String, String> = emptyMap()): String {
    val base = if (value.matches(Regex("[1-5][+-]"))) value.take(1) else value
    val key = if (base in defaultGradeColors) base else "other"
    return custom[key]?.takeIf { it.matches(Regex("[0-9a-fA-F]{6}")) } ?: defaultGradeColors.getValue(key)
}

fun journalCSV(rows: List<JournalRow>, official: Map<String, Double> = emptyMap()): String {
    fun quote(text: String): String {
        val cleaned = if (text.firstOrNull() in listOf('=', '+', '-', '@', '\t', '\r')) "'$text" else text
        return "\"" + cleaned.replace("\"", "\"\"") + "\""
    }
    val table = listOf(listOf("Предмет", "Оценки", "Средний (официальный при наличии)", "Итог")) + rows.map {
        listOf(it.subject, it.marks.joinToString(" ") { grade -> grade.value },
            (official[it.subject] ?: average(it.marks))?.let { score -> "%.2f".format(java.util.Locale.ROOT, score) }.orEmpty(),
            it.finalMarks.joinToString(" ") { grade -> grade.value })
    }
    return "\uFEFF" + table.joinToString("\r\n", postfix = "\r\n") { row -> row.joinToString(";", transform = ::quote) }
}

val dashboardBlockLabels = linkedMapOf(
    "live" to "Текущее занятие и таймер", "schedule" to "Учебный день", "changes" to "Изменения",
    "grades" to "Успеваемость", "homework" to "Задания", "events" to "События", "sync" to "Синхронизация",
    "current" to "Текущая пара", "next" to "Следующая пара", "endTimer" to "До конца занятия", "startTimer" to "До начала занятия",
    "break" to "Перемена", "lessonProgress" to "Прогресс занятия", "dayProgress" to "Прогресс дня", "remaining" to "Оставшиеся пары",
    "today" to "Расписание сегодня", "tomorrow" to "Расписание завтра", "nextDay" to "Ближайший учебный день",
    "average" to "Средний балл", "final" to "Итоговые оценки", "rank" to "Рейтинг", "attendance" to "Посещаемость", "goals" to "Учебные цели"
)
val standardDashboard = listOf("live","schedule","changes","grades","homework","events")

data class NoticeType(val id: String, val label: String, val category: EventCategory)
val noticeTypes = listOf(
    NoticeType("grade-new", "Новая оценка", EventCategory.GRADES),
    NoticeType("grade-change", "Оценка изменена", EventCategory.GRADES),
    NoticeType("grade-remove", "Оценка удалена", EventCategory.GRADES),
    NoticeType("final", "Итоговая оценка", EventCategory.GRADES),
    NoticeType("average-up", "Средний балл вырос", EventCategory.GRADES),
    NoticeType("average-down", "Средний балл снизился", EventCategory.GRADES),
    NoticeType("rank", "Изменилось место в группе", EventCategory.GRADES),
    NoticeType("goal", "Достигнута учебная цель", EventCategory.GRADES),
    NoticeType("cancel", "Отмена", EventCategory.SCHEDULE),
    NoticeType("restore", "Восстановление", EventCategory.SCHEDULE),
    NoticeType("move", "Перенос", EventCategory.SCHEDULE),
    NoticeType("time", "Время", EventCategory.SCHEDULE),
    NoticeType("day-start", "Изменилось начало учебного дня", EventCategory.SCHEDULE),
    NoticeType("day-end", "Изменилось окончание учебного дня", EventCategory.SCHEDULE),
    NoticeType("subject", "Замена предмета", EventCategory.SCHEDULE),
    NoticeType("room", "Кабинет", EventCategory.SCHEDULE),
    NoticeType("teacher", "Преподаватель", EventCategory.SCHEDULE),
    NoticeType("topic", "Тема", EventCategory.SCHEDULE),
    NoticeType("add", "Добавлено", EventCategory.SCHEDULE),
    NoticeType("remove", "Убрано из расписания", EventCategory.SCHEDULE),
    NoticeType("start", "Скоро начало занятия", EventCategory.SCHEDULE),
    NoticeType("end", "Скоро конец занятия", EventCategory.SCHEDULE),
    NoticeType("lesson-start", "Начало занятия", EventCategory.SCHEDULE),
    NoticeType("lesson-end", "Окончание занятия", EventCategory.SCHEDULE),
    NoticeType("break-start", "Начало перемены", EventCategory.SCHEDULE),
    NoticeType("break-end", "Окончание перемены", EventCategory.SCHEDULE),
    NoticeType("task-new", "Новое задание", EventCategory.HOMEWORK),
    NoticeType("task-change", "Задание изменено", EventCategory.HOMEWORK),
    NoticeType("task-date", "Изменился срок задания", EventCategory.HOMEWORK),
    NoticeType("task-file", "Добавлено вложение", EventCategory.HOMEWORK),
    NoticeType("homework", "Напоминание о задании", EventCategory.HOMEWORK),
    NoticeType("due-soon", "Приближается срок задания", EventCategory.HOMEWORK),
    NoticeType("overdue", "Срок задания прошёл", EventCategory.HOMEWORK),
    NoticeType("personal", "Учебное напоминание", EventCategory.HOMEWORK),
    NoticeType("absent", "Зафиксирован пропуск", EventCategory.ATTENDANCE),
    NoticeType("attendance-change", "Изменена отметка посещаемости", EventCategory.ATTENDANCE),
    NoticeType("late", "Зафиксировано опоздание", EventCategory.ATTENDANCE),
    NoticeType("attendance-new", "Новая отметка посещаемости", EventCategory.ATTENDANCE),
    NoticeType("auth", "Необходим повторный вход", EventCategory.SYSTEM),
    NoticeType("release", "Доступно обновление", EventCategory.SYSTEM),
    NoticeType("sync", "Ошибка синхронизации", EventCategory.SYSTEM),
    NoticeType("resumed", "Синхронизация восстановлена", EventCategory.SYSTEM),
    NoticeType("file-ok", "Файл загружен", EventCategory.SYSTEM),
    NoticeType("file-error", "Ошибка загрузки файла", EventCategory.SYSTEM),
    NoticeType("timer", "Таймер задания", EventCategory.SYSTEM),
)
fun Preferences.allowsDay(date: java.time.Instant, zone: java.time.ZoneId) = date.atZone(zone).dayOfWeek.value in notificationDays
fun Preferences.redact(category: EventCategory) = biometric || hideEventDetails || when (category) {
    EventCategory.GRADES -> hideGradeDetails
    EventCategory.HOMEWORK -> hideHomeworkDetails
    else -> hidePersonalDetails
}
fun Preferences.allowsNotice(id: String, category: EventCategory) = category in enabledEvents && id !in disabledNoticeTypes
fun Preferences.allowsNotice(event: AcademicEvent): Boolean {
    if (event.category !in enabledEvents) return false
    if (event.title == "Итоговая оценка изменена") return allowsNotice("final", EventCategory.GRADES)
    val titles = event.title.split(" · ")
    val types = noticeTypes.filter { it.category == event.category && it.label in titles }
    return types.isEmpty() || types.any { allowsNotice(it.id, it.category) }
}
data class LessonNotice(val id: String, val kind: String, val at: java.time.Instant, val title: String, val detail: String)
fun lessonNotices(lessons: List<Lesson>, zone: java.time.ZoneId, lead: Int): List<LessonNotice> = buildList {
    fun addNotice(lesson: Lesson, at: java.time.Instant, kind: String, title: String) {
        add(LessonNotice(lesson.id, kind, at, title, lesson.name))
    }
    val leadSeconds = lead.coerceIn(1,60) * 60L
    val active = lessons.filterNot(Lesson::cancelled).sortedWith(lessonOrder)
    active.forEach { lesson ->
        lesson.startAt(zone)?.let { start ->
            addNotice(lesson, start.minusSeconds(leadSeconds), "start", "Скоро начало занятия")
            addNotice(lesson, start, "lesson-start", "Начало занятия")
        }
        lesson.endAt(zone)?.let { end ->
            addNotice(lesson, end.minusSeconds(leadSeconds), "end", "Скоро конец занятия")
            addNotice(lesson, end, "lesson-end", "Окончание занятия")
        }
    }
    active.groupBy(Lesson::date).values.filter { day -> day.all { it.startAt(zone) != null && it.endAt(zone) != null } }
        .forEach { day -> day.zipWithNext().forEach { (previous, next) ->
            val end = previous.endAt(zone)
            val start = next.startAt(zone)
            if (end != null && start != null && end < start) {
                addNotice(previous, end, "break-start", "Начало перемены")
                addNotice(next, start, "break-end", "Окончание перемены")
            }
        } }
}

object NotificationEngine {
    fun quietEnd(now: java.time.Instant, zone: java.time.ZoneId, start: Int?, end: Int?): java.time.Instant? {
        if (start == null || end == null || start !in 0..23 || end !in 0..23 || start == end) return null
        val day = now.atZone(zone).toLocalDate()
        val startTime = day.atTime(start, 0).atZone(zone).toInstant()
        val endTime = day.atTime(end, 0).atZone(zone).toInstant()
        return if (start < end) endTime.takeIf { now >= startTime && now < it }
        else when { now < endTime -> endTime; now >= startTime -> day.plusDays(1).atTime(end, 0).atZone(zone).toInstant(); else -> null }
    }
}

fun analyticsEvents(previous: PeriodAnalytics?, incoming: PeriodAnalytics, period: ReportingPeriod, at: Long, recentFrom: String? = null): List<AcademicEvent> = buildList {
    if (previous == null) return@buildList
    if (recentFrom != null && previous.marksComplete == true && previous.marks != null && incoming.marks != null &&
        previous.marksFrom != null && previous.marksTo != null && incoming.marksFrom != null && incoming.marksTo != null) {
        val baseline = SectionSync(at, (at-1).coerceAtLeast(1), 200, previous.marksFrom, previous.marksTo, true)
        addAll(EventEngine.grades(previous.marks, incoming.marks, baseline, at, incoming.marksFrom, incoming.marksTo, incoming.marksComplete == true)
            .filter { event -> event.date?.take(10)?.let { it < recentFrom } == true })
    }

    if (previous.final != null && incoming.final != null) {
        val old = previous.final.associateBy(Grade::id)
        incoming.final.filter { it.id.isNotBlank() && it.id.all(Char::isDigit) }.forEach { grade ->
            val prior = old[grade.id]
            if (prior?.value != grade.value) add(AcademicEvent("final-${period.id}-$at-${grade.id}", EventCategory.GRADES, grade.id,
                if (prior == null) "Итоговая оценка" else "Итоговая оценка изменена",
                grade.subject + " · " + (prior?.let { "${it.value} → " } ?: "") + grade.value, at, grade.date, prior?.value, grade.value))
        }
    }
    if (previous.marks != null && incoming.marks != null && (incoming.marks.map(Grade::id).toSet().containsAll(previous.marks.map(Grade::id)) ||
          (previous.marksComplete == true && incoming.marksComplete == true && previous.marksFrom == incoming.marksFrom && previous.marksTo == incoming.marksTo))) {
        val before = average(previous.marks)
        val after = average(incoming.marks)
        if (before != null && after != null && kotlin.math.abs(before - after) >= .005) add(AcademicEvent("average-${period.id}-$at",
            EventCategory.GRADES, period.id, if (after > before) "Средний балл вырос" else "Средний балл снизился",
            period.name + " · расчёт по кэшу", at, before = "%.2f".format(java.util.Locale.ROOT, before), after = "%.2f".format(java.util.Locale.ROOT, after)))
    }
    if (previous.ranks != null && incoming.ranks != null) {
        val old = previous.ranks.associateBy(GroupRank::id)
        incoming.ranks.forEach { rank ->
            val past = old[rank.id]
            if (past != null && past.position != rank.position) add(AcademicEvent("rank-${period.id}-$at-${rank.id}", EventCategory.GRADES,
                rank.id, "Изменилось место в группе", rank.subject, at, before = "${past.position} из ${past.participants}", after = "${rank.position} из ${rank.participants}"))
        }
    }
    if (previous.attendanceRecords != null && incoming.attendanceRecords != null) {
        val old = previous.attendanceRecords.associateBy(AttendanceRecord::lessonId)
        incoming.attendanceRecords.forEach { record ->
            val prior = old[record.lessonId]
            if (prior?.status != record.status) {
                val title = when {
                    prior != null -> "Изменена отметка посещаемости"
                    record.status.equals("absent", true) -> "Зафиксирован пропуск"
                    record.status.equals("late", true) -> "Зафиксировано опоздание"
                    else -> "Новая отметка посещаемости"
                }
                add(AcademicEvent("attendance-${period.id}-$at-${record.lessonId}", EventCategory.ATTENDANCE, record.lessonId,
                    title, (record.subject ?: "Занятие") + " · " + record.status, at, record.created ?: record.date, prior?.status, record.status))
            }
        }
    }
}
fun PeriodAnalytics.merge(incoming: PeriodAnalytics): PeriodAnalytics {
    val comparable = incoming.marksComplete == true && marksComplete == true && marksFrom != null && marksTo != null &&
        marksFrom == incoming.marksFrom && marksTo == incoming.marksTo
    val old = marks.orEmpty().filter { mark ->
        !comparable || mark.id.isEmpty() || !mark.id.all(Char::isDigit) || mark.date.take(10) !in marksFrom.orEmpty()..marksTo.orEmpty()
    }
    return PeriodAnalytics(incoming.marks?.let { mergeGrades(old, it) } ?: marks,
        incoming.final?.let { mergeGrades(final.orEmpty(), it) } ?: final, incoming.attendance ?: attendance, incoming.ranks ?: ranks,
        incoming.officialAverages ?: officialAverages, incoming.subjects ?: subjects,
        incoming.attendanceRecords?.let { (it + attendanceRecords.orEmpty()).distinctBy(AttendanceRecord::lessonId) } ?: attendanceRecords,
        if (incoming.marks != null) incoming.marksFrom else marksFrom,
        if (incoming.marks != null) incoming.marksTo else marksTo,
        if (incoming.marks != null) incoming.marksComplete else marksComplete)
}

fun nextSummary(now: java.time.Instant, zone: java.time.ZoneId, hour: Int, weekly: Boolean): java.time.Instant? {
    val today = now.atZone(zone).toLocalDate()
    return (0L..7L).map { today.plusDays(it) }.filter { !weekly || it.dayOfWeek == java.time.DayOfWeek.SUNDAY }
        .map { it.atTime(hour.coerceIn(0,23), 0).atZone(zone).toInstant() }.firstOrNull { it > now }
}

fun systemEvents(previous: Snapshot, incoming: Snapshot, at: Long): List<AcademicEvent> {
    val old = SyncSection.entries.map(previous::section)
    val updated = SyncSection.entries.map(incoming::section)
    if (old.none { it.status == 401 } && updated.any { it.status == 401 }) {
        return listOf(AcademicEvent("system-auth-$at", EventCategory.SYSTEM, "auth", "Необходим повторный вход", "API отклонил авторизацию", at))
    }
    fun temporary(state: SectionSync) = state.status?.let { it == 0 || it == 429 || it >= 500 } == true
    if (old.none(::temporary) && updated.any { temporary(it) && it.succeeded > 0 }) {
        return listOf(AcademicEvent("system-sync-$at", EventCategory.SYSTEM, "sync", "Ошибка синхронизации", "Сохранённые данные остаются доступны", at))
    }
    if (old.any(::temporary) && updated.none(::temporary)) {
        return listOf(AcademicEvent("system-resumed-$at", EventCategory.SYSTEM, "sync", "Синхронизация восстановлена", "Учебные данные обновлены", at))
    }
    return emptyList()
}
fun goalEvents(before: Snapshot, after: Snapshot, at: Long): List<AcademicEvent> {
    val old = before.study.goals.associateBy(StudyEntryItem::id)
    return after.study.goals.mapNotNull { goal ->
        val prior = old[goal.id] ?: return@mapNotNull null
        if (goal.target <= 0 || goal.count < goal.target || prior.count >= goal.target) null
        else AcademicEvent("goal-$at-${goal.id}", EventCategory.GRADES, goal.id, "Достигнута учебная цель", goal.title, at)
    }
}

fun retainLessonMetadata(previous: List<Lesson>, incoming: List<Lesson>): List<Lesson> {
    val old = previous.associateBy(Lesson::id)
    return incoming.map { row ->
        val prior = old[row.id] ?: return@map row
        val sameSlot = row.date == prior.date && row.number == prior.number
        row.copy(start = if (sameSlot && row.start.isBlank()) prior.start else row.start,
            end = if (sameSlot && row.end.isBlank()) prior.end else row.end,
            cancelled = if (row.statusKnown == false) prior.cancelled else row.cancelled,
            name = if (row.name == "Предмет не указан") prior.name else row.name,
            room = row.room.ifBlank { prior.room },
            teacher = if (row.teacher.isBlank() && (row.teacherIds == null || row.teacherIds == prior.teacherIds)) prior.teacher else row.teacher,
            subjectId = row.subjectId ?: prior.subjectId, teacherIds = row.teacherIds ?: prior.teacherIds, topic = row.topic ?: prior.topic)
    }
}


fun dayBoundaryEvents(previous: List<Lesson>, incoming: List<Lesson>, zone: java.time.ZoneId, at: Long): List<AcademicEvent> = buildList {
    val before = previous.groupBy(Lesson::date)
    val after = incoming.groupBy(Lesson::date)
    (before.keys intersect after.keys).sorted().forEach { date ->
        val old = before.getValue(date); val new = after.getValue(date)
        if (!new.map(Lesson::id).toSet().containsAll(old.map(Lesson::id))) return@forEach
        val oldActive = old.filterNot(Lesson::cancelled); val newActive = new.filterNot(Lesson::cancelled)
        fun known(rows: List<Lesson>) = rows.isNotEmpty() && rows.all { it.startAt(zone) != null && it.endAt(zone) != null }
        if (!known(oldActive) || !known(newActive)) return@forEach
        val firstOld = oldActive.minBy { it.startAt(zone)!! }; val firstNew = newActive.minBy { it.startAt(zone)!! }
        val lastOld = oldActive.maxBy { it.endAt(zone)!! }; val lastNew = newActive.maxBy { it.endAt(zone)!! }
        if (firstOld.startAt(zone) != firstNew.startAt(zone)) add(AcademicEvent("schedule-day-start-$date-$at", EventCategory.SCHEDULE, firstNew.id,
            "Изменилось начало учебного дня", "$date · ${firstOld.start} → ${firstNew.start}", at, date, firstOld.start, firstNew.start))
        if (lastOld.endAt(zone) != lastNew.endAt(zone)) add(AcademicEvent("schedule-day-end-$date-$at", EventCategory.SCHEDULE, lastNew.id,
            "Изменилось окончание учебного дня", "$date · ${lastOld.end} → ${lastNew.end}", at, date, lastOld.end, lastNew.end))
    }
}
data class DeadlineCheck(val watch: Map<String, Long>, val events: List<AcademicEvent>)
fun deadlineEvents(snapshot: Snapshot, zone: java.time.ZoneId, at: Long, lead: Int): DeadlineCheck {
    val watch = mutableMapOf<String, Long>(); val events = mutableListOf<AcademicEvent>()
    val margin = lead.coerceIn(1,1440) * 60_000L
    for (task in snapshot.tasks.filter { it.id !in snapshot.done }) {
        val due = runCatching { java.time.LocalDate.parse(task.date).plusDays(1).atStartOfDay(zone).toInstant().toEpochMilli() }.getOrNull() ?: continue
        watch[task.id] = due
        val last = snapshot.deadlineChecked
        if (last <= 0 || last > at || snapshot.deadlineWatch[task.id] != due) continue
        val (kind, title) = when {
            last < due && due <= at -> "overdue" to "Срок задания прошёл"
            last < due - margin && due - margin <= at && at < due -> "soon" to "Приближается срок задания"
            else -> continue
        }
        events += AcademicEvent("deadline-$kind-${task.id}-$due", EventCategory.HOMEWORK, task.id, title,
            task.subject + " · локальная отметка выполнения", at, task.date)
    }
    return DeadlineCheck(watch, events)
}
