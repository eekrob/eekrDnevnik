package com.eekrob.eekrdnevnik

import android.Manifest
import android.app.DatePickerDialog
import android.app.TimePickerDialog
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter

@Composable
fun StudyWorkspaceDialog(state: AppState, close: () -> Unit) {
    val context = LocalContext.current
    val store = context.dnevnik
    val scope = rememberCoroutineScope()
    val data = state.data.study
    val zone = state.zoneId()
    val tasks = state.data.tasks
    val today = LocalDate.now(zone).toString()
    val sections = listOf("План", "Блокнот", "Чек-листы", "Таймер", "Напоминания", "Цели", "Карточки")
    var section by remember { mutableStateOf(sections.first()) }
    var title by remember { mutableStateOf("") }
    var detail by remember { mutableStateOf("") }
    var editing by remember { mutableStateOf<StudyEntryItem?>(null) }
    var taskId by remember { mutableStateOf("") }
    var minutes by remember { mutableIntStateOf(25) }
    var amount by remember { mutableStateOf("5") }
    var deadline by remember(zone) { mutableStateOf(LocalDateTime.now(zone).plusHours(1)) }
    var card by remember { mutableIntStateOf(0) }
    var revealed by remember { mutableStateOf(false) }
    var remaining by remember { mutableLongStateOf(0L) }
    var permissionDenied by remember { mutableStateOf(false) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { allowed ->
        permissionDenied = !allowed
        if (allowed) scope.launch { store.updatePrefs { it.copy(notifications = true) } }
    }
    fun reset() { title = ""; detail = ""; editing = null }
    fun mutate(operation: (StudyWorkspace) -> StudyWorkspace) {
        scope.launch { store.editData { it.copy(study = operation(it.study)) } }
    }
    fun updateCollection(item: StudyEntryItem, delete: Boolean = false) {
        val notebook = section == "Блокнот"
        mutate { workspace ->
            val list = if (notebook) workspace.notebook else workspace.flashcards
            val next = when {
                delete -> list.filterNot { it.id == item.id }
                list.any { it.id == item.id } -> list.map { if (it.id == item.id) item else it }
                else -> list + item
            }
            if (notebook) workspace.copy(notebook = next) else workspace.copy(flashcards = next)
        }
    }
    LaunchedEffect(data.timerEnd) {
        val end = data.timerEnd ?: return@LaunchedEffect
        do {
            remaining = ((end - System.currentTimeMillis() + 999) / 1000).coerceAtLeast(0)
            if (remaining > 0) delay(1000)
        } while (remaining > 0)
        if (data.timerStarted != null) mutate { current ->
            if (current.timerEnd != end || current.timerStarted == null) current
            else current.copy(timerStarted = null, completedStudySeconds = current.completedStudySeconds +
                if (current.timerIsBreak) 0L else ((end - current.timerStarted) / 1000L).coerceAtLeast(0))
        }
    }
    EekrAlertDialog(onDismissRequest = close, title = { Text("eekr Study") }, text = {
        LazyColumn(Modifier.heightIn(max = 540.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            item { EekrMenu(section, sections, { it }) { section = it; reset() } }
            when (section) {
                "Блокнот", "Карточки" -> {
                    val notebook = section == "Блокнот"
                    val entries = if (notebook) data.notebook else data.flashcards
                    if (!notebook) item {
                        val due = entries.filter { (it.deadline ?: 0) <= System.currentTimeMillis() }
                        Caption("К повторению: ${due.size} из ${entries.size}")
                        if (due.isNotEmpty()) {
                            val shown = due[card.coerceIn(0, due.lastIndex)]
                            EekrCard {
                                Text(shown.title, style = MaterialTheme.typography.titleMedium)
                                if (revealed) {
                                    Text(shown.detail)
                                    fun review(correct: Boolean) {
                                        val intervals = listOf(1,3,7,14,30)
                                        val stage = shown.count.coerceIn(0,4)
                                        val next = System.currentTimeMillis() + if (correct) intervals[stage] * 86_400_000L else 600_000L
                                        updateCollection(shown.copy(count = if (correct) (stage + 1).coerceAtMost(5) else 0, deadline = next))
                                        revealed = false
                                        card = 0
                                    }
                                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                        EekrButton("Повторить позже") { review(false) }
                                        EekrButton("Помню", primary = true) { review(true) }
                                    }
                                } else EekrButton("Показать ответ", primary = true) { revealed = true }
                            }
                        } else if (entries.isNotEmpty()) Caption("Все карточки на сегодня повторены")
                    }
                    item {
                        EekrField(title, { title = it }, if (notebook) "Новая заметка" else "Вопрос")
                        EekrField(detail, { detail = it }, if (notebook) "Текст заметки" else "Ответ", multiline = true)
                        EekrButton(if (editing == null) "Добавить" else "Сохранить", primary = true,
                            enabled = title.isNotBlank() && (notebook || detail.isNotBlank())) {
                            val item = editing?.copy(title = title.trim(), detail = detail.trim()) ?: StudyEntryItem(title.trim(), detail.trim())
                            updateCollection(item)
                            reset()
                        }
                        if (editing != null) EekrButton("Отменить редактирование") { reset() }
                    }
                    items(entries, key = StudyEntryItem::id) { entry ->
                        EekrCard {
                            Text(entry.title, style = MaterialTheme.typography.titleMedium)
                            if (notebook && entry.detail.isNotBlank()) Text(renderStudyMarkdown(entry.detail))
                            if (!notebook) entry.deadline?.let { Caption("Повторение · " + Instant.ofEpochMilli(it).atZone(zone).format(DateTimeFormatter.ofPattern("dd.MM · HH:mm"))) }
                            EekrButton("Изменить") { editing = entry; title = entry.title; detail = entry.detail }
                            TextButton({ updateCollection(entry, delete = true); reset(); revealed = false }) { Text("Удалить") }
                        }
                    }
                }
                "Чек-листы" -> {
                    val active = tasks.find { it.id == taskId } ?: tasks.firstOrNull()
                    if (active == null) item { EekrEmpty("Сначала добавь задание") }
                    else {
                        item {
                            EekrMenu(active.subject, tasks, { "${it.subject} · ${it.date}" }) { taskId = it.id; reset() }
                            EekrField(title, { title = it }, "Шаг задания")
                            EekrButton("Добавить шаг", enabled = title.isNotBlank()) {
                                val step = StudyEntryItem(title.trim())
                                mutate { workspace ->
                                    workspace.copy(checklists = workspace.checklists + (active.id to (workspace.checklists[active.id].orEmpty() + step)))
                                }
                                reset()
                            }
                        }
                        items(data.checklists[active.id].orEmpty(), key = StudyEntryItem::id) { step ->
                            EekrCard {
                                EekrToggle(step.title, step.done) { checked ->
                                    mutate { workspace ->
                                        val next = workspace.checklists[active.id].orEmpty().map { if (it.id == step.id) it.copy(done = checked) else it }
                                        workspace.copy(checklists = workspace.checklists + (active.id to next))
                                    }
                                }
                                TextButton({
                                    mutate { workspace ->
                                        workspace.copy(checklists = workspace.checklists + (active.id to workspace.checklists[active.id].orEmpty().filterNot { it.id == step.id }))
                                    }
                                }) { Text("Удалить шаг") }
                            }
                        }
                    }
                }
                "Таймер" -> item {
                    EekrCard {
                        EekrMenu("$minutes мин", listOf(5, 10, 15, 25, 30, 45, 60), { "$it мин" }) { minutes = it }
                        if (data.timerEnd != null) Text(if (remaining > 0) countdown(remaining) else "Время вышло",
                            style = MaterialTheme.typography.titleLarge)
                        EekrButton("Запустить таймер", primary = true) {
                            val end = System.currentTimeMillis() + minutes * 60_000L
                            mutate { it.copy(timerEnd = end, timerStarted = System.currentTimeMillis(), timerIsBreak = false) }
                        }
                        if (data.timerEnd != null && remaining > 0 && !state.prefs.biometric) {
                            EekrButton("Показать таймер в уведомлении") { Notifications.startLive(context, state, homework = true) }
                        }
                        Caption("Завершённые учебные таймеры · ${data.completedStudySeconds / 60} мин")
                        EekrButton("Pomodoro · 25 мин") { val start = System.currentTimeMillis(); mutate { it.copy(timerStarted = start, timerEnd = start + 25 * 60_000, timerIsBreak = false) } }
                        EekrButton("Перерыв · 5 мин") { val start = System.currentTimeMillis(); mutate { it.copy(timerStarted = start, timerEnd = start + 5 * 60_000, timerIsBreak = true) } }
                        if (data.timerEnd != null) EekrButton("Сбросить таймер") { mutate { it.copy(timerEnd = null, timerStarted = null) } }
                        if (!state.prefs.notifications) Caption("Звуковой сигнал доступен при включённых учебных уведомлениях")
                    }
                }
                "Напоминания" -> {
                    item {
                        EekrField(title, { title = it }, "О чём напомнить")
                        EekrButton(deadline.format(DateTimeFormatter.ofPattern("dd.MM.yyyy HH:mm"))) {
                            DatePickerDialog(context, { _, year, month, day ->
                                TimePickerDialog(context, { _, hour, minute ->
                                    deadline = LocalDateTime.of(year, month + 1, day, hour, minute)
                                }, deadline.hour, deadline.minute, true).show()
                            }, deadline.year, deadline.monthValue - 1, deadline.dayOfMonth).show()
                        }
                        val at = deadline.atZone(zone).toInstant().toEpochMilli()
                        EekrButton("Добавить напоминание", enabled = title.isNotBlank() && at > System.currentTimeMillis(), primary = true) {
                            val reminder = StudyEntryItem(title.trim(), deadline = at)
                            mutate { it.copy(reminders = it.reminders + reminder) }
                            reset()
                        }
                        if (!state.prefs.notifications || !Notifications.canPost(context)) EekrButton("Включить уведомления") {
                            if (Build.VERSION.SDK_INT >= 33 && !Notifications.canPost(context)) permission.launch(Manifest.permission.POST_NOTIFICATIONS)
                            else scope.launch { store.updatePrefs { it.copy(notifications = true) } }
                        }
                        if (permissionDenied) Caption("Разреши уведомления в настройках Android", Eekr.current.warning)
                    }
                    items(data.reminders.sortedBy { it.deadline }, key = StudyEntryItem::id) { entry ->
                        EekrCard {
                            Text(entry.title)
                            entry.deadline?.let { Caption(Instant.ofEpochMilli(it).atZone(zone).format(DateTimeFormatter.ofPattern("dd.MM.yyyy HH:mm"))) }
                            TextButton({ mutate { it.copy(reminders = it.reminders.filterNot { item -> item.id == entry.id }) } }) { Text("Удалить") }
                        }
                    }
                }
                "Цели" -> {
                    item {
                        EekrField(title, { title = it }, "Цель")
                        EekrField(amount, { amount = it }, "Сколько шагов")
                        val count = amount.toIntOrNull()?.takeIf { it in 1..999 }
                        EekrButton("Добавить цель", primary = true, enabled = title.isNotBlank() && count != null) {
                            val item = StudyEntryItem(title.trim(), target = count ?: return@EekrButton)
                            mutate { it.copy(goals = it.goals + item) }
                            reset()
                        }
                    }
                    items(data.goals, key = StudyEntryItem::id) { goal ->
                        EekrCard {
                            Text(goal.title)
                            EekrProgress(goal.count.toFloat() / goal.target.coerceAtLeast(1))
                            Caption("${goal.count} из ${goal.target}")
                            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                listOf(-1, 1).forEach { delta ->
                                    EekrButton(if (delta > 0) "+1" else "−1", enabled = goal.count + delta in 0..goal.target) {
                                        mutate { workspace ->
                                            workspace.copy(goals = workspace.goals.map {
                                                if (it.id == goal.id) it.copy(count = (it.count + delta).coerceIn(0, it.target)) else it
                                            })
                                        }
                                    }
                                }
                            }
                            TextButton({ mutate { it.copy(goals = it.goals.filterNot { item -> item.id == goal.id }) } }) { Text("Удалить") }
                        }
                    }
                }
                else -> {
                    val pending = tasks.filter { it.id !in state.data.done }
                        .sortedWith(compareBy<Homework>({ it.date.isBlank() }, Homework::date))
                    if (pending.isEmpty()) item { EekrEmpty("Нет незавершённых заданий") }
                    items(pending, key = Homework::id) { task ->
                        EekrCard {
                            Text(task.subject, style = MaterialTheme.typography.titleMedium)
                            Text(task.text)
                            val late = task.date.isNotBlank() && task.date < today
                            Caption(task.date.ifBlank { "Без срока" } + if (late) " · Просрочено" else "",
                                if (late) Eekr.current.warning else Eekr.current.muted)
                            EekrButton("Отметить выполненным") { scope.launch { store.editData { it.copy(done = it.done + task.id) } } }
                        }
                    }
                }
            }
        }
    }, confirmButton = { TextButton(close) { Text("Готово") } })
}


private fun renderStudyMarkdown(value: String): androidx.compose.ui.text.AnnotatedString =
    androidx.compose.ui.text.buildAnnotatedString {
        value.lines().forEachIndexed { i, line ->
            if (i > 0) append("\n")
            val heading = line.takeWhile { it == '#' }.length
            if (heading in 1..3 && line.drop(heading).startsWith(" ")) {
                pushStyle(androidx.compose.ui.text.SpanStyle(fontWeight = androidx.compose.ui.text.font.FontWeight.Bold, fontSize = (21 - heading).sp))
                append(line.drop(heading).trimStart())
                pop()
            } else {
                val cleaned = if (line.startsWith("- ")) "• " + line.drop(2) else line
                cleaned.split("**").forEachIndexed { part, text ->
                    if (part % 2 == 1) pushStyle(androidx.compose.ui.text.SpanStyle(fontWeight = androidx.compose.ui.text.font.FontWeight.Bold))
                    append(text)
                    if (part % 2 == 1) pop()
                }
            }
        }
    }
