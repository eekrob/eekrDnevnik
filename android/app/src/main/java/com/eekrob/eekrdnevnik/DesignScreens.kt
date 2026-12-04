package com.eekrob.eekrdnevnik

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import java.time.LocalDate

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
    AlertDialog(onDismissRequest = close, title = { Text("Поиск") }, text = {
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
    AlertDialog(onDismissRequest = close, title = { Text("Что нового") }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            EekrCard {
                Text("eekr Design", style = MaterialTheme.typography.titleMedium)
                Text("Новая нижняя навигация Material 3, глобальный поиск, собственный акцентный цвет и улучшенные элементы управления.")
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
    val today = LocalDate.now(state.prefs.zoneId()).toString()
    val lessons = state.data.lessons.filter { it.date == today }
    AlertDialog(onDismissRequest = close, title = { Text("Предпросмотр виджета") }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            EekrMenu(size, listOf("Маленький", "Средний", "Большой"), { it }) { size = it }
            EekrCard(glass = true) {
                Caption("eekrDnevnik · Сегодня", Eekr.current.accent)
                if (lessons.isEmpty()) Text("Нет сохранённых занятий на сегодня")
                else lessons.take(when (size) { "Маленький" -> 1; "Средний" -> 3; else -> 6 }).forEach { lesson ->
                    Text("№" + lesson.number + " · " + lesson.name)
                    if (size != "Маленький") Caption(lesson.details)
                }
                if (size == "Большой") Caption("Всего занятий: " + lessons.size)
            }
            Caption("Предпросмотр использует локальные данные и текущую палитру. Размещение на домашнем экране выполняется системой.")
        }
    }, confirmButton = { TextButton(close) { Text("Готово") } })
}
