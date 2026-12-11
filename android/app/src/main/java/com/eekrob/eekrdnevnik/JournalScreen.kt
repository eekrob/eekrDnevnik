package com.eekrob.eekrdnevnik

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.core.content.FileProvider
import android.content.Intent
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.CancellationException
import java.time.LocalDate

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun JournalDialog(state: AppState, close: () -> Unit) {
    val context = LocalContext.current
    val store = context.dnevnik
    val account = state.account?.cacheKey
    val periods = state.data.reportingPeriods
    var selected by remember(account) { mutableStateOf("") }
    var retry by remember(account) { mutableIntStateOf(0) }
    var busy by remember(account) { mutableStateOf(account != null) }
    var message by remember(account) { mutableStateOf("") }
    var mark by remember(account) { mutableStateOf<Grade?>(null) }
    val today = LocalDate.now(state.zoneId()).toString()
    val period = periods.find { it.id == selected }
        ?: periods.lastOrNull { today in it.start..it.end }
        ?: periods.lastOrNull { it.start <= today }
        ?: periods.firstOrNull()
    val report = period?.let { state.data.analytics[it.id] }
    val marks = if (account == null) state.data.grades else report?.marks
    var query by remember { mutableStateOf("") }
    var sorting by remember { mutableStateOf("По алфавиту") }
    var controlsExpanded by remember { mutableStateOf(false) }
    var mode by remember { mutableStateOf(state.prefs.journalMode.takeIf { it in journalModes } ?: "Таблица") }
    val compact = mode == "Компактная таблица"
    val table = mode == "Таблица" || compact
    var markFilter by remember { mutableStateOf("Все") }
    var workFilter by remember { mutableStateOf("Все") }
    var subjectDetails by remember { mutableStateOf<JournalRow?>(null) }
    val attendance = report?.attendanceRecords.orEmpty().groupBy { it.subject ?: "Предмет не указан" }
    val workTypes = marks.orEmpty().mapNotNull(Grade::workType).distinct().sorted()
    fun visibleMarks(row: JournalRow) = row.marks.filter {
        val regular = it.value.matches(Regex("^[0-9]+[+-]?$"))
        (workFilter == "Все" || it.workType == workFilter) && when (markFilter) {
            "Обычные" -> regular
            "Составные" -> "/" in it.value
            "Нечисловые" -> !regular && "/" !in it.value
            "Итоговые", "Посещаемость" -> false
            else -> true
        }
    }
    fun visibleFinal(row: JournalRow) = if (markFilter in listOf("Все", "Итоговые")) row.finalMarks else emptyList()
    val subjects = state.data.lessons.filter { period == null || it.date in period.start..period.end }.map(Lesson::name)
    val official = report?.officialAverages.orEmpty()
    val rows = journalRows(marks.orEmpty(), report?.final.orEmpty(), subjects + report?.subjects.orEmpty() + attendance.keys).filter { it.subject.contains(query, true) }.let { list ->
        when (sorting) {
            "По среднему" -> list.sortedByDescending { official[it.subject] ?: average(it.marks) ?: 0.0 }
            "По количеству" -> list.sortedByDescending { it.marks.size }
            "Сначала низкий средний" -> list.sortedBy { official[it.subject] ?: average(it.marks) ?: 6.0 }
            "По последней активности" -> list.sortedByDescending { it.marks.lastOrNull()?.date.orEmpty() }
            else -> list
        }
    }
    val scroll = rememberScrollState()

    LaunchedEffect(account, retry) {
        if (account != null && periods.isEmpty()) {
            busy = true
            message = ""
            try {
                store.loadPeriods()
                if (store.state.value.data.reportingPeriods.isEmpty()) message = "Дневник.ру не вернул учебные периоды этой группы"
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { message = (e as? ApiFailure)?.message ?: "Не удалось загрузить учебные периоды" }
            finally { busy = false }
        }
    }
    LaunchedEffect(account, period?.id, retry) {
        if (account != null && period != null) {
            busy = report?.marks == null
            message = ""
            try { store.loadJournal(period) }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) { message = (e as? ApiFailure)?.message ?: "Не удалось загрузить оценки" }
            finally { busy = false }
        }
    }

    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        val glass = state.prefs.glassDialogs && LocalGlassLevel.current in listOf(GlassLevel.BLUR, GlassLevel.REFRACTION)
        val shape = MaterialTheme.shapes.extraLarge
        Surface(Modifier.fillMaxWidth(0.96f).fillMaxHeight(0.9f).then(glassSurface(shape, glass)), shape = shape,
            color = if (glass) Color.Transparent else Eekr.current.surface) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text("Журнал оценок", Modifier.weight(1f), style = MaterialTheme.typography.titleMedium, maxLines = 2)
                    TextButton(onClick = close) { Text("Готово") }
                }
                LazyColumn(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    item {
                        if (account == null) Caption(if (state.manual) "Локальные оценки" else "Демонстрационные оценки")
                        else if (period != null) {
                            EekrMenu(period.name, periods.reversed(), ReportingPeriod::name) { selected = it.id }
                            Caption("${period.start} — ${period.end}")
                        }
                        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
                        if (message.isNotBlank()) {
                            Caption(message, Eekr.current.warning)
                            EekrButton("Повторить") { retry++ }
                        }
                        if (marks != null || rows.isNotEmpty()) {
                            EekrButton(if (controlsExpanded) "Скрыть фильтры" else "Фильтры и режим · $mode") { controlsExpanded = !controlsExpanded }
                        }
                        if (controlsExpanded) {
                            EekrField(query, { query = it }, "Поиск предмета")
                            EekrMenu(sorting, listOf("По алфавиту", "По среднему", "Сначала низкий средний", "По количеству", "По последней активности"), { it }) { sorting = it }
                            EekrMenu(mode, journalModes, { it }) { mode = it }
                            EekrMenu("Тип отметки · $markFilter", listOf("Все", "Обычные", "Составные", "Нечисловые", "Итоговые", "Посещаемость"), { it }) { markFilter = it }
                            if (workTypes.isNotEmpty()) EekrMenu("Тип работы · $workFilter", listOf("Все") + workTypes, { it }) { workFilter = it }
                            if (markFilter == "Посещаемость" && report?.attendanceRecords == null) Caption("Посещаемость не получена или не доступна аккаунту")
                            EekrMenu("Экспорт PNG / PDF / CSV", listOf("PNG","PDF","CSV"), { it }) { kind ->
                                runCatching { shareJournal(context, rows, official, kind) }.onFailure { message = "Не удалось подготовить файл. Для большого журнала выбери PDF или CSV." }
                            }
                            EekrButton("Сбросить фильтры") { query = ""; markFilter = "Все"; workFilter = "Все"; sorting = "По алфавиту" }
                        }
                        if (rows.isEmpty() && marks != null) Caption(if (query.isBlank()) "Оценок за этот период пока нет" else "Нет совпадений · измени поиск")
                        if (rows.isNotEmpty()) Caption("✓ официальное среднее · ~ расчётное")
                    }
                    if (rows.isNotEmpty() && table) stickyHeader {
                        Row(Modifier.horizontalScroll(scroll).background(Eekr.current.surface).padding(8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.width(112.dp)) { Caption("Предмет", Eekr.current.accent) }
                            Box(Modifier.width(if (compact) 144.dp else 190.dp)) { Caption("Оценки") }
                            Box(Modifier.width(68.dp)) { Caption("Средний") }; Box(Modifier.width(62.dp)) { Caption("Итог") }
                        }
                    }
                    items(rows, key = JournalRow::subject) { row ->
                        val recordRows = if (markFilter in listOf("Все", "Посещаемость")) attendance[row.subject].orEmpty() else emptyList()
                        if (table) JournalGradeRow(row, state.prefs, compact, scroll, official[row.subject], visibleMarks(row), visibleFinal(row), recordRows, { subjectDetails = row }) { mark = it }
                        else JournalSubjectCard(row, state.prefs, official[row.subject], visibleMarks(row), visibleFinal(row), recordRows, mode == "Расширенная аналитика", { subjectDetails = row }) { mark = it }
                    }
                }
            }
        }
    }
    mark?.let { grade -> GradeDetailsDialog(state, grade) { mark = null } }
    subjectDetails?.let { row -> JournalSubjectDialog(state, row, official[row.subject], attendance[row.subject].orEmpty(), { subjectDetails = null }) { subjectDetails = null; mark = it } }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun JournalGradeRow(row: JournalRow, prefs: Preferences, compact: Boolean,
                            scroll: androidx.compose.foundation.ScrollState, official: Double?, marks: List<Grade>, finals: List<Grade>, attendance: List<AttendanceRecord>, openSubject: () -> Unit, selectMark: (Grade) -> Unit) {
    Row(Modifier.horizontalScroll(scroll).background(Eekr.current.surface, RoundedCornerShape(9.dp)).padding(8.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        TextButton(openSubject, Modifier.width(112.dp), contentPadding = PaddingValues(0.dp)) { Text(row.subject, style = MaterialTheme.typography.titleSmall) }
        FlowRow(Modifier.width(if (compact) 144.dp else 190.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            marks.forEach { grade ->
                TextButton(onClick = { selectMark(grade) },
                    modifier = Modifier.sizeIn(minWidth = 36.dp, minHeight = 40.dp)
                        .semantics { contentDescription = journalGradeDetail(grade) },
                    contentPadding = PaddingValues(horizontal = 4.dp)) {
                    Text(grade.value, color = gradeColor(grade, prefs))
                }
            }
            attendance.forEach { record -> TextButton(openSubject, contentPadding = PaddingValues(2.dp)) { Text(record.status, color = Color(0xFF8197AC), style = MaterialTheme.typography.labelSmall) } }
        }
        Box(Modifier.width(68.dp)) { Caption(official?.let { "✓ " + formatAverage(it) } ?: average(row.marks)?.let { "~ " + formatAverage(it) } ?: "—") }
        Column(Modifier.width(62.dp)) { finals.forEach { grade -> TextButton({ selectMark(grade) }) { Text(grade.value, color = Eekr.current.accent) } } }
    }
}

val journalModes = listOf("Таблица", "Компактная таблица", "Карточки предметов", "Расширенная аналитика")

@OptIn(ExperimentalLayoutApi::class)
@Composable private fun JournalSubjectCard(row: JournalRow, prefs: Preferences, official: Double?, marks: List<Grade>, finals: List<Grade>, attendance: List<AttendanceRecord>, expanded: Boolean, open: () -> Unit, select: (Grade) -> Unit) {
    EekrCard {
        Text(row.subject, style = MaterialTheme.typography.titleMedium)
        Caption(official?.let { "Официальный средний · " + formatAverage(it) } ?: average(row.marks)?.let { "Расчётный средний · " + formatAverage(it) } ?: "Средний недоступен")
        FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            marks.forEach { grade -> TextButton({ select(grade) }) { Text(grade.value, color = gradeColor(grade, prefs)) } }
        }
        if (finals.isNotEmpty()) Caption("Итог · " + finals.joinToString(" · ") { it.value })
        if (attendance.isNotEmpty()) Caption("Посещаемость · " + attendance.joinToString(" · ") { it.status })
        if (expanded) {
            Caption("Оценок за период: " + row.marks.size)
            (1..5).forEach { value -> val count = row.marks.count { it.value == value.toString() }; if (count > 0) Caption("$value · $count") }
        }
        EekrButton("Аналитика предмета", action = open)
    }
}
@Composable private fun JournalSubjectDialog(state: AppState, row: JournalRow, official: Double?, attendance: List<AttendanceRecord>, close: () -> Unit, select: (Grade) -> Unit) {
    var replacing by remember(row.subject) { mutableStateOf<Grade?>(null) }
    var predicted by remember(row.subject) { mutableIntStateOf(5) }
    EekrAlertDialog(onDismissRequest = close, title = { Text(row.subject) }, text = {
        LazyColumn(Modifier.heightIn(max = 440.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            item {
                Caption(official?.let { "Официальный средний · " + formatAverage(it) } ?: average(row.marks)?.let { "Расчётный средний · " + formatAverage(it) } ?: "Средний недоступен")
                Text("Симуляция исправления")
                val possible = row.marks.filter { average(listOf(it)) != null }
                if (possible.isNotEmpty()) EekrMenu(replacing?.let { it.value + " · " + it.date.take(10) } ?: "Выбрать оценку", possible, { it.value + " · " + it.date.take(10) }) { replacing = it }
                EekrMenu("Новое значение · $predicted", (1..5).toList(), Int::toString) { predicted = it }
                replacing?.let { old ->
                    average(row.marks.map { if (it.id == old.id) it.copy(value = predicted.toString()) else it })?.let { Caption("Расчётный средний после исправления · " + formatAverage(it)) }
                }
                Caption("Только симуляция. Данные Дневник.ру не изменяются.")
            }
            items(row.marks, key = { "mark-" + it.id }) { grade -> TextButton({ select(grade) }) { Text(grade.value + " · " + grade.date.take(10)) } }
            items(row.finalMarks, key = { "final-" + it.id }) { grade -> TextButton({ select(grade) }) { Text("Итог · " + grade.value) } }
            items(attendance) { entry -> Caption(entry.date.orEmpty() + " · " + entry.status) }
        }
    }, confirmButton = { TextButton(close) { Text("Готово") } })
}

private fun shareJournal(context: android.content.Context, rows: List<JournalRow>, official: Map<String, Double>, kind: String) {
    val file = if (kind == "CSV") {
        val folder = context.cacheDir.resolve("schedule").apply { mkdirs() }
        folder.resolve("eekr-${java.util.UUID.randomUUID()}.csv").apply { writeText(journalCSV(rows, official)) }
    } else {
        val lines = rows.map { row ->
            row.subject + " · Средний: " + (official[row.subject]?.let { formatAverage(it) + " (официальный)" } ?: average(row.marks)?.let { formatAverage(it) + " (расчётный)" } ?: "—") +
                " · Итог: " + row.finalMarks.joinToString(", ") { it.value } + "\n" + row.marks.joinToString(" ") { it.value }
        }
        ScheduleExport.prepareText(context, "Журнал", lines, kind == "PDF") ?: error("Export failed")
    }
    val uri = FileProvider.getUriForFile(context, context.packageName + ".export", file)
    val mime = when (kind) { "CSV" -> "text/csv"; "PDF" -> "application/pdf"; else -> "image/png" }
    context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType(mime).putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), "Журнал оценок"))
}

private fun journalGradeDetail(grade: Grade): String =
    listOfNotNull(grade.subject, "Оценка ${grade.value}", grade.date.take(10).ifBlank { null },
        grade.weight?.let { "Вес ${formatAverage(it)}" }, "Без учёта в среднем балле".takeUnless { grade.included })
        .joinToString(" · ")
