package com.eekrob.eekrdnevnik

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.time.LocalDate

@Composable
fun ScheduleOptionsDialog(state: AppState, day: LocalDate, close: () -> Unit) {
    val store = LocalContext.current.dnevnik
    val scope = rememberCoroutineScope()
    val options = state.data.scheduleAppearance
    val subjects = state.data.lessons.map(Lesson::name).distinct().sorted()
    var subject by remember { mutableStateOf(subjects.firstOrNull().orEmpty()) }
    var message by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    val local = state.data.lessons.flatMap { it.teacher.split(", ") }.filter(String::isNotBlank)
    val teachers = (local + state.data.directory).distinct().sorted()
    fun change(edit: (ScheduleAppearance) -> ScheduleAppearance) {
        scope.launch { store.editData { it.copy(scheduleAppearance = edit(it.scheduleAppearance)) } }
    }
    EekrAlertDialog(onDismissRequest = close, title = { Text("eekr Schedule") }, text = {
        LazyColumn(Modifier.heightIn(max = 510.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            item {
                EekrCard {
                    Text("Чётность недель", style = MaterialTheme.typography.titleMedium)
                    Caption(options.anchor.takeIf(String::isNotBlank)?.let { "Точка отсчёта · $it" } ?: "Выбери чётность недели, в которую попадает $day")
                    EekrButton("Неделя $day чётная") { change { it.copy(anchor = day.toString(), odd = false) } }
                    EekrButton("Неделя $day нечётная") { change { it.copy(anchor = day.toString(), odd = true) } }
                    if (options.anchor.isNotEmpty()) EekrButton("Сбросить чётность") { change { it.copy(anchor = "") } }
                }
            }
            item {
                EekrCard {
                    Text("Цвета предметов", style = MaterialTheme.typography.titleMedium)
                    if (subjects.isEmpty()) Caption("В расписании пока нет предметов")
                    else {
                        EekrMenu(subject, subjects, { it }) { subject = it }
                        val colors = linkedMapOf("Цвет темы" to "", "Синий" to "5E9EF7", "Зелёный" to "54B985", "Оранжевый" to "F19656",
                            "Сиреневый" to "B88BEF", "Розовый" to "E879AD", "Красный" to "E9716D")
                        EekrMenu(colors.entries.find { it.value == options.colors[subject].orEmpty() }?.key ?: "Цвет темы", colors.keys.toList(), { it }) { tone ->
                            change { current ->
                                val value = colors.getValue(tone)
                                current.copy(colors = if (value.isBlank()) current.colors - subject else current.colors + (subject to value))
                            }
                        }
                    }
                }
            }
            item {
                Text("Преподаватели", style = MaterialTheme.typography.titleMedium)
                if (state.account != null) EekrButton("Обновить справочник", enabled = !busy) {
                    scope.launch {
                        busy = true
                        try { store.loadDirectory(); message = "" }
                        catch (e: CancellationException) { throw e }
                        catch (e: Exception) { message = (e as? ApiFailure)?.message ?: "Не удалось обновить справочник" }
                        finally { busy = false }
                    }
                }
                if (message.isNotBlank()) Caption(message, Eekr.current.warning)
                if (teachers.isEmpty()) Caption("Нет сохранённых имён преподавателей")
            }
            items(teachers, key = { it }) { teacher ->
                EekrCard {
                    Text(teacher)
                    val courses = state.data.lessons.filter { teacher in it.teacher.split(", ") }.map(Lesson::name).distinct().sorted()
                    if (courses.isNotEmpty()) Caption(courses.joinToString())
                }
            }
        }
    }, confirmButton = { TextButton(close) { Text("Готово") } })
}
