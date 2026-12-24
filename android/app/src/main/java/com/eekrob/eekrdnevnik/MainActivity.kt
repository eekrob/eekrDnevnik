package com.eekrob.eekrdnevnik

import android.Manifest
import com.kyant.backdrop.backdrops.layerBackdrop
import com.kyant.backdrop.backdrops.rememberLayerBackdrop
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import android.app.DatePickerDialog
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.UUID

class MainActivity : FragmentActivity() {
    private val route = MutableStateFlow("home")
    private val unlocked = MutableStateFlow(false)
    private val authorizeNotifications = registerForActivityResult(ActivityResultContracts.RequestPermission()) {}
    private val oauth by lazy { getSharedPreferences("oauth-request", MODE_PRIVATE) }
    private val loginMessage = MutableStateFlow("")

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        route.value = savedInstanceState?.getString("screenRoute") ?: "home"
        enableEdgeToEdge(SystemBarStyle.auto(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT),
            SystemBarStyle.auto(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT))
        Shortcuts.install(this)
        setContent {
            val state by dnevnik.state.collectAsStateWithLifecycle()
            val tab by route.collectAsStateWithLifecycle()
            val access by unlocked.collectAsStateWithLifecycle()
            LaunchedEffect(state.prefs.biometric) {
                if (state.prefs.biometric) window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
                else window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
            }
            EekrTheme(state.prefs) {
                Surface(Modifier.fillMaxSize(), color = Eekr.current.background) {
                    when {
                        !state.ready -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                        state.prefs.biometric && !access -> Column(Modifier.fillMaxSize(),
                            verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                            Text("eekrDnevnik", style = MaterialTheme.typography.titleLarge)
                            EekrButton("Разблокировать", primary = true) { askBiometric { unlocked.value = true } }
                        }
                        !state.linked -> Welcome(state)
                        else -> key(state.account?.cacheKey ?: if (state.demo) "demo" else "manual") { Shell(state, tab) }
                    }
                }
            }
        }
        if (savedInstanceState == null || intent?.data?.host == "oauth") routeIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        lifecycleScope.launch { dnevnik.state.first { it.ready }; dnevnik.refresh(); dnevnik.checkDeadlines(); checkReleaseIfNeeded(this@MainActivity) }
    }
    override fun onStop() { super.onStop(); if (!isChangingConfigurations) unlocked.value = false }
    override fun onSaveInstanceState(outState: Bundle) {
        outState.putString("screenRoute", route.value)
        super.onSaveInstanceState(outState)
    }

    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); setIntent(intent); routeIntent(intent) }

    private fun routeIntent(intent: Intent?) {
        val data = intent?.data ?: return
        if (data.scheme != "eekrdnevnik") return
        if (data.host == "open") {
            route.value = if (data.pathSegments.firstOrNull() == "events") "events" + (data.pathSegments.getOrNull(1)?.let { "/$it" } ?: "")
                else data.lastPathSegment?.takeIf { id -> destinations.any { it.id == id } || id == "changes" } ?: "home"
        } else if (data.host == "oauth" && data.path == "/callback") {
            setIntent(Intent(this, MainActivity::class.java))
            val expected = oauth.getString("state", null)
            val age = System.currentTimeMillis() - oauth.getLong("created", 0L)
            val token = expected?.takeIf { age in 0..900_000L }?.let { OAuth.token(data.toString(), it) }
            if (token == null) {
                loginMessage.value = "Дневник.ру не вернул токен для этой попытки. Попробуй ещё раз или используй ручной вход."
                return
            }
            oauth.edit().clear().apply()
            submitLogin(token)
        }
    }

    private fun startOAuth(clientId: String, access: OAuth.Access) {
        val state = UUID.randomUUID().toString()
        val url = OAuth.authorizationUrl(clientId, state, access) ?: run {
            loginMessage.value = "Проверь Client ID"
            return
        }
        loginMessage.value = ""
        oauth.edit().putString("state", state).putLong("created", System.currentTimeMillis()).apply()
        runCatching { CustomTabsIntent.Builder().build().launchUrl(this, Uri.parse(url)) }.onFailure {
            oauth.edit().clear().apply()
            loginMessage.value = "Не удалось открыть вход. Попробуй ручной вход."
        }
    }

    private fun submitLogin(token: String) {
        loginMessage.value = ""
        lifecycleScope.launch {
            dnevnik.state.first { it.ready }
            if (dnevnik.connect(token)) {
                route.value = "home"
                dnevnik.refresh(force = true)
            }
        }
    }

    private fun askBiometric(onSuccess: () -> Unit) {
        val allow = BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL
        if (Build.VERSION.SDK_INT < 30 || BiometricManager.from(this).canAuthenticate(allow) != BiometricManager.BIOMETRIC_SUCCESS) return
        val prompt = BiometricPrompt(this, ContextCompat.getMainExecutor(this), object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) = onSuccess()
        })
        prompt.authenticate(BiometricPrompt.PromptInfo.Builder().setTitle("Доступ к eekrDnevnik").setAllowedAuthenticators(allow).build())
    }

    private fun enableNotifications() {
        if (Build.VERSION.SDK_INT >= 33) authorizeNotifications.launch(Manifest.permission.POST_NOTIFICATIONS)
    }

    @Composable private fun Welcome(state: AppState) {
        fun choose(id: String) = lifecycleScope.launch { dnevnik.activate(id) }
        LazyColumn(Modifier.fillMaxSize().safeDrawingPadding().padding(horizontal = 22.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp), contentPadding = PaddingValues(top = 32.dp, bottom = 24.dp)) {
            item { Text("eekrDnevnik", fontFamily = EekrBrand.current, fontSize = 27.sp, color = Eekr.current.text) }
            item {
                EekrCard(glass = true) {
                    Text("Твой учебный день", style = MaterialTheme.typography.titleLarge)
                    Text("Расписание, отмены, оценки и задания. Неофициальный клиент Дневник.ру.")
                    Text("Виджеты читают локальные данные. Часовой пояс, уведомления и оформление можно настроить после входа.")
                }
            }
            item { ConnectCard(state) }
            if (state.accounts.isNotEmpty()) items(state.accounts) { account -> EekrButton(account.name) { choose(account.id) } }
            item { EekrButton("Демонстрация") { choose("demo") } }
            item { EekrButton("Ручное расписание") { choose("manual") } }
        }
    }

    @Composable private fun ConnectCard(state: AppState) {
        var supplied by remember { mutableStateOf("") }
        var clientId by rememberSaveable { mutableStateOf(OAuth.CLIENT_ID) }
        var access by rememberSaveable { mutableStateOf(OAuth.Access.PROVIDER) }
        var manual by rememberSaveable { mutableStateOf(false) }
        var error by remember { mutableStateOf("") }
        val browserMessage by loginMessage.collectAsStateWithLifecycle()
        EekrCard {
            EekrButton("Войти через Дневник.ру", primary = true, enabled = !state.busy) {
                error = ""
                startOAuth(clientId, access)
            }
            EekrButton(if (manual) "Свернуть ручной вход" else "Ручной вход") { manual = !manual }
            if (manual) {
                EekrField(clientId, { clientId = it.trim() }, "Client ID")
                Caption("Права доступа")
                EekrMenu(access.label, OAuth.Access.entries, OAuth.Access::label) { access = it }
                Caption("Если Дневник.ру отклоняет права, попробуй «Только профиль». Расписание и оценки могут быть недоступны.")
                val url = OAuth.authorizationUrl(clientId, access = access)
                EekrButton("Открыть получение токена", enabled = url != null && !state.busy) {
                    if (url != null) runCatching { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
                        .onFailure { error = "Не удалось открыть браузер" }
                }
                Caption("После выдачи доступа скопируй полный адрес из браузера и вставь сюда.")
                EekrField(supplied, { supplied = it }, "Ссылка с токеном или токен", secure = true)
                EekrButton("Проверить и войти", enabled = supplied.isNotBlank() && !state.busy) {
                    val token = OAuth.token(supplied)
                    if (token == null) error = "Проверь формат ссылки или токена"
                    else { error = ""; submitLogin(token) }
                }
            }
            if (state.busy) Caption("Проверяем доступ")
            val message = error.ifBlank { browserMessage.ifBlank { state.status } }
            if (message.isNotBlank()) Caption(message, Eekr.current.error)
        }
    }

    @Composable private fun Shell(state: AppState, page: String) {
        val p = Eekr.current
        val backdrop = rememberLayerBackdrop()
        val level = LocalGlassLevel.current
        val holder = rememberSaveableStateHolder()
        val denseNav = LocalConfiguration.current.screenHeightDp < 400
        val narrowHeader = LocalConfiguration.current.screenWidthDp < 380
        var searching by remember { mutableStateOf(false) }
        Column(Modifier.fillMaxSize().safeDrawingPadding()) {
            val headerEffect = glassSurface(androidx.compose.foundation.shape.RoundedCornerShape(20.dp), state.prefs.glassHeader)
            Row(Modifier.fillMaxWidth().then(headerEffect).padding(horizontal = p.inset.dp, vertical = if (denseNav) 2.dp else 10.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("eekrDnevnik", Modifier.weight(1f), style = MaterialTheme.typography.titleMedium,
                    fontSize = if (narrowHeader) 15.sp else MaterialTheme.typography.titleMedium.fontSize, maxLines = 1, overflow = TextOverflow.Ellipsis)
                IconButton(onClick = { searching = true }) { Icon(Icons.Outlined.Search, "Поиск", tint = p.accent) }
                IconButton(onClick = { route.value = "events" }) {
                    BadgedBox(badge = { val unread = state.data.events.count { !it.read && !it.archived }; if (unread > 0) Badge { Text(unread.coerceAtMost(99).toString()) } }) {
                        Icon(Icons.Outlined.Notifications, "Учебные события", tint = p.accent)
                    }
                }
                if (state.demo || state.manual) {
                    if (narrowHeader) Caption(if (state.demo) "Демо" else "Локально", p.accent)
                    else Caption(if (state.demo) "Демонстрация" else "Ручной режим", p.accent)
                }
                else IconButton(onClick = { lifecycleScope.launch { dnevnik.refresh(force = true) } }, enabled = !state.busy) {
                    Icon(Icons.Outlined.Refresh, "Обновить", tint = p.accent)
                }
            }
            if (state.busy) LinearProgressIndicator(Modifier.fillMaxWidth(), color = p.accent)
            if (state.status.isNotBlank()) Text(state.status, Modifier.padding(horizontal = 18.dp, vertical = 4.dp),
                color = if (state.offline) p.warning else p.error, style = MaterialTheme.typography.bodySmall)
            Box(Modifier.weight(1f).fillMaxWidth()) {
                val captured = if (level == GlassLevel.REFRACTION || level == GlassLevel.BLUR) Modifier.layerBackdrop(backdrop) else Modifier
                Box(Modifier.fillMaxSize().then(captured).background(p.background)) {
                    CompositionLocalProvider(LocalNavSpace provides if (denseNav) 66.dp else 90.dp) {
                        holder.SaveableStateProvider(if (page.startsWith("events")) "events" else page) {
                            when (page) {
                                "schedule" -> ScheduleScreen(state)
                                "grades" -> GradesScreen(state)
                                "homework" -> HomeworkScreen(state)
                                "settings" -> SettingsScreen(state)
                                "changes" -> ChangesScreen(state.data.changes)
                                else -> if (page.startsWith("events")) EventCenter(state, page.substringAfter("/", "").ifBlank { null }) { route.value = it } else {
                                    val density = when (state.prefs.dashboardDensity) {
                                        "compact" -> p.copy(spacing = 8, inset = 12)
                                        "standard" -> p.copy(spacing = 12, inset = 18)
                                        "expanded" -> p.copy(spacing = 18, inset = 22)
                                        else -> p
                                    }
                                    CompositionLocalProvider(Eekr provides density) { Dashboard(state) }
                                }
                            }
                        }
                    }
                }
                GlassNavBar(state.prefs, page, backdrop, level, { id ->
                    if (state.prefs.haptics) window.decorView.performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP)
                    route.value = id
                }, Modifier.align(Alignment.BottomCenter).padding(horizontal = 10.dp, vertical = 6.dp), dense = denseNav)
            }
        }

        if (searching) GlobalSearchDialog(state, { route.value = it; searching = false }, { searching = false })
    }

    @Composable private fun Dashboard(state: AppState) {
        val zone = state.zoneId()
        var now by remember { mutableStateOf(Instant.now()) }
        LaunchedEffect(Unit) { while (true) { now = Instant.now(); delay(1_000) } }
        val date = now.atZone(zone).toLocalDate()
        val data = state.data
        val day = remember(data.weeks, now, zone) { dayState(data.lessons, now, zone) }
        val scheduleKnown = state.account == null || data.weeks.containsKey(monday(date).toString())
        Pages {
            item {
                Text(date.format(DateTimeFormatter.ofPattern("EEEE, d MMMM", Locale.forLanguageTag("ru"))), color = Eekr.current.muted)
                Text("Главная", style = MaterialTheme.typography.titleLarge)
            }
            state.prefs.dashboard.forEach { block ->
                when (block) {
                    "live" -> item {
                        EekrCard(glass = true) {
                            Caption(if (scheduleKnown) day.state else "Нет подтверждённых данных на сегодня", if (scheduleKnown) Eekr.current.accent else Eekr.current.warning)
                            val focus = day.focus.takeIf { scheduleKnown }
                            Text(if (!scheduleKnown) { if (state.busy) "Загружаем расписание" else "Расписание не загружено" }
                                else focus?.name ?: day.nextDay?.let { "Следующий учебный день · ${it.date}" } ?: "Свободное время",
                                style = MaterialTheme.typography.titleLarge)
                            if (focus != null) Caption(listOf("№${focus.number}", focus.details).filter(String::isNotBlank).joinToString(" · "))
                            if (state.account != null && (!scheduleKnown || day.target == null && day.untimed != null)) {
                                EekrButton(if (scheduleKnown) "Обновить время занятий" else "Повторить загрузку", enabled = !state.busy) {
                                    lifecycleScope.launch { dnevnik.refresh(force = true) }
                                }
                            }
                            if (scheduleKnown) day.target?.let {
                                Caption(if (day.current != null) "До конца занятия" else "До начала занятия")
                                Text(countdown(Duration.between(now, it).seconds), color = Eekr.current.accent,
                                    fontFamily = EekrBrand.current, fontSize = 33.sp)
                            }
                            if (scheduleKnown && day.current != null) {
                                EekrProgress(day.progress)
                                day.next?.let { Caption("Следующая · ${it.name} · ${it.start}") }
                            }
                            if (scheduleKnown) day.breakMinutes?.let { Caption("Перемена · $it мин") }
                        }
                    }
                    "schedule" -> item {
                        EekrCard {
                            Text("Учебный день", style = MaterialTheme.typography.titleMedium)
                            if (scheduleKnown) {
                                Text("Осталось ${day.remaining} · Отменено ${day.cancelled}")
                                val end = day.active.maxOfOrNull { it.end }.orEmpty()
                                if (end.isNotBlank()) Caption("Окончание · $end")
                                EekrProgress(day.dayProgress)
                            } else Caption("Количество пар неизвестно до успешной загрузки", Eekr.current.warning)
                            EekrButton("Открыть расписание") { route.value = "schedule" }
                            if (day.nextDay == null && state.account != null) EekrButton("Найти ближайший учебный день", enabled = !state.busy) {
                                lifecycleScope.launch { dnevnik.refresh(date, horizon = 4) }
                            }
                        }
                    }
                    "changes" -> item {
                        if (data.changes.isNotEmpty()) EekrCard {
                            Text("Изменения", style = MaterialTheme.typography.titleMedium)
                            val change = data.changes.first()
                            Caption("${change.kinds.joinToString()} · ${(change.after ?: change.before)?.name.orEmpty()}", Eekr.current.warning)
                            EekrButton("История изменений") { route.value = "changes" }
                        }
                    }
                    "grades" -> item { GradeCarousel(state) }
                    "events" -> item { EventPreview(state) { route.value = "events" } }
                    "sync" -> item {
                        EekrCard {
                            Text("Синхронизация", style = MaterialTheme.typography.titleMedium)
                            SyncSection.entries.forEach { section -> Caption("${section.label} · ${data.section(section).status ?: "—"}") }
                            EekrButton("Настройки синхронизации") { route.value = "settings" }
                        }
                    }
                    "homework" -> item {
                        if (data.tasks.isNotEmpty()) EekrCard {
                            Text("Ближайшие задания", style = MaterialTheme.typography.titleMedium)
                            data.tasks.filter { it.id !in data.done }.take(3).forEach { Caption("${it.subject} · ${it.date}") }
                        }
                    }
                    else -> item { ExtraDashboardBlock(block, state, now, day) { route.value = it } }
                }
            }
            item {
                Caption(when {
                    state.demo -> "Демонстрационные данные"
                    state.manual -> "Локальное расписание"
                    data.lastSync == 0L -> "Синхронизация ещё не выполнена"
                    else -> (if (state.offline) "Кэш · " else "Обновлено · ") +
                        Instant.ofEpochMilli(data.lastSync).atZone(zone).format(DateTimeFormatter.ofPattern("dd.MM · HH:mm"))
                })
            }
        }
    }

    @Composable private fun ScheduleScreen(state: AppState) {
        val now = LocalDate.now(state.zoneId())
        var date by remember { mutableStateOf(now) }
        var scope by rememberSaveable { mutableStateOf("Сегодня") }
        var query by rememberSaveable { mutableStateOf("") }
        var filter by rememberSaveable { mutableStateOf("Все") }
        var selected by remember { mutableStateOf<Lesson?>(null) }
        var options by remember { mutableStateOf(false) }
        var newLesson by remember { mutableStateOf(false) }
        var editing by remember { mutableStateOf<Lesson?>(null) }
        val from = when (scope) {
            "Сегодня" -> now
            "Завтра" -> now.plusDays(1)
            "Неделя" -> monday(date)
            "Месяц" -> date.withDayOfMonth(1)
            else -> date
        }
        val end = when (scope) { "Неделя" -> from.plusDays(6); "Месяц" -> from.plusMonths(1).minusDays(1); else -> from }
        val rows = state.data.lessons.filter {
            it.date in from.toString()..end.toString() &&
                (query.isBlank() || listOf(it.name, it.teacher, it.room, it.topic.orEmpty()).any { text -> text.contains(query, true) }) &&
                (filter == "Все" || it.cancelled == (filter == "Отменённые"))
        }
        LaunchedEffect(from, scope, state.account?.cacheKey) {
            if (state.account != null) dnevnik.refresh(from, horizon = if (scope == "Месяц") 4 else 0)
        }
        Pages {
            item {
                Text("Расписание", style = MaterialTheme.typography.titleLarge)
                EekrButton("eekr Schedule · Настройки и преподаватели") { options = true }
                state.data.scheduleAppearance.weekLabel(from)?.let { Caption(it) }
                EekrMenu(scope, listOf("Сегодня", "Завтра", "Неделя", "Месяц", "Дата"), { it }) {
                    scope = it
                    if (it == "Сегодня") date = now
                    if (it == "Завтра") date = now.plusDays(1)
                    if (it == "Дата") pickDate(date) { chosen -> date = chosen }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (scope in listOf("Неделя", "Месяц")) {
                        IconButton({ date = if (scope == "Неделя") date.minusWeeks(1) else date.minusMonths(1) }) { Icon(Icons.Outlined.ChevronLeft, "Назад") }
                        IconButton({ date = if (scope == "Неделя") date.plusWeeks(1) else date.plusMonths(1) }) { Icon(Icons.Outlined.ChevronRight, "Вперёд") }
                    }
                    IconButton({ pickDate(date) { date = it; scope = "Дата" } }) { Icon(Icons.Outlined.DateRange, "Календарь") }
                    if (rows.isNotEmpty()) {
                        var sharing by remember { mutableStateOf(false) }
                        Box {
                            IconButton({ sharing = true }) { Icon(Icons.Outlined.Share, "Поделиться") }
                            DropdownMenu(sharing, { sharing = false }) {
                                DropdownMenuItem(text = { Text("Текстом") }, onClick = {
                                    sharing = false
                                    shareText(this@MainActivity, "Расписание", rows.joinToString("\n") {
                                        "${it.date} · №${it.number} · ${it.name} · ${it.details}${if (it.cancelled) " · Отм." else ""}"
                                    })
                                })
                                DropdownMenuItem(text = { Text("PDF") }, onClick = {
                                    sharing = false
                                    ScheduleExport.share(this@MainActivity, rows, pdf = true)
                                })
                                DropdownMenuItem(text = { Text("Передать в календарь (.ics)") }, onClick = {
                                    sharing = false
                                    ScheduleExport.shareCalendar(this@MainActivity, rows, state.zoneId())
                                })
                                DropdownMenuItem(text = { Text("Изображение") }, onClick = {
                                    sharing = false
                                    ScheduleExport.share(this@MainActivity, rows, pdf = false)
                                })
                            }
                        }
                    }
                }
                Caption(if (from == end) from.toString() else "$from — $end")
                EekrField(query, { query = it }, "Предмет, тема, преподаватель или кабинет")
                EekrMenu(filter, listOf("Все", "Действующие", "Отменённые"), { it }) { filter = it }
                if (state.manual) EekrButton("Добавить занятие", primary = true) { newLesson = true }
            }
            if (rows.isEmpty()) item {
                val loaded = state.account == null || generateSequence(monday(from)) { it.plusWeeks(1) }
                    .takeWhile { it <= end }.all { state.data.weeks.containsKey(it.toString()) }
                if (!loaded) {
                    EekrEmpty("Расписание не загружено", if (state.busy) "Получаем данные Дневник.ру" else "Не удалось подтвердить расписание на выбранный период.")
                    EekrButton("Повторить загрузку", enabled = !state.busy) { lifecycleScope.launch { dnevnik.refresh(from, force = true, horizon = if (scope == "Месяц") 4 else 0) } }
                } else EekrEmpty("Занятий не видно", "Проверь дату и фильтры.")
            }
            rows.groupBy(Lesson::date).forEach { (day, lessons) ->
                item { Caption(day, Eekr.current.accent) }
                items(lessons, key = { "$day-${it.id}" }) { lesson ->
                    LessonCard(lesson, if (state.prefs.pairs) "Пара" else "Урок", state.data.scheduleAppearance.colors[lesson.name]) { selected = lesson }
                }
            }
        }
        if (options) ScheduleOptionsDialog(state, date) { options = false }
        selected?.let { lesson ->
            var topic by remember(lesson.id) { mutableStateOf(lesson.topic) }
            LaunchedEffect(lesson.id) {
                if (topic == null) {
                    try { topic = dnevnik.loadTopic(lesson) }
                    catch (e: kotlinx.coroutines.CancellationException) { throw e }
                    catch (_: ApiFailure) {}
                }
            }
            var note by remember(lesson.id) { mutableStateOf(state.data.notes[lesson.id].orEmpty()) }
            EekrAlertDialog(onDismissRequest = { selected = null }, title = { Text(lesson.name) }, text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("${lesson.date} · №${lesson.number} · ${lesson.details}")
                    topic?.let { Caption("Тема занятия"); Text(it) }
                    EekrField(note, { note = it }, "Личная заметка", multiline = true)
                    if (!lesson.cancelled && lesson.start.isNotBlank() && lesson.end.isNotBlank())
                        EekrButton("Добавить в календарь") { calendar(lesson, state.zoneId()) }
                    if (state.manual) {
                        EekrButton("Изменить занятие") { editing = lesson; selected = null }
                        EekrButton(if (lesson.cancelled) "Восстановить" else "Отменить занятие") {
                            lifecycleScope.launch { saveLesson(lesson.copy(cancelled = !lesson.cancelled)); selected = null }
                        }
                    }
                }
            }, confirmButton = { TextButton({ lifecycleScope.launch {
                dnevnik.editData { it.copy(notes = if (note.isBlank()) it.notes - lesson.id else it.notes + (lesson.id to note.trim())) }
                selected = null
            } }) { Text("Сохранить") } }, dismissButton = { TextButton({ selected = null }) { Text("Закрыть") } })
        }
        if (newLesson || editing != null) {
            val initial = editing
            val eventDate = initial?.date?.let(LocalDate::parse) ?: date
            LessonEditor(eventDate, initial, { newLesson = false; editing = null }) { lesson ->
                lifecycleScope.launch { saveLesson(lesson); newLesson = false; editing = null }
            }
        }
    }

    private suspend fun saveLesson(lesson: Lesson) = dnevnik.editData { data ->
        val key = monday(LocalDate.parse(lesson.date)).toString()
        val previous = data.weeks[key]?.rows.orEmpty()
        val revised = (previous.filterNot { it.id == lesson.id } + lesson).sortedWith(lessonOrder)
        data.copy(weeks = data.weeks + (key to Week("manual", revised, 0)),
            changes = (differences(previous, revised, System.currentTimeMillis()) + data.changes).take(200))
    }

    @Composable private fun LessonEditor(date: LocalDate, original: Lesson?, close: () -> Unit, save: (Lesson) -> Unit) {
        var name by remember { mutableStateOf(original?.name.orEmpty()) }
        var start by remember { mutableStateOf(original?.start ?: "08:30") }
        var finish by remember { mutableStateOf(original?.end ?: "09:50") }
        var number by remember { mutableStateOf(original?.number?.toString() ?: "1") }
        var room by remember { mutableStateOf(original?.room.orEmpty()) }
        val valid = name.isNotBlank() && (number.toIntOrNull() ?: 0) > 0 &&
            runCatching { java.time.LocalTime.parse(start) < java.time.LocalTime.parse(finish) }.getOrDefault(false)
        EekrAlertDialog(onDismissRequest = close, title = { Text("Занятие · $date") }, text = {
            Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                EekrField(name, { name = it }, "Предмет")
                EekrField(number, { number = it }, "Номер")
                EekrField(start, { start = it }, "Начало (ЧЧ:ММ)")
                EekrField(finish, { finish = it }, "Окончание (ЧЧ:ММ)")
                EekrField(room, { room = it }, "Кабинет")
            }
        }, confirmButton = { TextButton({
            save(Lesson(original?.id ?: manualId(), date.toString(), number.toInt(), name.trim(), start, finish, room.trim(),
                teacher = original?.teacher.orEmpty(), cancelled = original?.cancelled ?: false))
        }, enabled = valid) { Text("Сохранить") } }, dismissButton = { TextButton(close) { Text("Отмена") } })
    }

    private fun pickDate(date: LocalDate, result: (LocalDate) -> Unit) {
        DatePickerDialog(this, { _, year, month, day -> result(LocalDate.of(year, month + 1, day)) },
            date.year, date.monthValue - 1, date.dayOfMonth).show()
    }

    private fun calendar(lesson: Lesson, zone: ZoneId) {
        val start = lesson.startAt(zone) ?: return
        val end = lesson.endAt(zone) ?: return
        val intent = Intent(Intent.ACTION_INSERT, android.provider.CalendarContract.Events.CONTENT_URI)
            .putExtra(android.provider.CalendarContract.Events.TITLE, lesson.name)
            .putExtra(android.provider.CalendarContract.Events.EVENT_LOCATION, lesson.room)
            .putExtra(android.provider.CalendarContract.EXTRA_EVENT_BEGIN_TIME, start.toEpochMilli())
            .putExtra(android.provider.CalendarContract.EXTRA_EVENT_END_TIME, end.toEpochMilli())
        runCatching { startActivity(intent) }.onFailure {
            android.widget.Toast.makeText(this, "На устройстве нет приложения календаря", android.widget.Toast.LENGTH_SHORT).show()
        }
    }

    @Composable private fun SettingsScreen(state: AppState) {
        var linking by rememberSaveable { mutableStateOf(false) }
        var zone by remember(state.prefs.zone) { mutableStateOf(state.prefs.zone) }
        var diagnostic by remember { mutableStateOf(false) }
        var order by remember { mutableStateOf(false) }
        var signOut by remember { mutableStateOf(false) }
        var import by remember { mutableStateOf(false) }
        var vault by remember { mutableStateOf(false) }
        var updates by remember { mutableStateOf(false) }
        var whatsNew by remember { mutableStateOf(false) }
        var widgetPreview by remember { mutableStateOf(false) }
        var customAccent by remember(state.prefs.accent) { mutableStateOf(state.prefs.accent) }
        var input by remember { mutableStateOf("") }
        var error by remember { mutableStateOf("") }
        val prefs = state.prefs
        val themes = remember { EekrThemes.names(this@MainActivity) }
        fun change(edit: (Preferences) -> Preferences) { lifecycleScope.launch { dnevnik.updatePrefs(edit) } }
        Pages {
            item { Text("Настройки", style = MaterialTheme.typography.titleLarge) }
            item {
                EekrCard {
                    Text("Аккаунты", style = MaterialTheme.typography.titleMedium)
                    state.account?.let { account ->
                        Text(account.name)
                        EekrMenu(account.groups.firstOrNull { it.id == account.groupId }?.name ?: "Учебная группа", account.groups, Group::name) {
                            lifecycleScope.launch { dnevnik.select(it.id); dnevnik.refresh(force = true) }
                        }
                        EekrMenu(account.schools.firstOrNull { it.id == account.schoolId }?.name ?: "Учебное заведение", account.schools, Institution::name) { school ->
                            val group = account.groups.firstOrNull { it.schoolId == school.id }?.id ?: account.groupId
                            lifecycleScope.launch { dnevnik.select(group, school.id); dnevnik.refresh(force = true) }
                        }
                        EekrButton("Повторная авторизация") { linking = !linking }
                        EekrButton("Удалить аккаунт с устройства") { signOut = true }
                    }
                    state.accounts.filterNot { it.id == state.account?.id }.forEach { a ->
                        EekrButton(a.name) { lifecycleScope.launch { dnevnik.activate(a.id); dnevnik.refresh() } }
                    }
                    if (state.account == null) {
                        EekrButton(if (linking) "Свернуть вход" else "Подключить аккаунт") { linking = !linking }
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            EekrButton("Демо") { lifecycleScope.launch { dnevnik.activate("demo"); route.value = "home" } }
                            EekrButton("Ручной режим") { lifecycleScope.launch { dnevnik.activate("manual"); route.value = "schedule" } }
                        }
                    }
                }
            }
            if (linking) item { ConnectCard(state) }
            item {
                EekrCard {
                    Text("Оформление и время", style = MaterialTheme.typography.titleMedium)
                    EekrMenu(if (prefs.theme == "System") "Системная" else prefs.theme, themes, { if (it == "System") "Системная" else it }) { theme -> change { it.copy(theme = theme) } }
                    AlternateAppIconMenu()
                    val accents = linkedMapOf("Цвет темы" to "", "Зелёный" to "B4CE96", "Красный" to "FF8886", "Синий" to "9DBBFF")
                    EekrMenu(accents.entries.find { it.value == prefs.accent }?.key ?: "Свой акцент", accents.keys.toList(), { it }) { name ->
                        change { it.copy(accent = accents.getValue(name)) }
                    }
                    EekrField(customAccent, { customAccent = it.trim().removePrefix("#").uppercase().take(6) }, "Свой цвет · HEX RRGGBB")
                    EekrButton("Применить цвет", enabled = customAccent.matches(Regex("[0-9A-Fa-f]{6}"))) { change { it.copy(accent = customAccent) } }
                    EekrCard {
                        Caption("Предпросмотр палитры")
                        Text("Твой учебный день", style = MaterialTheme.typography.titleMedium)
                        Text("Акцентный цвет", color = Eekr.current.accent)
                        Surface(color = Eekr.current.accent, shape = androidx.compose.foundation.shape.RoundedCornerShape(16.dp)) {
                            Text("Основное действие", Modifier.padding(12.dp), color = MaterialTheme.colorScheme.onPrimary)
                        }
                    }
                    Caption("Непрозрачность панелей · " + (prefs.opacity * 100).toInt() + "%")
                    EekrSlider(prefs.opacity, { opacity -> change { it.copy(opacity = opacity) } }, valueRange = .45f..1f)
                    EekrToggle("Компактный интерфейс", prefs.compact) { value -> change { it.copy(compact = value) } }
                    EekrToggle("Тактильный отклик", prefs.haptics) { value -> change { it.copy(haptics = value) } }
                    EekrToggle("Называть занятия парами", prefs.pairs) { value -> change { it.copy(pairs = value) } }
                    EekrField(zone, { zone = it }, "Часовой пояс · Asia/Omsk")
                    if (prefs.zone.isBlank()) Caption("Для расписания · ${state.zoneId().id}")
                    EekrButton("Применить часовой пояс") {
                        if (zone.isBlank() || zone in ZoneId.getAvailableZoneIds()) {
                            error = ""
                            lifecycleScope.launch { dnevnik.updatePrefs { it.copy(zone = zone) }; dnevnik.refresh() }
                        } else error = "Проверь название пояса"
                    }
                    if (error.isNotBlank()) Caption(error, Eekr.current.error)
                    EekrButton("Блоки главной") { order = !order }
                    if (order) {
                        val densities = linkedMapOf("system" to "Как в интерфейсе", "compact" to "Компактный", "standard" to "Стандартный", "expanded" to "Расширенный")
                        EekrMenu("Плотность · " + (densities[prefs.dashboardDensity] ?: "Стандартный"), densities.keys.toList(), { densities.getValue(it) }) { density -> change { it.copy(dashboardDensity = density) } }
                        DashboardOrder(prefs) { list -> change { it.copy(dashboard = list) } }
                        EekrButton("Предпросмотр на главной") { route.value = "home" }
                    }
                }
            }
            item { GlassSettings(prefs, ::change) }
            item { AcademicSettings(prefs, ::change, { route.value = "events" }) { enableNotifications(); Notifications.notice(this@MainActivity, 991, "eekrDnevnik", "Проверка уведомлений", "settings") } }
            item { SyncSettings(state, ::change) }
            item {
                EekrCard {
                    Text("Уведомления и защита", style = MaterialTheme.typography.titleMedium)
                    EekrToggle("Напоминания об учебе", prefs.notifications) { value ->
                        if (value) enableNotifications()
                        change { it.copy(notifications = value) }
                    }
                    EekrToggle("Тихий режим", prefs.quiet) { value -> change { it.copy(quiet = value) } }
                    EekrMenu("За ${prefs.leadMinutes} мин", listOf(1, 5, 10, 15, 30, 60), { "$it мин" }) { value ->
                        change { it.copy(leadMinutes = value) }
                    }
                    if (Build.VERSION.SDK_INT >= 30 &&
                        BiometricManager.from(this@MainActivity).canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG or
                            BiometricManager.Authenticators.DEVICE_CREDENTIAL) == BiometricManager.BIOMETRIC_SUCCESS)
                        EekrToggle("Биометрия или код устройства", prefs.biometric) { value ->
                            askBiometric { unlocked.value = true; change { it.copy(biometric = value) } }
                        }
                    EekrButton("Показать таймер в уведомлении") { enableNotifications(); Notifications.startLive(this@MainActivity, state) }
                    EekrButton("Остановить таймер") { Notifications.stopLive(this@MainActivity) }
                }
            }
            item {
                EekrCard {
                    Text("Система", style = MaterialTheme.typography.titleMedium)
                    Caption("Виджет добавляется из меню домашнего экрана. Удерживай eekrDnevnik и выбери размер и раздел.")
                    EekrButton("Предпросмотр виджетов") { widgetPreview = true }
                    EekrButton("Центр изменений") { route.value = "changes" }
                    EekrButton("Диагностика") { diagnostic = !diagnostic }
                    if (diagnostic) {
                        DiagnosticsCard(state)
                        Text("eekrDnevnik ${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE}) · API v2",
                            fontFamily = EekrMono.current)
                        state.diagnostic.takeLast(12).reversed().forEach { item ->
                            Caption("${item.method} · ${item.status} · ${item.durationMs} мс")
                        }
                        EekrButton("Экспорт отчёта") { shareText(this@MainActivity, "Диагностика", dnevnik.diagnosticsJson()) }
                    }
                    EekrButton("eekr Vault · Резервная копия") { vault = true }
                    EekrButton("Экспорт настроек") { shareText(this@MainActivity, "Настройки", dnevnik.preferencesJson()) }
                    EekrButton("Импорт настроек") { import = true }
                    EekrButton("Что нового") { whatsNew = true }
                    EekrButton("Обновления") { updates = true }
                    Caption("eekrDnevnik ${BuildConfig.VERSION_NAME} · Неофициальный клиент")
                }
            }
        }
        if (vault) VaultDialog(state) { vault = false }
        if (updates) ReleaseDialog { updates = false }
        if (whatsNew) WhatsNewDialog { whatsNew = false }
        if (widgetPreview) WidgetPreviewDialog(state) { widgetPreview = false }
        if (signOut) EekrAlertDialog(onDismissRequest = { signOut = false }, title = { Text("Удалить аккаунт с устройства?") },
            text = { Text("Токен, кэш, история и локальные заметки этого аккаунта будут удалены.") },
            confirmButton = { TextButton({
                signOut = false
                state.account?.let { a -> lifecycleScope.launch { dnevnik.signOut(a.id) } }
            }) { Text("Удалить") } }, dismissButton = { TextButton({ signOut = false }) { Text("Закрыть") } })
        if (import) EekrAlertDialog(onDismissRequest = { import = false }, title = { Text("Импорт настроек") },
            text = { EekrField(input, { input = it }, "JSON настроек", multiline = true) },
            confirmButton = { TextButton({ lifecycleScope.launch {
                if (dnevnik.importPreferences(input)) { import = false; input = ""; error = "" }
                else error = "Формат настроек не поддерживается"
            } }) { Text("Импортировать") } }, dismissButton = { TextButton({ import = false }) { Text("Закрыть") } })
    }
}

data class Destination(val id: String, val title: String, val icon: ImageVector)
val destinations = listOf(Destination("home", "Главная", Icons.Outlined.Home),
    Destination("schedule", "Расписание", Icons.Outlined.CalendarToday),
    Destination("grades", "Оценки", Icons.Outlined.BarChart), Destination("homework", "Задания", Icons.Outlined.Checklist),
    Destination("settings", "Настройки", Icons.Outlined.Settings))

val LocalNavSpace = compositionLocalOf { 0.dp }

@Composable fun Pages(content: androidx.compose.foundation.lazy.LazyListScope.() -> Unit) {
    val p = Eekr.current
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = p.inset.dp, end = p.inset.dp, top = p.spacing.dp, bottom = p.spacing.dp + LocalNavSpace.current),
        verticalArrangement = Arrangement.spacedBy(p.spacing.dp), content = content)
}

@Composable fun LessonCard(lesson: Lesson, terminology: String, color: String? = null, click: () -> Unit = {}) {
    EekrCard(Modifier.clickable(onClick = click)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            color?.let {
                Surface(Modifier.size(9.dp), shape = androidx.compose.foundation.shape.CircleShape,
                    color = androidx.compose.ui.graphics.Color(android.graphics.Color.parseColor("#$it"))) {}
            }
            Caption("$terminology ${lesson.number}", Eekr.current.accent)
            if (lesson.cancelled) Caption("Отм.", Eekr.current.error)
        }
        Text(lesson.name, color = if (lesson.cancelled) Eekr.current.error else Eekr.current.text)
        if (lesson.details.isNotBlank()) Caption(lesson.details)
    }
}

@Composable fun ChangesScreen(changes: List<Change>) {
    Pages {
        item { Text("Изменения расписания", style = MaterialTheme.typography.titleLarge) }
        if (changes.isEmpty()) item { EekrEmpty("Изменений пока нет", "История сравнивает успешные загрузки одной недели.") }
        items(changes) { value ->
            EekrCard {
                Text(value.kinds.joinToString(" · "), color = Eekr.current.warning)
                value.before?.let { Caption("Было · ${it.date} · №${it.number} · ${it.name} · ${it.details}") }
                value.after?.let { Text("Стало · ${it.date} · №${it.number} · ${it.name} · ${it.details}") }
            }
        }
    }
}

internal fun formatAverage(value: Double) = "%.2f".format(Locale.forLanguageTag("ru"), value)

@Composable fun DashboardOrder(prefs: Preferences, change: (List<String>) -> Unit) {
    val keys = dashboardBlockLabels
    val rowHeight = with(LocalDensity.current) { 56.dp.toPx() }
    (prefs.dashboard.filter { it in keys } + keys.keys.filterNot(prefs.dashboard::contains)).forEach { key ->
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (key in prefs.dashboard) {
                Icon(Icons.Outlined.DragHandle, contentDescription = "Перетащить блок", modifier = Modifier.size(24.dp)
                    .pointerInput(prefs.dashboard, key) {
                        var distance = 0f
                        detectDragGesturesAfterLongPress(onDragStart = { distance = 0f }, onDragEnd = {
                            val from = prefs.dashboard.indexOf(key)
                            val to = (from + (distance / rowHeight).toInt()).coerceIn(0, prefs.dashboard.lastIndex)
                            if (from >= 0 && to != from) {
                                val values = prefs.dashboard.toMutableList()
                                values.add(to, values.removeAt(from))
                                change(values)
                            }
                        }) { pointer, drag -> pointer.consume(); distance += drag.y }
                    })
            }
            Checkbox(key in prefs.dashboard, { active -> change(if (active) prefs.dashboard + key else prefs.dashboard - key) })
            Text(keys.getValue(key), Modifier.weight(1f))
            val index = prefs.dashboard.indexOf(key)
            if (index >= 0 && index < prefs.dashboard.lastIndex) IconButton({
                val values = prefs.dashboard.toMutableList()
                java.util.Collections.swap(values, index, index + 1)
                change(values)
            }) { Icon(Icons.Outlined.KeyboardArrowDown, "Опустить блок") }
            if (index > 0) IconButton({
                val values = prefs.dashboard.toMutableList()
                java.util.Collections.swap(values, index, index - 1)
                change(values)
            }) { Icon(Icons.Outlined.KeyboardArrowUp, "Поднять блок") }
        }
    }
    EekrButton("Стандартное расположение") { change(standardDashboard) }
}
