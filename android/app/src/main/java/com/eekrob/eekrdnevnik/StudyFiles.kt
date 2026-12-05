package com.eekrob.eekrdnevnik

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import kotlinx.coroutines.*
import java.io.File
import java.io.InputStream
import java.net.URL
import java.security.MessageDigest
import java.util.UUID
import javax.net.ssl.HttpsURLConnection

object StudyFiles {
    private const val LIMIT = 100L * 1024 * 1024
    fun folder(context: Context, owner: String): File {
        val key = MessageDigest.getInstance("SHA-256").digest(owner.toByteArray()).joinToString("") { "%02x".format(it) }
        return File(context.filesDir, "study-files/$key")
    }
    fun list(context: Context, owner: String): List<File> = folder(context, owner).listFiles().orEmpty()
        .filter { it.isDirectory }.flatMap { it.listFiles().orEmpty().filter(File::isFile) }
        .filterNot { it.name.startsWith(".") }.sortedBy { it.name.lowercase() }

    private suspend fun save(context: Context, owner: String, name: String, stream: InputStream, size: Long = -1, progress: (Float) -> Unit = {}): File {
        val clean = name.map { if (it in "/\\:" || it.isISOControl()) '_' else it }.joinToString("").trim().take(150)
        val dir = File(folder(context, owner), UUID.randomUUID().toString())
        check(dir.mkdirs()) { "Не удалось создать папку" }
        val target = File(dir, clean.takeUnless { it.isBlank() || it == "." || it == ".." } ?: "Вложение")
        val temporary = File(dir, ".partial")
        try {
            temporary.outputStream().use { output ->
                val buffer = ByteArray(64 * 1024)
                var total = 0L
                var lastProgress = 0f
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val n = stream.read(buffer)
                    if (n < 0) break
                    total += n
                    check(total <= LIMIT) { "Файл больше 100 МБ" }
                    output.write(buffer, 0, n)
                    if (size > 0) {
                        val fraction = (total.toFloat() / size).coerceIn(0f, 1f)
                        if (fraction - lastProgress >= .02f) { lastProgress = fraction; progress(fraction) }
                    }
                }
            }
            currentCoroutineContext().ensureActive()
            check(temporary.renameTo(target)) { "Не удалось сохранить файл" }
            return target
        } catch (e: Exception) { dir.deleteRecursively(); throw e }
    }

    suspend fun download(context: Context, owner: String, attachment: Attachment, progress: (Float) -> Unit): File = withContext(Dispatchers.IO) {
        check(attachment.downloadAvailable) { "Открой файл в браузере" }
        var url = URL(attachment.url)
        repeat(6) {
            check(url.protocol == "https" && url.host.isNotBlank() && url.userInfo == null) { "Некорректная ссылка" }
            val connection = url.openConnection() as HttpsURLConnection
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 15_000
            connection.readTimeout = 30_000
            connection.useCaches = false
            try {
                val status = connection.responseCode
                if (status in 300..399) {
                    val location = connection.getHeaderField("Location") ?: error("Файл недоступен")
                    url = URL(url, location)
                } else {
                    check(status in 200..299) { "Файл недоступен для скачивания" }
                    check(connection.contentType?.substringBefore(';')?.trim()?.lowercase() != "text/html") { "Вместо файла получена веб-страница" }
                    check(connection.contentLengthLong <= LIMIT) { "Файл больше 100 МБ" }
                    return@withContext connection.inputStream.use { save(context, owner, attachment.name, it, connection.contentLengthLong, progress) }
                }
            } finally { connection.disconnect() }
        }
        error("Слишком много перенаправлений")
    }
    suspend fun importFile(context: Context, owner: String, uri: Uri): File = withContext(Dispatchers.IO) {
        val name = context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: "Документ"
        val stream = context.contentResolver.openInputStream(uri) ?: error("Не удалось открыть документ")
        stream.use { save(context, owner, name, it) }
    }
    fun open(context: Context, file: File, share: Boolean = false): Boolean = runCatching {
        val uri = FileProvider.getUriForFile(context, context.packageName + ".export", file)
        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "application/octet-stream"
        val intent = if (share) Intent(Intent.ACTION_SEND).setType(type).putExtra(Intent.EXTRA_STREAM, uri)
                     else Intent(Intent.ACTION_VIEW).setDataAndType(uri, type)
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(Intent.createChooser(intent, if (share) "Поделиться файлом" else "Открыть файл"))
        true
    }.getOrDefault(false)
}

class StudyDownloads(private val context: Context) {
    data class Transfer(val owner: String, val attachment: Attachment, val state: Status)
    sealed interface Status {
        data class Running(val progress: Float? = null) : Status
        data class Saved(val file: File) : Status
        data object Failed : Status
        data object Cancelled : Status
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val jobs = mutableMapOf<Pair<String, String>, Job>()
    private val values = kotlinx.coroutines.flow.MutableStateFlow<List<Transfer>>(emptyList())
    val transfers: kotlinx.coroutines.flow.StateFlow<List<Transfer>> = values

    fun start(owner: String, attachment: Attachment) {
        val key = owner to attachment.url
        if (jobs[key]?.isActive == true) return
        fun update(status: Status) {
            val transfer = Transfer(owner, attachment, status)
            val rows = values.value
            values.value = if (rows.any { it.owner to it.attachment.url == key })
                rows.map { if (it.owner to it.attachment.url == key) transfer else it }
            else listOf(transfer) + rows
        }
        update(Status.Running())
        jobs[key] = scope.launch(start = CoroutineStart.LAZY) {
            try {
                val file = StudyFiles.download(context, owner, attachment) { fraction ->
                    scope.launch { if (jobs[key]?.isActive == true && values.value.any { it.owner to it.attachment.url == key && it.state is Status.Running }) update(Status.Running(fraction)) }
                }
                update(Status.Saved(file))
            } catch (e: CancellationException) {
                update(Status.Cancelled)
                throw e
            } catch (_: Exception) {
                update(Status.Failed)
            } finally { jobs.remove(key) }
        }
        jobs[key]?.start()
    }

    fun cancel(owner: String, attachment: Attachment) { jobs[owner to attachment.url]?.cancel() }

    suspend fun clear(owner: String) = withContext(Dispatchers.Main.immediate) {
        val targets = jobs.filterKeys { it.first == owner }.values.toList()
        targets.forEach { it.cancel() }
        targets.joinAll()
        values.value = values.value.filterNot { it.owner == owner }
    }
}

@Composable fun StudyAttachmentRow(file: Attachment, owner: String, downloads: StudyDownloads, browser: Boolean = true) {
    val context = LocalContext.current
    val transfers by downloads.transfers.collectAsState()
    val current = transfers.firstOrNull { it.owner == owner && it.attachment.url == file.url }?.state
    var preview by remember(file.url, owner) { mutableStateOf<File?>(null) }
    var message by remember(file.url, owner) { mutableStateOf("") }
    Text(file.name)
    if (file.downloadAvailable) when (current) {
        is StudyDownloads.Status.Running -> {
            val fraction = current.progress
            if (fraction != null) LinearProgressIndicator(progress = { fraction }, modifier = Modifier.fillMaxWidth())
            else LinearProgressIndicator(Modifier.fillMaxWidth())
            EekrButton("Отменить") { downloads.cancel(owner, file) }
        }
        is StudyDownloads.Status.Saved -> {
            if (current.file.isFile) {
                EekrButton("Открыть файл") { preview = current.file }
                EekrButton("Поделиться") { if (!StudyFiles.open(context, current.file, true)) message = "Не удалось поделиться файлом" }
            } else EekrButton("Скачать") { downloads.start(owner, file) }
        }
        else -> {
            if (current is StudyDownloads.Status.Failed) Caption("Не удалось скачать файл", Eekr.current.error)
            EekrButton(if (current == null) "Скачать" else "Повторить") { downloads.start(owner, file) }
        }
    }
    if (browser) EekrButton("Открыть в браузере") {
        val uri = Uri.parse(file.browserUrl ?: file.url)
        if (uri.scheme == "https") runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, uri)) }
    }
    if (message.isNotBlank()) Caption(message, Eekr.current.error)
    preview?.let { StudyFilePreview(it) { preview = null } }
}

@Composable fun StudyFilesDialog(owner: String, downloads: StudyDownloads, close: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val transfers by downloads.transfers.collectAsState()
    var preview by remember(owner) { mutableStateOf<File?>(null) }
    var files by remember(owner) { mutableStateOf(StudyFiles.list(context, owner)) }
    var query by remember { mutableStateOf("") }
    var message by remember { mutableStateOf("") }
    var importing by remember { mutableStateOf(false) }
    val completed = transfers.filter { it.owner == owner && it.state is StudyDownloads.Status.Saved }
    LaunchedEffect(owner, completed) { files = withContext(Dispatchers.IO) { StudyFiles.list(context, owner) } }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNotEmpty()) scope.launch {
            importing = true
            try {
                uris.forEach { StudyFiles.importFile(context, owner, it) }
                message = ""
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { message = "Не удалось импортировать один из файлов" }
            finally { importing = false; files = StudyFiles.list(context, owner) }
        }
    }
    AlertDialog(onDismissRequest = close, title = { Text("eekr Files") }, text = {
        LazyColumn(Modifier.heightIn(max = 480.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            item {
                EekrField(query, { query = it }, "Поиск по названию")
                EekrButton("Добавить файл", enabled = !importing) { picker.launch(arrayOf("*/*")) }
                if (importing) LinearProgressIndicator(Modifier.fillMaxWidth())
                if (message.isNotBlank()) Caption(message, Eekr.current.error)
                if (files.isEmpty()) Caption("Скачай вложение из задания или добавь свой документ.")
            }
            val downloading = transfers.filter { it.owner == owner }
            if (downloading.isNotEmpty()) item { Caption("Загрузки", Eekr.current.accent) }
            items(downloading, key = { it.attachment.url }) { transfer ->
                EekrCard { StudyAttachmentRow(transfer.attachment, owner, downloads, browser = false) }
            }
            val visible = files.filter { it.name.contains(query.trim(), true) }
            if (files.isNotEmpty() && visible.isEmpty()) item { Caption("Ничего не найдено") }
            items(visible, key = { it.path }) { file ->
                EekrCard {
                    Text(file.name)
                    Caption(android.text.format.Formatter.formatFileSize(context, file.length()))
                    EekrButton("Открыть") { preview = file }
                    EekrButton("Поделиться") { if (!StudyFiles.open(context, file, true)) message = "Не удалось поделиться файлом" }
                    TextButton(onClick = { if (file.parentFile?.deleteRecursively() != true) message = "Не удалось удалить файл"; files = StudyFiles.list(context, owner) }) {
                        Text("Удалить", color = Eekr.current.error)
                    }
                }
            }
        }
    }, confirmButton = { TextButton(close) { Text("Готово") } })
    preview?.let { StudyFilePreview(it) { preview = null } }
}
