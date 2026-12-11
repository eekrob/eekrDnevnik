package com.eekrob.eekrdnevnik

import androidx.compose.runtime.*
import androidx.compose.material3.Text
import androidx.compose.ui.platform.LocalContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
fun DiagnosticsCard(state: AppState) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var background by remember { mutableStateOf("Проверяется…") }
    var message by remember { mutableStateOf("") }
    var files by remember { mutableLongStateOf(0L) }
    val glass = LocalGlassLevel.current
    LaunchedEffect(state.prefs.syncMode, state.account?.cacheKey) {
        background = Notifications.backgroundStatus(context)
        files = withContext(Dispatchers.IO) { StudyFiles.list(context, state.account?.id ?: if (state.manual) "manual" else "demo").sumOf { it.length() } }
    }
    Caption("Android API " + android.os.Build.VERSION.SDK_INT)
    Caption("Авторизация · " + if (state.account != null) "подключено" else "нет аккаунта")
    Caption("Хранилище · " + android.text.format.Formatter.formatFileSize(context, files))
    Caption("Фоновая задача · $background")
    Caption("Графика · " + glass.name)
    Caption("Уведомления · " + if (androidx.core.app.NotificationManagerCompat.from(context).areNotificationsEnabled()) "разрешены" else "запрещены")
    EekrButton("Проверить API", enabled = state.account != null && !state.busy) { scope.launch { context.dnevnik.refresh(force = true) } }
    EekrButton("Проверить хранилище") {
        scope.launch {
            message = withContext(Dispatchers.IO) {
                runCatching {
                    val file = java.io.File.createTempFile("eekr-check-", ".tmp", context.cacheDir)
                    try { file.writeText("check"); check(file.readText() == "check"); "Хранилище доступно" }
                    finally { file.delete() }
                }.getOrDefault("Ошибка хранилища")
            }
        }
    }
    EekrButton("Очистить устаревшие временные файлы") {
        scope.launch {
            val removed = withContext(Dispatchers.IO) {
                context.cacheDir.resolve("schedule").listFiles().orEmpty().count {
                    it.isFile && System.currentTimeMillis() - it.lastModified() > 86_400_000L && it.delete()
                }
            }
            message = "Удалено временных файлов: $removed"
        }
    }
    EekrButton("Экспорт подробной диагностики") { shareText(context, "Диагностика", context.dnevnik.diagnosticsJson(background)) }
    if (message.isNotEmpty()) Text(message)
}
