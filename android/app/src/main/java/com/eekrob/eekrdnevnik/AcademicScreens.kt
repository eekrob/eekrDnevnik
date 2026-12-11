package com.eekrob.eekrdnevnik

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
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
    val today = java.time.LocalDate.now(state.zoneId()).toString()
    val period = state.data.reportingPeriods.lastOrNull { today in it.start..it.end }
    val final = if (state.prefs.showFinalInCarousel) period?.let { state.data.analytics[it.id]?.final }.orEmpty() else emptyList()
    val rows = (state.data.grades.map { it to false } + final.map { it to true })
        .distinctBy { it.first.id to it.second }.sortedByDescending { it.first.date }.take(state.prefs.carouselLimit.coerceIn(1, 100))
    var selected by remember { mutableStateOf<Grade?>(null) }
    var journal by remember { mutableStateOf(false) }
    val haptic = LocalHapticFeedback.current
    EekrCard(glass = true) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Успеваемость", Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
            TextButton(onClick = { journal = true }) { Text("Все оценки") }
        }
        if (rows.isEmpty()) Caption("Нет оценок в кэше")
        else {
            val pager = rememberPagerState(pageCount = { rows.size })
            HorizontalPager(state = pager, pageSize = androidx.compose.foundation.pager.PageSize.Fixed(when (state.prefs.carouselSize) { "Компактный" -> 136.dp; "Крупный" -> 216.dp; else -> 172.dp }),
                pageSpacing = 10.dp, modifier = Modifier.fillMaxWidth()) { index ->
                val (grade, finalMark) = rows[index]
                Column(Modifier.fillMaxWidth().background(Eekr.current.raised, RoundedCornerShape(16.dp))
                    .clickable {
                        if (state.prefs.haptics && state.prefs.carouselHaptics) haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        selected = grade
                    }.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (state.prefs.carouselDateGroups && (index == 0 || rows[index - 1].first.date.take(10) != grade.date.take(10))) Caption(grade.date.take(10).ifBlank { "Без даты" }, Eekr.current.accent)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(grade.value, color = gradeColor(grade, state.prefs), fontFamily = EekrBrand.current, fontSize = 30.sp)
                        Spacer(Modifier.weight(1f))
                        state.data.events.firstOrNull { it.category == EventCategory.GRADES && it.objectId == grade.id && !it.read }
                            ?.let { Caption(if (it.before == null) "Новое" else "Изменено", Eekr.current.accent) }
                    }
                    Text(grade.subject, maxLines = 2)
                    if (finalMark) Caption("Итоговая", Eekr.current.accent)
                    if (state.prefs.showGradeWork) grade.workType?.let { Caption(it) }
                    if (state.prefs.showGradeDate) grade.lessonDate?.let { Caption("Работа · $it") }
                    if (state.prefs.showGradeDate) Caption(grade.date.take(10).let { if (it.isBlank()) "Дата не указана" else "Выставлена · $it" })
                    if (state.prefs.showGradeWeight) grade.weight?.let { Caption("Вес · ${formatAverage(it)}") }
                }
            }
            Caption("${pager.currentPage + 1} / ${rows.size}")
            if (state.prefs.showGradeAverage) average(state.data.grades)?.let { Caption("Средний по кэшу (расчётный) · ${formatAverage(it)}") }
            val report = period?.let { state.data.analytics[it.id] }
            if (state.prefs.showGradeAttendance) report?.attendance?.let { counts -> Caption("Посещаемость · " + counts.entries.sortedBy { it.key }.joinToString(" · ") { "${it.key}: ${it.value}" }) }
            if (state.prefs.showGradeRank) report?.ranks.orEmpty().take(3).forEach { rank -> Caption("${rank.subject} · ${rank.position} из ${rank.participants}") }
        }
    }
    if (journal) JournalDialog(state) { journal = false }
    selected?.let { grade -> GradeDetailsDialog(state, grade) { selected = null } }
}

@Composable
fun GradeDetailsDialog(state: AppState, grade: Grade, close: () -> Unit) {
    EekrAlertDialog(onDismissRequest = close, title = { Text(grade.subject) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(grade.value, color = gradeColor(grade, state.prefs), fontFamily = EekrBrand.current, fontSize = 36.sp)
                Caption("Выставлена · " + grade.date.ifBlank { "не указана" })
                grade.lessonDate?.let { Caption("Дата занятия · $it") }
                grade.teacher?.let { Caption("Преподаватель · $it") }
                grade.workType?.let { Caption("Тип работы · $it") }
                grade.gradingType?.let { Caption("Система оценок · $it") }
                grade.localizedValue?.takeIf { it != grade.value }?.let { Caption("Представление · $it") }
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
        val events = state.data.events.filter { !it.archived && (!state.prefs.eventPreviewUnreadOnly || !it.read) && it.category in state.prefs.eventPreviewCategories }.take(state.prefs.eventPreviewLimit.coerceIn(1,20))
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
    var sourceGrade by remember { mutableStateOf<Grade?>(null) }
    var sourceExpanded by remember(initialEvent) { mutableStateOf(false) }
    fun change(id: String, update: (AcademicEvent) -> AcademicEvent) {
        scope.launch { context.dnevnik.editData(owner) { snapshot -> snapshot.copy(events = snapshot.events.map { if (it.id == id) update(it) else it }) } }
    }
    LaunchedEffect(initialEvent) { if (initialEvent != null) change(initialEvent) { it.copy(read = true) } }
    val rows = state.data.events.filter { event ->
        (category == null || category == event.category) && (event.archived == (filter == "Архив")) &&
            (filter != "Непрочитанные" || !event.read) && (filter != "Закреплённые" || event.pinned) &&
            (filter != "Избранное" || event.favorite) && (filter != "Важные" || event.important) &&
            (query.isBlank() || (event.title + " " + event.detail).contains(query, true))
    }.sortedWith(compareByDescending<AcademicEvent> { it.pinned }
        .thenBy { if (state.prefs.eventGroupMode == "category") it.category.label else "" }
        .thenBy { if (state.prefs.eventOldestFirst) it.detected else -it.detected })
    fun group(event: AcademicEvent): String {
        if (event.pinned) return "Закреплённые"
        if (state.prefs.eventGroupMode == "category") return event.category.label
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
            EekrMenu(filter, listOf("Все", "Непрочитанные", "Важные", "Избранное", "Закреплённые", "Архив"), { it }) { filter = it }
            EekrButton("Прочитать все") { scope.launch { context.dnevnik.editData(owner) { it.copy(events = it.events.map { event -> event.copy(read = true) }) } } }
        }
        if (rows.isEmpty()) item { EekrEmpty("Событий нет") }
        items(rows, key = AcademicEvent::id) { event ->
            if (state.prefs.eventGroupMode != "none" && rows.firstOrNull { group(it) == group(event) }?.id == event.id) Caption(group(event), Eekr.current.accent)
            EekrCard {
                Column(Modifier.fillMaxWidth().clickable { change(event.id) { it.copy(read = true) }; sourceExpanded = false; selected = event }) {
                    Caption(event.category.label + if (event.read) "" else " · Новое")
                    Text(event.title, style = MaterialTheme.typography.titleMedium)
                    Text(event.detail)
                    Caption(Instant.ofEpochMilli(event.detected).atZone(state.zoneId()).format(DateTimeFormatter.ofPattern("dd.MM.yyyy · HH:mm")))
                }
                Row {
                    TextButton({ change(event.id) { it.copy(favorite = !it.favorite) } }) { Text(if (event.favorite) "★" else "☆") }
                    TextButton({ change(event.id) { it.copy(pinned = !it.pinned) } }) { Text(if (event.pinned) "Открепить" else "Закрепить") }
                    TextButton({ change(event.id) { it.copy(archived = !it.archived) } }) { Text(if (event.archived) "Вернуть" else "Архив") }
                    TextButton({ scope.launch { context.dnevnik.editData(owner) { it.copy(events = it.events.filterNot { item -> item.id == event.id }) } } }) { Text("Удалить") }
                }
            }
        }
        item { EekrButton("Очистить историю") { clear = true } }
    }
    if (clear) EekrAlertDialog(onDismissRequest = { clear = false }, title = { Text("Очистить историю этого аккаунта и группы?") },
        confirmButton = { TextButton({ scope.launch { context.dnevnik.editData(owner) { it.copy(events = emptyList()) } }; clear = false }) { Text("Очистить") } },
        dismissButton = { TextButton({ clear = false }) { Text("Отмена") } })
    selected?.let { event -> EekrAlertDialog(onDismissRequest = { selected = null }, title = { Text(event.title) },
        text = {
            Column(Modifier.heightIn(max = 360.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(event.detail)
                event.before?.let { Caption("Было · $it") }
                event.after?.let { Caption("Стало · $it") }
                if (event.category == EventCategory.GRADES) {
                    val mark = (state.data.grades + state.data.analytics.values.flatMap { it.marks.orEmpty() + it.final.orEmpty() }).firstOrNull { it.id == event.objectId }
                    if (mark != null) EekrButton("Открыть оценку") { sourceGrade = mark; selected = null }
                }
                if (event.category == EventCategory.SCHEDULE) state.data.lessons.firstOrNull { it.id == event.objectId }?.let { lesson ->
                    EekrButton(if (sourceExpanded) "Скрыть занятие" else "Открыть занятие") { sourceExpanded = !sourceExpanded }
                    if (sourceExpanded) {
                        Text(lesson.name); Caption(lesson.date + " · №" + lesson.number); Text(lesson.details)
                        lesson.topic?.let { Text(it) }
                    }
                }
                if (event.category == EventCategory.HOMEWORK) state.data.tasks.firstOrNull { it.id == event.objectId }?.let { task ->
                    EekrButton(if (sourceExpanded) "Скрыть задание" else "Открыть задание") { sourceExpanded = !sourceExpanded }
                    if (sourceExpanded) {
                        Text(task.subject); Text(task.text); Caption("Срок · " + task.date)
                        EekrToggle("Выполнено (локально)", task.id in state.data.done) { done ->
                            scope.launch { context.dnevnik.editData(owner) { it.copy(done = if (done) it.done + task.id else it.done - task.id) } }
                        }
                        task.attachments.forEach { Caption(it.name) }
                    }
                }
            }
        },
        confirmButton = { TextButton({
            selected = null
            navigate(when (event.category) { EventCategory.GRADES -> "grades"; EventCategory.SCHEDULE -> "schedule"; EventCategory.HOMEWORK -> "homework"; else -> "settings" })
        }) { Text("Открыть раздел") } },
        dismissButton = { TextButton({ selected = null }) { Text("Закрыть") } }) }
    sourceGrade?.let { GradeDetailsDialog(state, it) { sourceGrade = null } }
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
        EekrMenu("Офлайн · ${state.prefs.offlineWeeks} недель", (1..5).toList(), Int::toString) { count -> change { it.copy(offlineWeeks = count) } }
        EekrButton("Предзагрузить учебные данные", enabled = !state.busy && state.account != null) {
            scope.launch { context.dnevnik.refresh(force = true, horizon = state.prefs.offlineWeeks - 1) }
        }
        Caption("Фоновое обновление не гарантировано системой. Новые события обнаруживаются при синхронизации.")
        SyncSection.entries.forEach { section ->
            val info = state.data.section(section)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(section.label)
                    Caption(when (val status = info.status) { null -> "Нет попыток"; 206 -> "Частично"; in 200..299 -> "Получено"; else -> "Ошибка · HTTP $status" })
                    if (info.attempted > 0) Caption("Попытка · " + Instant.ofEpochMilli(info.attempted).atZone(state.zoneId()).format(DateTimeFormatter.ofPattern("dd.MM · HH:mm")))
                    if (info.succeeded > 0) Caption("Успех · " + Instant.ofEpochMilli(info.succeeded).atZone(state.zoneId()).format(DateTimeFormatter.ofPattern("dd.MM · HH:mm")))
                    else Caption("Подтверждённого кэша нет")
                    if (info.available == false) Caption("Недоступно текущему аккаунту")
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
fun AcademicSettings(prefs: Preferences, change: ((Preferences) -> Preferences) -> Unit, openEvents: () -> Unit, test: () -> Unit) {
    var key by remember { mutableStateOf("5") }
    var customLead by remember { mutableStateOf("") }
    var value by remember(key, prefs.gradeColors) { mutableStateOf(gradeColorHex(key, prefs.gradeColors)) }
    EekrCard {
        Text("Успеваемость", style = MaterialTheme.typography.titleMedium)
        EekrMenu("Карточек · ${prefs.carouselLimit}", listOf(6, 12, 24, 48), Int::toString) { count -> change { it.copy(carouselLimit = count) } }
        EekrToggle("Итоговые оценки", prefs.showFinalInCarousel) { v -> change { it.copy(showFinalInCarousel = v) } }
        EekrToggle("Дата оценки", prefs.showGradeDate) { v -> change { it.copy(showGradeDate = v) } }
        EekrToggle("Вес оценки", prefs.showGradeWeight) { v -> change { it.copy(showGradeWeight = v) } }
        EekrToggle("Карусель на главной", "grades" in prefs.dashboard) { v -> change { p -> p.copy(dashboard = if (v) (p.dashboard + "grades").distinct() else p.dashboard - "grades") } }
        EekrMenu("Размер · " + prefs.carouselSize, listOf("Компактный", "Стандартный", "Крупный"), { it }) { size -> change { it.copy(carouselSize = size) } }
        EekrMenu("Вид журнала · " + prefs.journalMode, journalModes, { it }) { mode -> change { it.copy(journalMode = mode) } }
        EekrToggle("Группировать по дате", prefs.carouselDateGroups) { v -> change { it.copy(carouselDateGroups = v) } }
        EekrToggle("Тип работы", prefs.showGradeWork) { v -> change { it.copy(showGradeWork = v) } }
        EekrToggle("Средний балл", prefs.showGradeAverage) { v -> change { it.copy(showGradeAverage = v) } }
        EekrToggle("Посещаемость", prefs.showGradeAttendance) { v -> change { it.copy(showGradeAttendance = v) } }
        EekrToggle("Рейтинг", prefs.showGradeRank) { v -> change { it.copy(showGradeRank = v) } }
        EekrToggle("Отклик карточек", prefs.carouselHaptics) { v -> change { it.copy(carouselHaptics = v) } }
        EekrButton("Сбросить параметры успеваемости") { change { it.copy(carouselLimit = 12, carouselSize = "Стандартный", carouselDateGroups = false,
            journalMode = "Таблица", showFinalInCarousel = true, showGradeDate = true, showGradeWeight = true, showGradeWork = true, showGradeAverage = true,
            showGradeAttendance = true, showGradeRank = false, carouselHaptics = true, gradeColors = emptyMap()) } }
        EekrMenu("Цвет · $key", listOf("5", "4", "3", "2", "1", "other"), { if (it == "other") "Другие" else it }) { key = it }
        EekrField(value, { value = it.uppercase().removePrefix("#").take(6) }, "HEX RRGGBB")
        EekrButton("Сохранить цвет", enabled = value.matches(Regex("[A-F0-9]{6}"))) { change { it.copy(gradeColors = it.gradeColors + (key to value)) } }
        EekrButton("Сбросить цвета") { change { it.copy(gradeColors = emptyMap()) } }
    }
    EekrCard {
        Text("События", style = MaterialTheme.typography.titleMedium)
        EekrToggle("Блок событий на главной", "events" in prefs.dashboard) { enabled -> change { p -> p.copy(dashboard = if (enabled) (p.dashboard + "events").distinct() else p.dashboard - "events") } }
        EekrMenu("Событий на главной · " + prefs.eventPreviewLimit, listOf(1,3,5,10,20), Int::toString) { value -> change { it.copy(eventPreviewLimit = value) } }
        EekrToggle("Главная · только непрочитанные", prefs.eventPreviewUnreadOnly) { v -> change { it.copy(eventPreviewUnreadOnly = v) } }
        var categoriesOpen by remember { mutableStateOf(false) }
        EekrButton(if (categoriesOpen) "Скрыть категории главной" else "Категории главной") { categoriesOpen = !categoriesOpen }
        if (categoriesOpen) EventCategory.entries.forEach { category ->
            EekrToggle(category.label, category in prefs.eventPreviewCategories) { value -> change { p -> p.copy(eventPreviewCategories = if (value) (p.eventPreviewCategories + category).distinct() else p.eventPreviewCategories - category) } }
        }
        val groups = linkedMapOf("date" to "По дням", "category" to "По категориям", "none" to "Без группировки")
        EekrMenu("Группировка · " + (groups[prefs.eventGroupMode] ?: "По дням"), groups.keys.toList(), { groups.getValue(it) }) { value -> change { it.copy(eventGroupMode = value) } }
        EekrToggle("Сначала старые события", prefs.eventOldestFirst) { v -> change { it.copy(eventOldestFirst = v) } }
        EekrMenu("История · ${prefs.historyDays} дней", listOf(7,30,90,180,365), { "$it дней" }) { value -> change { it.copy(historyDays = value) } }
        EekrButton("Управление историей и архивом", action = openEvents)
        EekrButton("Сбросить параметры событий") { change { it.copy(eventPreviewLimit = 3, eventPreviewCategories = EventCategory.entries, eventPreviewUnreadOnly = false, eventGroupMode = "date", eventOldestFirst = false, historyDays = 90) } }
    }
    EekrCard {
        Text("Уведомления · категории и доставка", style = MaterialTheme.typography.titleMedium)
        EekrMenu("Профиль уведомлений", listOf("Все", "Только расписание", "Только успеваемость", "Только важное", "Тихий режим"), { it }) { profile ->
            change { p -> when (profile) {
                "Все" -> p.copy(enabledEvents = EventCategory.entries, disabledNoticeTypes = emptyList(), quiet = false)
                "Только расписание" -> p.copy(enabledEvents = listOf(EventCategory.SCHEDULE), disabledNoticeTypes = emptyList(), quiet = false)
                "Только успеваемость" -> p.copy(enabledEvents = listOf(EventCategory.GRADES), disabledNoticeTypes = emptyList(), quiet = false)
                "Только важное" -> p.copy(enabledEvents = listOf(EventCategory.SCHEDULE, EventCategory.SYSTEM), disabledNoticeTypes = listOf("start","end","lesson-start","lesson-end","break-start","break-end","restore","topic"), quiet = false)
                else -> p.copy(quiet = true)
            } }
        }
        EekrToggle("Тихие часы", prefs.quietStart != null && prefs.quietEnd != null) { enabled ->
            change { it.copy(quietStart = if (enabled) 22 else null, quietEnd = if (enabled) 7 else null) }
        }
        prefs.quietStart?.let { start -> EekrMenu("С %02d:00".format(start), (0..23).toList(), { "%02d:00".format(it) }) { hour -> change { it.copy(quietStart = hour) } } }
        prefs.quietEnd?.let { end -> EekrMenu("До %02d:00".format(end), (0..23).toList(), { "%02d:00".format(it) }) { hour -> change { it.copy(quietEnd = hour) } } }
        EekrToggle("Ежедневная сводка", prefs.dailySummary) { v -> change { it.copy(dailySummary = v) } }
        EekrToggle("Еженедельная сводка (воскресенье)", prefs.weeklySummary) { v -> change { it.copy(weeklySummary = v) } }
        EekrMenu("Время сводки · %02d:00".format(prefs.summaryHour), (0..23).toList(), { "%02d:00".format(it) }) { h -> change { it.copy(summaryHour = h) } }
        EekrMenu("Задания · за ${prefs.homeworkLead} мин до конца дня", listOf(15,30,60,180,1440), { "$it мин" }) { lead -> change { it.copy(homeworkLead = lead) } }
        EekrField(customLead, { customLead = it.filter(Char::isDigit).take(4) }, "Свой интервал задания (1–1440 мин)")
        EekrButton("Применить интервал", enabled = customLead.toIntOrNull()?.let { it in 1..1440 } == true) { customLead.toIntOrNull()?.let { value -> change { it.copy(homeworkLead = value) } } }
        var daysOpen by remember { mutableStateOf(false) }
        EekrButton("Дни доставки уведомлений") { daysOpen = !daysOpen }
        if (daysOpen) (1..7).forEach { day ->
            EekrToggle(listOf("Пн","Вт","Ср","Чт","Пт","Сб","Вс")[day-1], day in prefs.notificationDays) { value ->
                change { p -> p.copy(notificationDays = if (value) (p.notificationDays + day).distinct() else p.notificationDays - day) }
            }
        }
        EekrToggle("Звук и вибрация уведомлений", prefs.noticeSound) { v -> change { it.copy(noticeSound = v) } }
        EekrToggle("Объединять новые оценки", prefs.groupGradeNotifications) { v -> change { it.copy(groupGradeNotifications = v) } }
        EventCategory.entries.forEach { category ->
            EekrToggle("Уведомлять · ${category.label}", category in prefs.enabledEvents) { enabled ->
                change { it.copy(enabledEvents = if (enabled) (it.enabledEvents + category).distinct() else it.enabledEvents - category) }
            }
        }
        var typeSettings by rememberSaveable { mutableStateOf(false) }
        EekrButton(if (typeSettings) "Скрыть типы уведомлений" else "Отдельные типы уведомлений") { typeSettings = !typeSettings }
        if (typeSettings) EventCategory.entries.filter { it in prefs.enabledEvents }.forEach { category ->
            Caption(category.label)
            noticeTypes.filter { it.category == category }.forEach { type ->
                EekrToggle(type.label, type.id !in prefs.disabledNoticeTypes) { enabled ->
                    change { it.copy(disabledNoticeTypes = if (enabled) it.disabledNoticeTypes - type.id else (it.disabledNoticeTypes + type.id).distinct()) }
                }
            }
        }
        EekrToggle("Скрывать детали уведомлений", prefs.hideEventDetails) { value -> change { it.copy(hideEventDetails = value) } }
        EekrToggle("Скрывать оценки", prefs.hideGradeDetails) { v -> change { it.copy(hideGradeDetails = v) } }
        EekrToggle("Скрывать задания", prefs.hideHomeworkDetails) { v -> change { it.copy(hideHomeworkDetails = v) } }
        EekrToggle("Скрывать другие личные данные", prefs.hidePersonalDetails) { v -> change { it.copy(hidePersonalDetails = v) } }
        EekrButton("Тестовое уведомление", action = test)
        val context = LocalContext.current
        Caption(if (Notifications.canPost(context) && androidx.core.app.NotificationManagerCompat.from(context).areNotificationsEnabled()) "Уведомления разрешены" else "Нет разрешения уведомлений")
        EekrButton("Системные настройки уведомлений") {
            context.startActivity(android.content.Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, context.packageName))
        }
    }
}

@Composable
fun ExtraDashboardBlock(key: String, state: AppState, now: Instant, day: DayState, navigate: (String) -> Unit) {
    val data = state.data
    val zone = state.zoneId()
    val today = now.atZone(zone).toLocalDate()
    val known = state.account == null || data.weeks.containsKey(monday(today).toString())
    val period = data.reportingPeriods.lastOrNull { today.toString() in it.start..it.end }
    val analytics = period?.let { data.analytics[it.id] }
    EekrCard {
        Text(dashboardBlockLabels[key] ?: key, style = MaterialTheme.typography.titleMedium)
        when (key) {
            "current", "next", "nextDay" -> {
                val focus = when (key) { "current" -> day.current; "next" -> day.next ?: day.nextDay; else -> day.nextDay }
                if (focus == null) Caption(if (known) "Нет подходящего занятия в кэше" else "Расписание не загружено")
                else { Text(focus.name, style = MaterialTheme.typography.titleLarge); Caption("${focus.date} · №${focus.number} · ${focus.details}") }
            }
            "startTimer", "endTimer" -> {
                val end = if (key == "startTimer") (day.next ?: day.nextDay)?.startAt(zone) else day.current?.endAt(zone)
                if (end != null && end > now) Text(countdown(java.time.Duration.between(now, end).seconds), fontFamily = EekrBrand.current, fontSize = 30.sp)
                else Caption("Нет занятия с известным временем")
            }
            "break" -> { Text(day.breakMinutes?.let { "$it мин" } ?: "—"); Caption(day.state) }
            "lessonProgress", "dayProgress" -> {
                if (known) EekrProgress(if (key == "lessonProgress") day.progress else day.dayProgress)
                else Caption("Расписание не загружено")
            }
            "remaining" -> Text(if (known) day.remaining.toString() else "—", fontFamily = EekrBrand.current, fontSize = 24.sp)
            "today", "tomorrow" -> {
                val date = if (key == "today") today else today.plusDays(1)
                val rows = data.lessons.filter { it.date == date.toString() }
                if (rows.isEmpty()) Caption(if (state.account != null && !data.weeks.containsKey(monday(date).toString())) "Расписание не загружено" else "Нет занятий")
                rows.forEach { Caption("№${it.number} · ${it.name} · ${it.start}" + if (it.cancelled) " · Отм." else "", if (it.cancelled) Eekr.current.error else Eekr.current.muted) }
                EekrButton("Расписание") { navigate("schedule") }
            }
            "average" -> { Text(average(analytics?.marks ?: data.grades)?.let(::formatAverage) ?: "—", fontFamily = EekrBrand.current, fontSize = 26.sp); Caption("Расчёт по сохранённым данным") }
            "final" -> { val rows = analytics?.final.orEmpty(); if (rows.isEmpty()) Caption("Нет доступных итогов в кэше"); rows.forEach { Caption("${it.subject} · ${it.value}") } }
            "rank" -> { val rows = analytics?.ranks.orEmpty(); if (rows.isEmpty()) Caption("Рейтинг недоступен или не загружен"); rows.forEach { Caption("${it.subject} · ${it.position} из ${it.participants}") } }
            "attendance" -> {
                val counts = analytics?.attendance.orEmpty()
                if (counts.isEmpty()) Caption("Нет подтверждённых данных")
                counts.toSortedMap().forEach { (status, count) -> Caption("$status · $count") }
            }
            "goals" -> {
                if (data.study.goals.isEmpty()) Caption("Учебные цели пока не созданы")
                data.study.goals.forEach { Caption("${it.title} · ${it.count}/${it.target}") }
                EekrButton("Учебные инструменты") { navigate("homework") }
            }
        }
    }
}
