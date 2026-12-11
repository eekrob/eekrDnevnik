package com.eekrob.eekrdnevnik

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp

@Composable fun GlobalSearchDialog(state: AppState, navigate: (String) -> Unit, close: () -> Unit) {
    val context = LocalContext.current
    var query by remember { mutableStateOf("") }
    var message by remember { mutableStateOf("") }
    val term = query.trim()
    val owner = state.account?.id ?: if (state.manual) "manual" else "demo"
    val library = remember(owner) { StudyFiles.list(context, owner) }
    fun matches(vararg values: String) = term.isNotBlank() && values.any { it.contains(term, true) }
    val lessons = state.data.lessons.filter { matches(it.name, it.teacher, it.room, it.date) }
    val tasks = state.data.tasks.filter { matches(it.subject, it.text, it.date) }
    val marks = state.data.grades.filter { matches(it.subject, it.value, it.date) }
    val files = library.filter { matches(it.name) }
    EekrAlertDialog(onDismissRequest = close, title = { Text("Поиск") }, text = {
        LazyColumn(Modifier.heightIn(max = 500.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            item {
                EekrField(query, { query = it }, "Предмет, задание, оценка или файл")
                if (term.isBlank()) Caption("Поиск по локальным учебным данным.")
                else if (lessons.isEmpty() && tasks.isEmpty() && marks.isEmpty() && files.isEmpty()) Caption("Ничего не найдено")
                if (message.isNotBlank()) Caption(message, Eekr.current.error)
            }
            if (lessons.isNotEmpty()) {
                item { Caption("Расписание · " + lessons.size, Eekr.current.accent) }
                items(lessons.take(30)) { lesson -> EekrCard { Text(lesson.name); Caption(lesson.date + " · " + lesson.details) } }
                item { EekrButton("Открыть расписание") { navigate("schedule") } }
            }
            if (tasks.isNotEmpty()) {
                item { Caption("Задания · " + tasks.size, Eekr.current.accent) }
                items(tasks.take(30)) { task -> EekrCard { Text(task.subject); Text(task.text); Caption(task.date) } }
                item { EekrButton("Открыть задания") { navigate("homework") } }
            }
            if (marks.isNotEmpty()) {
                item { Caption("Оценки · " + marks.size, Eekr.current.accent) }
                items(marks.take(30)) { mark -> EekrCard { Text(mark.subject + " · " + mark.value); Caption(mark.date) } }
                item { EekrButton("Открыть оценки") { navigate("grades") } }
            }
            if (files.isNotEmpty()) {
                item { Caption("Файлы · " + files.size, Eekr.current.accent) }
                items(files.take(30)) { file -> EekrButton(file.name) { if (!StudyFiles.open(context, file)) message = "Не удалось открыть файл" } }
            }
        }
    }, confirmButton = { TextButton(close) { Text("Закрыть") } })
}

@Composable fun WhatsNewDialog(close: () -> Unit) {
    EekrAlertDialog(onDismissRequest = close, title = { Text("Что нового") }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            EekrCard {
                Text("eekr Design", style = MaterialTheme.typography.titleMedium)
                Text("12 новых тем, смена значка, нижняя навигация Material 3 Expressive, глобальный поиск, собственный акцентный цвет и улучшенные элементы управления.")
            }
            EekrCard {
                Text("eekr Files", style = MaterialTheme.typography.titleMedium)
                Text("Загрузка доступных вложений, импорт и локальная библиотека документов.")
            }
        }
    }, confirmButton = { TextButton(close) { Text("Готово") } })
}

@Composable fun WidgetPreviewDialog(state: AppState, close: () -> Unit) {
    var size by remember { mutableStateOf("Средний") }
    var mode by remember { mutableStateOf("today") }
    var accent by remember { mutableStateOf("") }
    var opacity by remember { mutableFloatStateOf(1f) }
    val now = java.time.Instant.now()
    val today = now.atZone(state.zoneId()).toLocalDate()
    val rows = widgetRows(mode, state, today, now)
    val gradeSummary = if (mode == "scheduleGrades") state.data.grades.take(5).joinToString("  ") { it.value } else ""
    val height = when (size) { "Маленький" -> 72; "Средний" -> 185; else -> 285 }
    val tiny = size == "Маленький"
    val header = if (tiny && gradeSummary.isNotBlank()) 0 else if (tiny) 17 else 25
    val space = height - (if (tiny) 10 else 16) - (if (gradeSummary.isBlank()) 0 else 21)
    val plan = widgetListPlan(space, rows.size, header, if (tiny) 18 else 24, tiny)
    val capacity = plan.capacity
    EekrAlertDialog(onDismissRequest = close, title = { Text("Предпросмотр виджета") }, text = {
        LazyColumn(Modifier.heightIn(max = 500.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            item { EekrMenu(size, listOf("Маленький", "Средний", "Большой"), { it }) { size = it } }
            item { EekrMenu(widgetNames.getValue(mode), widgetNames.keys.toList(), { widgetNames.getValue(it) }) { mode = it } }
            val tones = widgetTones
            item { EekrMenu(tones.getValue(accent), tones.keys.toList(), { tones.getValue(it) }) { accent = it } }
            item { Caption("Непрозрачность"); EekrSlider(opacity, { opacity = it }, valueRange = .45f..1f) }
            item {
                EekrTheme(state.prefs.copy(accent = accent.ifEmpty { state.prefs.accent }, opacity = opacity)) {
                    EekrCard(glass = true) {
                        Caption("eekrDnevnik · ${widgetNames.getValue(mode)}", Eekr.current.accent)
                        if (rows.isEmpty()) Text(if (mode == "today") "Нет сохранённых занятий на сегодня" else "Нет сохранённых данных")
                        rows.take(capacity).forEach {
                            Text(it.label, maxLines = 2)
                            if (plan.detailed && it.detail.isNotBlank()) Caption(it.detail)
                        }
                        if (size == "Большой" && mode in listOf("today", "tomorrow", "week")) Caption("Всего занятий: ${rows.size}")
                        if (rows.size > capacity) Caption("Страниц: ${pageCount(rows.size, capacity)}")
                        if (gradeSummary.isNotBlank()) Caption("Оценки · $gradeSummary", Eekr.current.accent)
                    }
                }
            }
            item { Caption("Размещение на домашнем экране выполняется системой.") }
        }
    }, confirmButton = { TextButton(close) { Text("Готово") } })
}

@Composable
fun AlternateAppIconMenu() {
    val context = LocalContext.current
    val manager = context.packageManager
    val launcherPackage = MainActivity::class.java.name.substringBeforeLast('.')
    val standard = android.content.ComponentName(context, "$launcherPackage.LauncherDefault")
    val midnight = android.content.ComponentName(context, "$launcherPackage.LauncherMidnight")
    val choices = linkedMapOf("Фирменный значок" to standard, "Midnight" to midnight)
    var selected by remember {
        mutableStateOf(if (manager.getComponentEnabledSetting(midnight) == android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_ENABLED) "Midnight" else "Фирменный значок")
    }
    var failed by remember { mutableStateOf(false) }
    EekrMenu(selected, choices.keys.toList(), { it }) { name ->
        if (name != selected) {
            val next = choices.getValue(name)
            val previous = choices.getValue(selected)
            val flag = android.content.pm.PackageManager.DONT_KILL_APP
            failed = runCatching {
                val enabled = android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                val disabled = android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DISABLED
                if (android.os.Build.VERSION.SDK_INT >= 33) {
                    manager.setComponentEnabledSettings(listOf(
                        android.content.pm.PackageManager.ComponentEnabledSetting(next, enabled, flag),
                        android.content.pm.PackageManager.ComponentEnabledSetting(previous, disabled, flag)
                    ))
                } else {
                    manager.setComponentEnabledSetting(next, enabled, flag)
                    manager.setComponentEnabledSetting(previous, disabled, flag)
                }
                selected = name
            }.isFailure
        }
    }
    if (failed) Caption("Не удалось сменить значок.", Eekr.current.error)
}
