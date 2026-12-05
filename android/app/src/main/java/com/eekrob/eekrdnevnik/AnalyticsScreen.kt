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
fun AnalyticsDialog(state: AppState, close: () -> Unit) {
    val store = LocalContext.current.dnevnik
    val scope = rememberCoroutineScope()
    val key = state.account?.cacheKey
    val periods = state.data.reportingPeriods
    var selected by remember(key) { mutableStateOf("") }
    var comparing by remember(key) { mutableStateOf("") }
    var busy by remember(key) { mutableStateOf(false) }
    var message by remember(key) { mutableStateOf("") }
    val today = LocalDate.now(state.prefs.zoneId()).toString()
    val period = periods.find { it.id == selected }
        ?: periods.lastOrNull { today in it.start..it.end }
        ?: periods.lastOrNull()
    val report = period?.let { state.data.analytics[it.id] }
    suspend fun load(operation: suspend () -> Unit) {
        if (busy) return
        busy = true
        message = ""
        try { operation() }
        catch (e: CancellationException) { throw e }
        catch (e: Exception) { message = (e as? ApiFailure)?.message ?: "Не удалось получить данные" }
        finally { busy = false }
    }
    LaunchedEffect(key) {
        if (key != null && periods.isEmpty()) load { store.loadPeriods() }
    }
    AlertDialog(onDismissRequest = close, title = { Text("eekr Analytics") }, text = {
        LazyColumn(Modifier.heightIn(max = 540.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            item {
                if (key == null) Caption("Подключи аккаунт Дневник.ру для загрузки учебных периодов")
                else {
                    EekrButton("Обновить учебные периоды", enabled = !busy) { scope.launch { load { store.loadPeriods() } } }
                    if (!busy && periods.isEmpty() && message.isEmpty()) Caption("Дневник.ру не вернул учебные периоды этой группы")
                }
                if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
                if (message.isNotBlank()) Caption(message, Eekr.current.warning)
            }
            if (period != null) {
                item {
                    EekrMenu(period.name, periods.reversed(), ReportingPeriod::name) { selected = it.id; comparing = "" }
                    Caption("${period.start} — ${period.end}")
                    EekrButton("Загрузить отчёт", primary = true, enabled = !busy) { scope.launch { load { store.loadAnalytics(period) } } }
                }
                if (report != null) {
                    item {
                        EekrCard {
                            Text("Оценки и динамика", style = MaterialTheme.typography.titleMedium)
                            val marks = report.marks
                            if (marks == null) Caption("История недоступна")
                            else if (marks.isEmpty()) Caption("Оценок за этот период пока нет")
                            else {
                                average(marks)?.let { Caption("Средний балл · ${formatAverage(it)}") }
                                marks.filter { it.date.length >= 10 }.groupBy { it.date.take(7) }.toSortedMap().forEach { (month, rows) ->
                                    average(rows)?.let { Caption("$month · ${formatAverage(it)}"); EekrProgress((it / 5).toFloat()) }
                                }
                            }
                        }
                    }
                    items(report.marks.orEmpty()) { mark -> Caption("${mark.value} · ${mark.subject} · ${mark.date.take(10)}") }
                    item {
                        EekrCard {
                            Text("Итоговые оценки Дневник.ру", style = MaterialTheme.typography.titleMedium)
                            val grades = report.final
                            if (grades == null) Caption("Итоговые оценки недоступны")
                            else if (grades.isEmpty()) Caption("В отчёте за этот период итоговых оценок нет")
                            else grades.forEach { Text("${it.subject} · ${it.value}") }
                        }
                    }
                    item {
                        EekrCard {
                            Text("Отметки о посещаемости", style = MaterialTheme.typography.titleMedium)
                            val attendance = report.attendance
                            if (attendance == null) Caption("Посещаемость недоступна")
                            else if (attendance.isEmpty()) Caption("Нет отметок для выбранной группы и периода")
                            else attendance.toSortedMap().forEach { (status, count) -> Text("$status · $count") }
                        }
                    }
                    item {
                        EekrCard {
                            Text("Место в группе по предметам", style = MaterialTheme.typography.titleMedium)
                            val ranks = report.ranks
                            if (ranks == null) Caption("Дневник.ру не предоставил данные для рейтинга")
                            else if (ranks.isEmpty()) Caption("Данных для расчёта места нет")
                            else ranks.forEach { Text("${it.subject} · ${it.position} из ${it.participants}") }
                        }
                    }
                    if (periods.size > 1) item {
                        EekrCard {
                            Text("Сравнение учебных периодов", style = MaterialTheme.typography.titleMedium)
                            EekrMenu(periods.find { it.id == comparing }?.name ?: "Второй период", periods.filter { it.id != period.id }, ReportingPeriod::name) {
                                if (!busy) {
                                    comparing = it.id
                                    if (state.data.analytics[it.id] == null) scope.launch { load { store.loadAnalytics(it) } }
                                }
                            }
                            val left = report.marks?.let(::average)
                            val right = state.data.analytics[comparing]?.marks?.let(::average)
                            if (left != null && right != null) Caption("${formatAverage(left)} / ${formatAverage(right)} · разница ${formatAverage(left - right)}")
                            else if (comparing.isNotBlank() && !busy) Caption("Для сравнения нужны оценки в обоих периодах")
                        }
                    }
                }
            }
        }
    }, confirmButton = { TextButton(close) { Text("Готово") } })
}
