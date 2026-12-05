package com.eekrob.eekrdnevnik

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.CancellationException
import java.time.LocalDate

@Composable
fun JournalDialog(state: AppState, close: () -> Unit) {
    val store = LocalContext.current.dnevnik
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
    val rows = remember(marks, report?.final) { journalRows(marks.orEmpty(), report?.final.orEmpty()) }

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
        Surface(Modifier.fillMaxWidth(0.96f).fillMaxHeight(0.9f), shape = MaterialTheme.shapes.extraLarge) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text("Журнал оценок", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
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
                        if (rows.isNotEmpty()) Caption("Предмет · оценки по датам")
                        else if (marks != null) Caption("Оценок за этот период пока нет")
                    }
                    items(rows, key = JournalRow::subject) { row -> JournalGradeRow(row) { mark = it } }
                }
            }
        }
    }
    mark?.let { grade ->
        AlertDialog(onDismissRequest = { mark = null }, title = { Text("Оценка") },
            text = { Text(journalGradeDetail(grade)) },
            confirmButton = { TextButton(onClick = { mark = null }) { Text("Закрыть") } })
    }
}

@Composable
private fun JournalGradeRow(row: JournalRow, selectMark: (Grade) -> Unit) {
    EekrCard {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Column(Modifier.width(112.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(row.subject, style = MaterialTheme.typography.titleSmall)
                average(row.marks)?.let { Caption("Средний ${formatAverage(it)}") }
                if (row.finalMarks.isNotEmpty()) Caption("Итог " + row.finalMarks.joinToString(", ") { it.value }, Eekr.current.accent)
            }
            if (row.marks.isNotEmpty()) {
                LazyRow(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    items(row.marks) { grade ->
                        TextButton(onClick = { selectMark(grade) },
                            modifier = Modifier.sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                                .semantics { contentDescription = journalGradeDetail(grade) },
                            contentPadding = PaddingValues(horizontal = 8.dp)) {
                            Text(grade.value, color = Eekr.current.accent)
                        }
                    }
                }
            }
        }
    }
}

private fun journalGradeDetail(grade: Grade): String =
    listOfNotNull(grade.subject, "Оценка ${grade.value}", grade.date.take(10).ifBlank { null },
        grade.weight?.let { "Вес ${formatAverage(it)}" }, "Без учёта в среднем балле".takeUnless { grade.included })
        .joinToString(" · ")
