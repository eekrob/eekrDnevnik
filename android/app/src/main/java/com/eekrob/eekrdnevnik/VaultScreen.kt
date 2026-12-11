package com.eekrob.eekrdnevnik

import android.content.Intent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
fun VaultDialog(state: AppState, close: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var password by remember { mutableStateOf("") }
    var encoded by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    var includeFiles by remember { mutableStateOf(false) }
    val owner = state.account?.cacheKey ?: if (state.manual) "manual" else null
    val open = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) scope.launch {
            busy = true
            try {
                encoded = withContext(Dispatchers.IO) {
                    context.contentResolver.openInputStream(uri)?.use { input ->
                        val output = java.io.ByteArrayOutputStream()
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            require(output.size() + count <= 32 * 1024 * 1024)
                            output.write(buffer, 0, count)
                        }
                        output.toByteArray().toString(Charsets.UTF_8)
                    } ?: error("No file")
                }
                message = "Файл выбран"
            } catch (e: kotlinx.coroutines.CancellationException) { throw e }
            catch (_: Exception) { message = "Не удалось прочитать копию" }
            finally { busy = false }
        }
    }
    val valid = password.toByteArray().size in 12..1024
    EekrAlertDialog(onDismissRequest = close, title = { Text("eekr Vault") }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Caption("Конспекты, цели, карточки, напоминания и локальные задания. Без токенов, профиля и удалённого журнала.")
            Caption("AES-GCM · пароль копии. Существующие локальные записи при импорте сохраняются.")
            EekrToggle("Включить файлы библиотеки (до 8 МБ)", includeFiles) { includeFiles = it }
            EekrField(password, { password = it }, "Пароль копии (от 12 байт)", secure = true)
            EekrButton("Создать зашифрованную копию", enabled = valid && !busy && !state.demo) {
                val snapshot = state.data
                val fileOwner = state.account?.id ?: "manual"
                val copyFiles = includeFiles
                val secret = password
                scope.launch {
                    busy = true
                    try {
                        val files = if (copyFiles) StudyFiles.backupFiles(context, fileOwner) else null
                        val text = withContext(Dispatchers.Default) { StudyBackup.seal(PortableStudy(snapshot, files), secret) }
                        val active = context.dnevnik.state.value
                        if ((active.account?.cacheKey ?: if (active.manual) "manual" else null) != owner) { message = "Аккаунт изменился"; return@launch }
                        val file = withContext(Dispatchers.IO) {
                            val dir = context.cacheDir.resolve("schedule").apply { mkdirs() }
                            dir.resolve("eekr-backup-${java.util.UUID.randomUUID()}.json").apply { writeText(text) }
                        }
                        val uri = FileProvider.getUriForFile(context, context.packageName + ".export", file)
                        context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("application/json").putExtra(Intent.EXTRA_STREAM, uri)
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), "Резервная копия"))
                        message = "Копия готова"
                    } catch (e: kotlinx.coroutines.CancellationException) { throw e }
                    catch (_: Exception) { message = "Не удалось создать копию. Проверь размер данных и лимит файлов 8 МБ." }
                    finally { busy = false }
                }
            }
            EekrButton("Выбрать файл копии", enabled = !busy) { open.launch(arrayOf("application/json", "application/octet-stream", "text/plain")) }
            EekrButton("Импортировать в текущий аккаунт", enabled = valid && encoded.isNotEmpty() && !busy && !state.demo) {
                val secret = password
                val input = encoded
                scope.launch {
                    busy = true
                    try {
                        val data = withContext(Dispatchers.Default) { StudyBackup.open(input, secret) }
                        val current = context.dnevnik.state.value
                        if ((current.account?.cacheKey ?: if (current.manual) "manual" else null) != owner || current.manual != state.manual) { message = "Аккаунт изменился"; return@launch }
                        for (file in data.files.orEmpty()) {
                            val active = context.dnevnik.state.value
                            if ((active.account?.cacheKey ?: if (active.manual) "manual" else null) != owner) { message = "Аккаунт изменился, импорт остановлен"; return@launch }
                            StudyFiles.restoreFile(context, state.account?.id ?: "manual", file)
                        }
                        context.dnevnik.editData(owner) { data.merge(it) }
                        password = ""; encoded = ""; message = "Локальные данные объединены · файлов: " + data.files.orEmpty().size
                    } catch (e: kotlinx.coroutines.CancellationException) { throw e }
                    catch (_: Exception) { message = "Неверный пароль или повреждённая копия" }
                    finally { busy = false }
                }
            }
            if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
            if (message.isNotEmpty()) Caption(message)
        }
    }, confirmButton = { TextButton(close) { Text("Готово") } })
}
