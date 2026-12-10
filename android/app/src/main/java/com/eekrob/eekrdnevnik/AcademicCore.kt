package com.eekrob.eekrdnevnik

import kotlinx.serialization.Serializable

enum class SyncSection(val key: String, val label: String) {
    SCHEDULE("schedule", "Расписание"), BELLS("bells", "Звонки"), GRADES("grades", "Оценки"),
    FINAL("final", "Итоговые оценки"), HOMEWORK("homework", "Домашние задания"),
    ATTENDANCE("attendance", "Посещаемость"), ANALYTICS("analytics", "Аналитика"),
    ATTACHMENTS("attachments", "Вложения"), PERIODS("periods", "Учебные периоды")
}
@Serializable data class SectionSync(val attempted: Long = 0, val succeeded: Long = 0,
    val status: Int? = null, val from: String? = null, val to: String? = null) {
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
    val archived: Boolean = false, val pinned: Boolean = false)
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
fun Snapshot.record(section: SyncSection, at: Long, status: Int, from: String? = null, to: String? = null): Snapshot {
    val info = section(section)
    val next = if (status in 200..299) SectionSync(at, at, status, from, to) else info.copy(attempted = at, status = status)
    return copy(syncSections = syncSections + (section.key to next))
}
fun Snapshot.appendEvents(incoming: List<AcademicEvent>, at: Long, retention: Int) = copy(events =
    (incoming + events).filter { it.pinned || it.detected >= at - retention.coerceIn(1, 365) * 86_400_000L }
        .distinctBy { it.id }.sortedWith(compareByDescending<AcademicEvent> { it.detected }.thenByDescending { it.id }))
fun mergeGrades(previous: List<Grade>, incoming: List<Grade>) = (incoming + previous).distinctBy(Grade::id).sortedByDescending(Grade::date)
val defaultGradeColors = mapOf("5" to "4CAF70", "4" to "9ACC78", "3" to "F6AE52", "2" to "F06464", "1" to "B55375", "other" to "8197AC")
fun gradeColorHex(value: String, custom: Map<String, String> = emptyMap()): String {
    val key = if (value in defaultGradeColors) value else "other"
    return custom[key]?.takeIf { it.matches(Regex("[0-9a-fA-F]{6}")) } ?: defaultGradeColors.getValue(key)
}

fun journalCSV(rows: List<JournalRow>): String {
    fun quote(text: String): String {
        val cleaned = if (text.firstOrNull() in listOf('=', '+', '-', '@', '\t', '\r')) "'$text" else text
        return "\"" + cleaned.replace("\"", "\"\"") + "\""
    }
    val table = listOf(listOf("Предмет", "Оценки", "Средний (расчётный)", "Итог")) + rows.map {
        listOf(it.subject, it.marks.joinToString(" ") { grade -> grade.value },
            average(it.marks)?.let { score -> "%.2f".format(java.util.Locale.ROOT, score) }.orEmpty(),
            it.finalMarks.joinToString(" ") { grade -> grade.value })
    }
    return "\uFEFF" + table.joinToString("\r\n", postfix = "\r\n") { row -> row.joinToString(";", transform = ::quote) }
}
