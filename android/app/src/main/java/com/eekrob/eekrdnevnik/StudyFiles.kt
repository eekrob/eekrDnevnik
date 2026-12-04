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

    private suspend fun save(context: Context, owner: String, name: String, stream: InputStream): File {
        val clean = name.map { if (it in "/\\:" || it.isISOControl()) '_' else it }.joinToString("").trim().take(150)
        val dir = File(folder(context, owner), UUID.randomUUID().toString())
        check(dir.mkdirs()) { "Не удалось создать папку" }
        val target = File(dir, clean.takeUnless { it.isBlank() || it == "." || it == ".." } ?: "Вложение")
        val temporary = File(dir, ".partial")
        try {
            temporary.outputStream().use { output ->
                val buffer = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val n = stream.read(buffer)
                    if (n < 0) break
                    total += n
                    check(total <= LIMIT) { "Файл больше 100 МБ" }
                    output.write(buffer, 0, n)
                }
            }
            currentCoroutineContext().ensureActive()
            check(temporary.renameTo(target)) { "Не удалось сохранить файл" }
            return target
        } catch (e: Exception) { dir.deleteRecursively(); throw e }
    }

    suspend fun download(context: Context, owner: String, attachment: Attachment): File = withContext(Dispatchers.IO) {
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
                    return@withContext connection.inputStream.use { save(context, owner, attachment.name, it) }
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

@Composable fun StudyAttachmentRow(file: Attachment, owner: String) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var job by remember(file.url, owner) { mutableStateOf<Job?>(null) }
    var busy by remember(file.url, owner) { mutableStateOf(false) }
    var saved by remember(file.url, owner) { mutableStateOf<File?>(null) }
    var message by remember(file.url, owner) { mutableStateOf("") }
    Text(file.name)
    if (busy) {
        LinearProgressIndicator(Modifier.fillMaxWidth())
        EekrButton("Отменить") { job?.cancel() }
    } else if (saved != null) {
        EekrButton("Открыть файл") { saved?.let { if (!StudyFiles.open(context, it)) message = "Нет приложения для открытия файла" } }
        EekrButton("Поделиться") { saved?.let { if (!StudyFiles.open(context, it, true)) message = "Не удалось поделиться файлом" } }
    } else EekrButton("Скачать") {
        busy = true; message = ""
        job = scope.launch {
            try { saved = StudyFiles.download(context, owner, file) }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) { message = "Не удалось скачать файл. Попробуй открыть в браузере." }
            finally { busy = false }
        }
    }
    EekrButton("Открыть в браузере") {
        if (Uri.parse(file.url).scheme == "https") runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(file.url))) }
    }
    if (message.isNotBlank()) Caption(message, Eekr.current.error)
}

@Composable fun StudyFilesDialog(owner: String, close: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var files by remember(owner) { mutableStateOf(StudyFiles.list(context, owner)) }
    var query by remember { mutableStateOf("") }
    var message by remember { mutableStateOf("") }
    var importing by remember { mutableStateOf(false) }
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
            items(files.filter { it.name.contains(query, true) }, key = { it.path }) { file ->
                EekrCard {
                    Text(file.name)
                    Caption(android.text.format.Formatter.formatFileSize(context, file.length()))
                    EekrButton("Открыть") { if (!StudyFiles.open(context, file)) message = "Нет приложения для открытия файла" }
                    EekrButton("Поделиться") { if (!StudyFiles.open(context, file, true)) message = "Не удалось поделиться файлом" }
                    TextButton(onClick = { if (file.parentFile?.deleteRecursively() != true) message = "Не удалось удалить файл"; files = StudyFiles.list(context, owner) }) {
                        Text("Удалить", color = Eekr.current.error)
                    }
                }
            }
        }
    }, confirmButton = { TextButton(close) { Text("Готово") } })
}
