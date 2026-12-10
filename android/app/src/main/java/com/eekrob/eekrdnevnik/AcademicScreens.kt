package com.eekrob.eekrdnevnik

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.format.DateTimeFormatter

fun gradeColor(grade: Grade, prefs: Preferences) = Color(android.graphics.Color.parseColor("#${gradeColorHex(grade.value, prefs.gradeColors)}"))

@Composable
fun GradeCarousel(state: AppState) {
    val rows = state.data.grades.take(state.prefs.carouselLimit.coerceIn(1, 100))
    var selected by remember { mutableStateOf<Grade?>(null) }
    var journal by remember { mutableStateOf(false) }
    val haptic = LocalHapticFeedback.current
    EekrCard {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Успеваемость", Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
            TextButton(onClick = { journal = true }) { Text("Все оценки") }
        }
        if (rows.isEmpty()) Caption("Нет оценок в кэше")
        else {
            val pager = rememberPagerState(pageCount = { rows.size })
            HorizontalPager(state = pager, pageSize = androidx.compose.foundation.pager.PageSize.Fixed(172.dp),
                pageSpacing = 10.dp, modifier = Modifier.fillMaxWidth()) { index ->
                val grade = rows[index]
                Column(Modifier.fillMaxWidth().background(Eekr.current.raised, RoundedCornerShape(16.dp))
                    .clickable {
                        if (state.prefs.haptics) haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        selected = grade
                    }.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(grade.value, color = gradeColor(grade, state.prefs), fontFamily = EekrBrand.current, fontSize = 30.sp)
                        Spacer(Modifier.weight(1f))
                        state.data.events.firstOrNull { it.category == EventCategory.GRADES && it.objectId == grade.id && !it.read }
                            ?.let { Caption(if (it.before == null) "Новое" else "Изменено", Eekr.current.accent) }
                    }
                    Text(grade.subject, maxLines = 2)
                    Caption(grade.date.take(10).ifBlank { "Дата не указана" })
                    grade.weight?.let { Caption("Вес · ${formatAverage(it)}") }
                }
            }
            Caption("${pager.currentPage + 1} / ${rows.size}")
            average(state.data.grades)?.let { Caption("Средний по кэшу (расчётный) · ${formatAverage(it)}") }
        }
    }
    if (journal) JournalDialog(state) { journal = false }
    selected?.let { grade -> GradeDetailsDialog(state, grade) { selected = null } }
}

@Composable
fun GradeDetailsDialog(state: AppState, grade: Grade, close: () -> Unit) {
    AlertDialog(onDismissRequest = close, title = { Text(grade.subject) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(grade.value, color = gradeColor(grade, state.prefs), fontFamily = EekrBrand.current, fontSize = 36.sp)
                Caption("Дата из API · " + grade.date.ifBlank { "не указана" })
                grade.weight?.let { Caption("Вес · ${formatAverage(it)}") }
                if (!grade.included) Caption("Не учитывается в среднем")
                average(state.data.grades.filter { it.subject == grade.subject })?.let { Caption("Средний по кэшу · ${formatAverage(it)}") }
                state.data.events.filter { it.category == EventCategory.GRADES && it.objectId == grade.id }.take(5).forEach {
                    Text(it.title); Caption(it.detail)
                }
            }
        }, confirmButton = { TextButton(onClick = close) { Text("Закрыть") } })
}

@Composable
fun EventPreview(state: AppState, open: () -> Unit) {
    EekrCard {
        Text("События", style = MaterialTheme.typography.titleMedium)
        val events = state.data.events.filterNot(AcademicEvent::archived).take(3)
        if (events.isEmpty()) Caption("События появятся после синхронизации")
        events.forEach { Text(it.title); Caption(it.detail) }
        EekrButton("Все события", action = open)
    }
}

@Composable
fun EventCenter(state: AppState, initialEvent: String? = null, navigate: (String) -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val owner = state.account?.cacheKey
    var query by remember { mutableStateOf("") }
    var category by remember { mutableStateOf<EventCategory?>(null) }
    var filter by remember { mutableStateOf("Все") }
    var selected by remember(initialEvent) { mutableStateOf(state.data.events.firstOrNull { it.id == initialEvent }) }
    var clear by remember { mutableStateOf(false) }
    fun change(id: String, update: (AcademicEvent) -> AcademicEvent) {
        scope.launch { context.dnevnik.editData(owner) { snapshot -> snapshot.copy(events = snapshot.events.map { if (it.id == id) update(it) else it }) } }
    }
    LaunchedEffect(initialEvent) { if (initialEvent != null) change(initialEvent) { it.copy(read = true) } }
    val rows = state.data.events.filter { event ->
        (category == null || category == event.category) && (event.archived == (filter == "Архив")) &&
            (filter != "Непрочитанные" || !event.read) && (filter != "Закреплённые" || event.pinned) &&
            (query.isBlank() || (event.title + " " + event.detail).contains(query, true))
    }.sortedWith(compareByDescending<AcademicEvent> { it.pinned }.thenByDescending { it.detected })
    fun group(event: AcademicEvent): String {
        if (event.pinned) return "Закреплённые"
        val today = java.time.LocalDate.now(state.zoneId())
        val day = Instant.ofEpochMilli(event.detected).atZone(state.zoneId()).toLocalDate()
        return when { day == today -> "Сегодня"; day == today.minusDays(1) -> "Вчера"; day >= monday(today) -> "На этой неделе"; else -> "Ранее · $day" }
    }
    Pages {
        item { Text("Учебные события", style = MaterialTheme.typography.titleLarge) }
        item {
            EekrField(query, { query = it }, "Поиск")
            EekrMenu(category?.label ?: "Все категории", listOf<EventCategory?>(null) + EventCategory.entries,
                { it?.label ?: "Все категории" }) { category = it }
            EekrMenu(filter, listOf("Все", "Непрочитанные", "Закреплённые", "Архив"), { it }) { filter = it }
            EekrButton("Прочитать все") { scope.launch { context.dnevnik.editData(owner) { it.copy(events = it.events.map { event -> event.copy(read = true) }) } } }
        }
        if (rows.isEmpty()) item { EekrEmpty("Событий нет") }
        items(rows, key = AcademicEvent::id) { event ->
            if (rows.firstOrNull { group(it) == group(event) }?.id == event.id) Caption(group(event), Eekr.current.accent)
            EekrCard {
                Column(Modifier.fillMaxWidth().clickable { change(event.id) { it.copy(read = true) }; selected = event }) {
                    Caption(event.category.label + if (event.read) "" else " · Новое")
                    Text(event.title, style = MaterialTheme.typography.titleMedium)
                    Text(event.detail)
                    Caption(Instant.ofEpochMilli(event.detected).atZone(state.zoneId()).format(DateTimeFormatter.ofPattern("dd.MM.yyyy · HH:mm")))
                }
                Row {
                    TextButton({ change(event.id) { it.copy(pinned = !it.pinned) } }) { Text(if (event.pinned) "Открепить" else "Закрепить") }
                    TextButton({ change(event.id) { it.copy(archived = !it.archived) } }) { Text(if (event.archived) "Вернуть" else "Архив") }
                    TextButton({ scope.launch { context.dnevnik.editData(owner) { it.copy(events = it.events.filterNot { item -> item.id == event.id }) } } }) { Text("Удалить") }
                }
            }
        }
        item { EekrButton("Очистить историю") { clear = true } }
    }
    if (clear) AlertDialog(onDismissRequest = { clear = false }, title = { Text("Очистить историю этого аккаунта и группы?") },
        confirmButton = { TextButton({ scope.launch { context.dnevnik.editData(owner) { it.copy(events = emptyList()) } }; clear = false }) { Text("Очистить") } },
        dismissButton = { TextButton({ clear = false }) { Text("Отмена") } })
    selected?.let { event -> AlertDialog(onDismissRequest = { selected = null }, title = { Text(event.title) },
        text = { Column { Text(event.detail); event.before?.let { Caption("Было · $it") }; event.after?.let { Caption("Стало · $it") } } },
        confirmButton = { TextButton({
            selected = null
            navigate(when (event.category) { EventCategory.GRADES -> "grades"; EventCategory.SCHEDULE -> "schedule"; EventCategory.HOMEWORK -> "homework"; else -> "settings" })
        }) { Text("Открыть раздел") } },
        dismissButton = { TextButton({ selected = null }) { Text("Закрыть") } }) }
}

@Composable
fun SyncSettings(state: AppState, change: ((Preferences) -> Preferences) -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var message by remember { mutableStateOf("") }
    EekrCard {
        Text("Синхронизация", style = MaterialTheme.typography.titleMedium)
        EekrMenu(SyncMode.entries.firstOrNull { it.key == state.prefs.syncMode }?.label ?: SyncMode.AUTOMATIC.label,
            SyncMode.entries, SyncMode::label) { mode -> change { it.copy(syncMode = mode.key) } }
        Caption("Фоновое обновление не гарантировано системой. Новые события обнаруживаются при синхронизации.")
        SyncSection.entries.forEach { section ->
            val info = state.data.section(section)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(section.label)
                    Caption(when (val status = info.status) { null -> "Нет попыток"; 206 -> "Частично"; in 200..299 -> "Получено"; else -> "Ошибка · HTTP $status" })
                    if (info.succeeded > 0) Caption("Успех · " + Instant.ofEpochMilli(info.succeeded).atZone(state.zoneId()).format(DateTimeFormatter.ofPattern("dd.MM · HH:mm")))
                }
                TextButton(enabled = !state.busy && state.account != null, onClick = {
                    scope.launch {
                        message = ""
                        try { context.dnevnik.refreshSection(section) }
                        catch (e: CancellationException) { throw e }
                        catch (e: Exception) { message = (e as? ApiFailure)?.message ?: "Не удалось обновить раздел" }
                    }
                }) { Text("Обновить") }
            }
        }
        if (message.isNotEmpty()) Caption(message, Eekr.current.warning)
    }
}

@Composable
fun AcademicSettings(prefs: Preferences, change: ((Preferences) -> Preferences) -> Unit, test: () -> Unit) {
    var key by remember { mutableStateOf("5") }
    var value by remember(key, prefs.gradeColors) { mutableStateOf(gradeColorHex(key, prefs.gradeColors)) }
    EekrCard {
        Text("Успеваемость", style = MaterialTheme.typography.titleMedium)
        EekrMenu("Карточек · ${prefs.carouselLimit}", listOf(6, 12, 24, 48), Int::toString) { count -> change { it.copy(carouselLimit = count) } }
        EekrMenu("Цвет · $key", listOf("5", "4", "3", "2", "1", "other"), { if (it == "other") "Другие" else it }) { key = it }
        EekrField(value, { value = it.uppercase().removePrefix("#").take(6) }, "HEX RRGGBB")
        EekrButton("Сохранить цвет", enabled = value.matches(Regex("[A-F0-9]{6}"))) { change { it.copy(gradeColors = it.gradeColors + (key to value)) } }
        EekrButton("Сбросить цвета") { change { it.copy(gradeColors = emptyMap()) } }
    }
    EekrCard {
        Text("События и приватность", style = MaterialTheme.typography.titleMedium)
        EekrMenu("История · ${prefs.historyDays} дней", listOf(7, 30, 90, 180, 365), { "$it дней" }) { days -> change { it.copy(historyDays = days) } }
        EventCategory.entries.forEach { category ->
            EekrToggle("Уведомлять · ${category.label}", category in prefs.enabledEvents) { enabled ->
                change { it.copy(enabledEvents = if (enabled) (it.enabledEvents + category).distinct() else it.enabledEvents - category) }
            }
        }
        EekrToggle("Скрывать детали уведомлений", prefs.hideEventDetails) { value -> change { it.copy(hideEventDetails = value) } }
        EekrButton("Тестовое уведомление", action = test)
    }
}
