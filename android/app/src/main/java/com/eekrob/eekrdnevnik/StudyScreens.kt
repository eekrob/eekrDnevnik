package com.eekrob.eekrdnevnik

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import java.time.LocalDate

@Composable fun GradesScreen(state: AppState) {
    val today = LocalDate.now(state.zoneId())
    var subject by remember { mutableStateOf("Все предметы") }
    var span by remember { mutableIntStateOf(30) }
    var target by remember { mutableStateOf("4.5") }
    var forecastGrade by remember { mutableIntStateOf(5) }
    var forecastWeight by remember { mutableStateOf("1") }
    var showAnalytics by remember { mutableStateOf(false) }
    var showJournal by remember { mutableStateOf(false) }
    val all = state.data.grades
    val available = listOf("Все предметы") + all.map(Grade::subject).distinct().sorted()
    val rows = all.filter {
        (subject == "Все предметы" || it.subject == subject) &&
            runCatching { LocalDate.parse(it.date.take(10)) >= today.minusDays(span.toLong() - 1) }.getOrDefault(span == 30)
    }
    Pages {
        item {
            Text("Оценки", style = MaterialTheme.typography.titleLarge)
            EekrButton("Журнал за весь период", primary = true) { showJournal = true }
            EekrButton("eekr Analytics · Учебные периоды") { showAnalytics = true }
            EekrMenu(subject, available, { it }) { subject = it }
            EekrMenu("$span дней", listOf(7, 14, 30), { "$it дней" }) { span = it }
        }
        if (rows.isEmpty()) item { EekrEmpty("Оценок за период нет", "Проверь выбранный предмет и доступ к разделу.") }
        else item {
            EekrCard(glass = true) {
                Caption("Средний балл · расчёт по кэшу")
                Text(average(rows)?.let(::formatAverage) ?: "—", color = Eekr.current.accent,
                    fontFamily = EekrBrand.current, fontSize = 32.sp)
                (5 downTo 1).forEach { grade ->
                    val count = rows.count { it.value == grade.toString() }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Caption("$grade × $count")
                        EekrProgress(count.toFloat() / rows.size, Modifier.weight(1f))
                    }
                }
            }
        }
        rows.groupBy(Grade::subject).toSortedMap().forEach { (name, marks) ->
            item {
                EekrCard {
                    Text(name, style = MaterialTheme.typography.titleMedium)
                    average(marks)?.let { Caption("Средний балл · ${formatAverage(it)}") }
                    marks.forEach { mark -> Text("${mark.value} · ${mark.date.take(10)}${mark.weight?.let { " · вес $it" }.orEmpty()}") }
                }
            }
        }
        if (rows.isNotEmpty()) item {
            EekrCard {
                Text("Калькулятор оценок", style = MaterialTheme.typography.titleMedium)
                EekrField(target, { target = it }, "Желаемый средний балл")
                average(rows)?.let { Caption("Оценка при округлении текущего среднего: ${kotlin.math.floor(it + 0.5).toInt()}") }
                EekrMenu(forecastGrade.toString(), (1..5).toList(), { "Оценка $it" }) { forecastGrade = it }
                EekrField(forecastWeight, { forecastWeight = it }, "Вес будущей оценки")
                val weight = forecastWeight.replace(',', '.').toDoubleOrNull()?.takeIf { it in 0.01..100.0 }
                val needed = target.replace(',', '.').toDoubleOrNull()
                val result = needed?.takeIf { it in 1.0..5.0 && weight != null }?.let { goal ->
                    (0..100).firstOrNull { count ->
                        val future = List(count) { index -> Grade("forecast-$index", subject, forecastGrade.toString(), "", weight) }
                        (average(rows + future) ?: 0.0) >= goal
                    }
                }
                Caption(result?.let { "Для целевого среднего нужно оценок: $it" } ?: "Проверь средний балл, вес и выбранную оценку")
            }
        }
    }
    if (showAnalytics) AnalyticsDialog(state) { showAnalytics = false }
    if (showJournal) JournalDialog(state) { showJournal = false }
}

@Composable fun HomeworkScreen(state: AppState) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val store = context.dnevnik
    var query by remember { mutableStateOf("") }
    var filter by remember { mutableStateOf("Все") }
    var grouping by remember { mutableStateOf("По сроку") }
    var add by remember { mutableStateOf(false) }
    var showFiles by remember { mutableStateOf(false) }
    var showStudy by remember { mutableStateOf(false) }
    val owner = state.account?.id ?: if (state.manual) "manual" else "demo"
    var name by remember { mutableStateOf("") }
    var text by remember { mutableStateOf("") }
    var date by remember { mutableStateOf(LocalDate.now(state.zoneId()).toString()) }
    var important by remember { mutableStateOf(false) }
    val list = state.data.tasks.filter {
        (query.isBlank() || it.subject.contains(query, true) || it.text.contains(query, true)) &&
            (filter == "Все" || (it.id in state.data.done) == (filter == "Выполненные"))
    }
    val groups = if (grouping == "По предмету") list.groupBy(Homework::subject).toSortedMap()
                 else list.groupBy { it.date.ifBlank { "Без срока" } }
    Pages {
        item {
            Text("Задания", style = MaterialTheme.typography.titleLarge)
            Caption("Выполнено ${state.data.tasks.count { it.id in state.data.done }} из ${state.data.tasks.size} · отметки хранятся на устройстве")
            EekrField(query, { query = it }, "Поиск")
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                EekrMenu(filter, listOf("Все", "В работе", "Выполненные"), { it }) { filter = it }
                EekrMenu(grouping, listOf("По сроку", "По предмету"), { it }) { grouping = it }
            }
            EekrButton("Добавить своё задание", primary = true) { add = true }
            EekrButton("eekr Study · План и материалы для учёбы") { showStudy = true }
            EekrButton("eekr Files · Учебные материалы") { showFiles = true }
        }
        if (groups.isEmpty()) item { EekrEmpty("Заданий нет") }
        groups.forEach { (group, rows) ->
            item { Caption(group, Eekr.current.accent) }
            items(rows, key = { it.id }) { row ->
                EekrCard {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(row.id in state.data.done, { completed -> scope.launch {
                            store.editData { data -> data.copy(done = if (completed) data.done + row.id else data.done - row.id) }
                        } })
                        Text(row.subject, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
                    }
                    Text(row.text)
                    if (row.priority > 0) Caption("Приоритет", Eekr.current.warning)
                    Caption(row.date.ifBlank { "Без срока" } + if (row.id.startsWith("local-")) " · Личное" else "")
                    row.attachments.forEach { file ->
                        key(owner, file.url) {
                            StudyAttachmentRow(file, owner, store.downloads, subject = row.subject) { store.reloadAttachment(row.id, file, owner) }
                        }
                    }
                    if (row.hasUnresolvedFiles && row.attachments.none { !it.downloadAvailable }) {
                        Caption("Дневник.ру пока не предоставил ссылку на вложение", Eekr.current.warning)
                        EekrButton("Обновить вложения", enabled = !state.busy) { scope.launch { store.refresh(force = true) } }
                    }
                    if (row.id.startsWith("local-")) TextButton({ scope.launch {
                        store.editData { data -> data.copy(localTasks = data.localTasks.filterNot { it.id == row.id }, done = data.done - row.id) }
                    } }) { Text("Удалить") }
                }
            }
        }
    }
    if (showStudy) StudyWorkspaceDialog(state) { showStudy = false }
    if (showFiles) StudyFilesDialog(owner, store.downloads) { showFiles = false }
    if (add) EekrAlertDialog(onDismissRequest = { add = false }, title = { Text("Новое задание") }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            EekrField(name, { name = it }, "Предмет или название")
            EekrField(text, { text = it }, "Подробности", multiline = true)
            EekrField(date, { date = it }, "Срок (ГГГГ-ММ-ДД)")
            EekrToggle("Высокий приоритет", important) { important = it }
        }
    }, confirmButton = { TextButton({
        val task = Homework(manualId(), name.trim(), text.trim(), date, priority = if (important) 1 else 0)
        scope.launch { store.editData { it.copy(localTasks = it.localTasks + task) } }
        add = false; name = ""; text = ""; important = false
    }, enabled = name.isNotBlank() && runCatching { LocalDate.parse(date) }.isSuccess) { Text("Сохранить") } },
        dismissButton = { TextButton({ add = false }) { Text("Закрыть") } })
}
