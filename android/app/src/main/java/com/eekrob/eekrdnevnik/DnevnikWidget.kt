package com.eekrob.eekrdnevnik

import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import android.widget.RemoteViews
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column as AppColumn
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding as appPadding
import androidx.compose.material3.Surface
import androidx.compose.material3.Text as AppText
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.datastore.preferences.core.Preferences as WidgetPreferences
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.core.floatPreferencesKey
import androidx.glance.*
import androidx.glance.action.ActionParameters
import androidx.glance.action.actionParametersOf
import androidx.glance.appwidget.action.actionStartActivity
import androidx.glance.action.clickable
import androidx.glance.appwidget.*
import androidx.glance.appwidget.action.ActionCallback
import androidx.glance.appwidget.action.actionRunCallback
import androidx.glance.appwidget.state.getAppWidgetState
import androidx.glance.appwidget.state.updateAppWidgetState
import androidx.glance.layout.*
import androidx.glance.state.PreferencesGlanceStateDefinition
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import androidx.glance.text.FontWeight
import androidx.glance.unit.ColorProvider
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.LocalDate

private val widgetKind = stringPreferencesKey("kind")
private val widgetPage = intPreferencesKey("page")
private val alternateDay = androidx.datastore.preferences.core.booleanPreferencesKey("alternateDay")
private val widgetColor = stringPreferencesKey("color")
private val widgetOpacity = floatPreferencesKey("opacity")
private val directionKey = ActionParameters.Key<Int>("direction")

internal val widgetNames = linkedMapOf("today" to "Сегодня", "tomorrow" to "Завтра", "week" to "Неделя",
    "current" to "Текущее занятие", "next" to "Следующее занятие", "timer" to "Таймер", "grades" to "Оценки",
    "scheduleGrades" to "Расписание и оценки", "average" to "Средний балл", "homework" to "Задания", "changes" to "Изменения", "events" to "Учебные события", "progress" to "Учебный день",
    "dashboard" to "Сводка")
internal val widgetTones = linkedMapOf("" to "Цвет темы", "EED5A0" to "Золотой", "B4CE96" to "Зелёный", "FF8886" to "Красный", "9DBBFF" to "Синий")
internal data class WidgetRow(val label: String, val detail: String = "", val cancelled: Boolean = false, val compactDetail: String = "")

class DnevnikWidgetReceiver : GlanceAppWidgetReceiver() { override val glanceAppWidget = DnevnikWidget() }

class DnevnikWidget : GlanceAppWidget() {
    override val stateDefinition = PreferencesGlanceStateDefinition
    override val sizeMode = SizeMode.Exact

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val store = context.dnevnik
        store.state.first { it.ready }
        provideContent {
            val state by store.state.collectAsState()
            val widgetPrefs = currentState<WidgetPreferences>()
            WidgetBody(context, state, widgetPrefs)
        }
    }

    suspend fun updateAllSafely(context: Context) {
        try { updateAll(context) }
        catch (e: CancellationException) { throw e }
        catch (_: Exception) {}
    }
}

@Composable private fun WidgetBody(context: Context, state: AppState, prefs: WidgetPreferences) {
    val built = remember(context) { EekrThemes.tokens(context) }
    val dark = (context.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK) ==
        android.content.res.Configuration.UI_MODE_NIGHT_YES
    val p = eekrPalette(built, EekrThemes.light(built, state.prefs.theme, !dark),
        state.prefs.copy(accent = prefs[widgetColor]?.ifBlank { state.prefs.accent } ?: state.prefs.accent))
    val color = ColorProvider(p.accent)
    val secondary = ColorProvider(p.muted)
    val primary = ColorProvider(p.text)
    val error = ColorProvider(p.error)
    val background = ColorProvider(p.surface.copy(alpha = prefs[widgetOpacity] ?: 1f))
    val base = prefs[widgetKind] ?: "today"
    val canSwitch = base == "today" || base == "tomorrow"
    val kind = if (canSwitch && prefs[alternateDay] == true) {
        if (base == "today") "tomorrow" else "today"
    } else base
    val zone = state.zoneId()
    val now = Instant.now()
    val date = now.atZone(zone).toLocalDate()
    val width = LocalSize.current.width
    val height = LocalSize.current.height
    val tiny = height < 94.dp
    val padding = if (tiny) 5 else 8
    val day = dayState(state.data.lessons, now, zone)
    val lines = if (!state.linked || state.prefs.biometric) emptyList() else widgetRows(kind, state, date, now, day)
    val gradeSummary = if (kind == "scheduleGrades" && state.linked && !state.prefs.biometric)
        state.data.grades.take(5).joinToString("  ") { it.value }.takeIf(String::isNotBlank) else null
    val header = if (tiny && gradeSummary != null) 0 else if (tiny) 17 else 25
    val footer = if (tiny) 18 else 24
    val gradeHeight = if (gradeSummary != null) 21 else 0
    val fontScale = context.resources.configuration.fontScale.coerceAtLeast(1f)
    val plan = widgetListPlan(height.value.toInt() - 2 * padding - gradeHeight, lines.size, header, footer,
        tiny || width < 145.dp, kotlin.math.ceil(20 * fontScale).toInt(), kotlin.math.ceil(34 * fontScale).toInt())
    val capacity = plan.capacity
    val total = pageCount(lines.size, capacity)
    val page = Math.floorMod(prefs[widgetPage] ?: 0, total)
    val route = when (kind) { "grades", "average" -> "grades"; "homework" -> "homework"; "changes" -> "changes"; "events" -> "events"; else -> "schedule" }
    val timer = day.target
    Column(GlanceModifier.fillMaxSize().background(background).appWidgetBackground().padding(padding.dp)
        .clickable(actionStartActivity(screenIntent(context, route)))) {
        if (header != 0) {
            Row(GlanceModifier.fillMaxWidth().height(header.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(widgetNames[kind] ?: "eekrDnevnik", modifier = GlanceModifier.defaultWeight(),
                    style = TextStyle(color = color, fontWeight = FontWeight.Bold, fontSize = 11.sp), maxLines = 1)
                if (!tiny && state.linked && !state.prefs.biometric && state.account != null) {
                    val last = state.data.lastSync
                    val fresh = last > 0 && System.currentTimeMillis() - last < 3_600_000
                    Text(if (fresh) "●" else "○", style = TextStyle(color = ColorProvider(if (fresh) p.success else p.warning), fontSize = 10.sp))
                }
                if (!tiny && canSwitch && state.linked && !state.prefs.biometric) {
                    Text("⇄", GlanceModifier.clickable(actionRunCallback<ToggleWidgetDay>()).padding(horizontal = 5.dp, vertical = 4.dp),
                        style = TextStyle(color = color, fontSize = 14.sp))
                }
                if (!tiny && state.linked && !state.prefs.biometric) Text("↻", GlanceModifier.clickable(actionRunCallback<RefreshWidget>()).padding(horizontal = 5.dp, vertical = 4.dp),
                    style = TextStyle(color = color, fontSize = 14.sp))
            }
        }
        if (!state.linked || state.prefs.biometric) {
            Text(if (!state.linked) "Открой приложение" else "Открой защищённое приложение", style = TextStyle(color = secondary, fontSize = 11.sp), maxLines = 2)
        } else if (kind == "timer" && timer != null) {
            val view = RemoteViews(context.packageName, R.layout.widget_clock)
            val base = SystemClock.elapsedRealtime() + (timer.toEpochMilli() - System.currentTimeMillis()).coerceAtLeast(0)
            view.setChronometer(R.id.widget_timer, base, null, true)
            view.setChronometerCountDown(R.id.widget_timer, true)
            view.setTextColor(R.id.widget_timer, p.text.toArgb())
            AndroidRemoteViews(view)
        } else if (lines.isEmpty()) {
            Text("Данных нет", style = TextStyle(color = secondary, fontSize = 12.sp), maxLines = 2)
        } else {
            Column(GlanceModifier.defaultWeight().fillMaxWidth()) {
                pageOf(lines, page, capacity).chunked(8).forEach { group ->
                    Column(GlanceModifier.fillMaxWidth()) {
                        group.forEach { line ->
                            val title = (if (line.cancelled) "Отм. · " else "") + line.label
                            Column(GlanceModifier.fillMaxWidth().height(plan.rowHeight.dp),
                                verticalAlignment = Alignment.CenterVertically) {
                                Text(if (plan.detailed || line.compactDetail.isBlank()) title else "${line.compactDetail}  $title",
                                    style = TextStyle(color = if (line.cancelled) error else primary, fontSize = 12.sp), maxLines = 1)
                                if (plan.detailed && line.detail.isNotBlank()) Text(line.detail,
                                    style = TextStyle(color = secondary, fontSize = 10.sp), maxLines = 1)
                            }
                        }
                    }
                }
            }
            if (total > 1) Row(GlanceModifier.fillMaxWidth().height(footer.dp), horizontalAlignment = Alignment.CenterHorizontally,
                verticalAlignment = Alignment.CenterVertically) {
                Text("‹", GlanceModifier.clickable(actionRunCallback<PageWidget>(actionParametersOf(directionKey to -1))).padding(horizontal = 9.dp),
                    style = TextStyle(color = color, fontSize = 15.sp))
                Text("${page + 1}/$total", style = TextStyle(color = secondary, fontSize = 10.sp))
                Text("›", GlanceModifier.clickable(actionRunCallback<PageWidget>(actionParametersOf(directionKey to 1))).padding(horizontal = 9.dp),
                    style = TextStyle(color = color, fontSize = 15.sp))
            }
        }
        if (gradeSummary != null) Row(GlanceModifier.fillMaxWidth().height(gradeHeight.dp)
            .clickable(actionStartActivity(screenIntent(context, "grades"))), verticalAlignment = Alignment.CenterVertically) {
            Text("Оценки · $gradeSummary", style = TextStyle(color = color, fontSize = 11.sp), maxLines = 1)
        }
    }
}

internal fun widgetRows(kind: String, state: AppState, date: LocalDate, now: Instant,
                        day: DayState = dayState(state.data.lessons, now, state.zoneId())): List<WidgetRow> {
    val data = state.data
    fun Lesson.row() = WidgetRow("№$number $name", "${this.date} · $details", cancelled,
        compactDetail = listOf(if (kind == "week") this.date.takeLast(5) else "", start).filter(String::isNotBlank).joinToString(" "))
    return when (kind) {
        "today", "scheduleGrades" -> data.lessons.filter { it.date == date.toString() }.map { it.row() }
        "tomorrow" -> data.lessons.filter { it.date == date.plusDays(1).toString() }.map { it.row() }
        "week" -> data.lessons.filter { it.date in monday(date).toString()..monday(date).plusDays(6).toString() }.map { it.row() }
        "current" -> listOfNotNull(day.current?.row())
        "next" -> listOfNotNull(day.upcoming?.row())
        "timer" -> listOf(WidgetRow(day.state, day.focus?.name.orEmpty()))
        "progress" -> listOf(WidgetRow(day.state, "Осталось ${day.remaining} · ${(day.dayProgress * 100).toInt()}%"))
        "grades" -> data.grades.map { WidgetRow("${it.value} · ${it.subject}", it.date.take(10)) }
        "average" -> listOfNotNull(average(data.grades)?.let { WidgetRow(formatAverage(it), "Средний балл") })
        "homework" -> data.tasks.filter { it.id !in data.done }.map { WidgetRow(it.subject, "${it.date} · ${it.text}") }
        "events" -> data.events.filterNot(AcademicEvent::archived).map { WidgetRow(it.title, if (state.prefs.hideEventDetails) it.category.label else it.detail) }
        "changes" -> data.changes.map { WidgetRow(it.kinds.joinToString(), (it.after ?: it.before)?.name.orEmpty(), it.after?.cancelled == true) }
        else -> listOfNotNull(day.current?.row(), (day.next ?: day.untimed)?.row(),
            day.nextDay?.takeIf { day.untimed == null }?.row(),
            average(data.grades)?.let { WidgetRow("Средний балл · ${formatAverage(it)}") })
    }
}

class PageWidget : ActionCallback {
    override suspend fun onAction(context: Context, glanceId: GlanceId, parameters: ActionParameters) {
        val direction = parameters[directionKey] ?: return
        updateAppWidgetState(context, glanceId) { prefs -> prefs[widgetPage] = (prefs[widgetPage] ?: 0) + direction }
        DnevnikWidget().update(context, glanceId)
    }
}

class ToggleWidgetDay : ActionCallback {
    override suspend fun onAction(context: Context, glanceId: GlanceId, parameters: ActionParameters) {
        updateAppWidgetState(context, glanceId) { prefs ->
            prefs[alternateDay] = prefs[alternateDay] != true
            prefs[widgetPage] = 0
        }
        DnevnikWidget().update(context, glanceId)
    }
}

class RefreshWidget : ActionCallback {
    override suspend fun onAction(context: Context, glanceId: GlanceId, parameters: ActionParameters) {
        Notifications.refresh(context)
        DnevnikWidget().update(context, glanceId)
    }
}

class WidgetSetupActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val widgetId = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        val result = Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widgetId)
        setResult(Activity.RESULT_CANCELED, result)
        if (widgetId == AppWidgetManager.INVALID_APPWIDGET_ID) { finish(); return }
        val manager = GlanceAppWidgetManager(this)
        val id = runCatching { manager.getGlanceIdBy(widgetId) }.getOrNull()
        if (id == null) { finish(); return }
        lifecycleScope.launch {
            val saved = getAppWidgetState(this@WidgetSetupActivity, PreferencesGlanceStateDefinition, id)
            setContent {
                var mode by remember { mutableStateOf(saved[widgetKind] ?: "today") }
                var accent by remember { mutableStateOf(saved[widgetColor].orEmpty()) }
                var opacity by remember { mutableFloatStateOf(saved[widgetOpacity] ?: 1f) }
                EekrTheme(com.eekrob.eekrdnevnik.Preferences(theme = "eekr Dark", accent = accent, opacity = opacity)) {
                    Surface(Modifier.fillMaxSize(), color = Eekr.current.background) {
                        AppColumn(Modifier.verticalScroll(rememberScrollState()).appPadding(24.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                            AppText("eekr Widgets", fontFamily = EekrBrand.current, fontSize = 24.sp)
                            EekrMenu(widgetNames.getValue(mode), widgetNames.keys.toList(), { widgetNames.getValue(it) }) { mode = it }
                            EekrMenu(widgetTones.getValue(accent), widgetTones.keys.toList(), { widgetTones.getValue(it) }) { accent = it }
                            Caption("Непрозрачность")
                            androidx.compose.material3.Slider(opacity, { opacity = it }, valueRange = .45f..1f)
                            EekrCard(glass = true) { Caption(widgetNames.getValue(mode), Eekr.current.accent); AppText("Предпросмотр оформления") }
                            EekrButton("Сохранить виджет", primary = true) {
                                lifecycleScope.launch {
                                    updateAppWidgetState(this@WidgetSetupActivity, id) { prefs ->
                                        prefs[widgetKind] = mode
                                        prefs[widgetColor] = accent
                                        prefs[widgetOpacity] = opacity
                                        prefs[widgetPage] = 0
                                        prefs[alternateDay] = false
                                    }
                                    DnevnikWidget().update(this@WidgetSetupActivity, id)
                                    setResult(Activity.RESULT_OK, result)
                                    finish()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
