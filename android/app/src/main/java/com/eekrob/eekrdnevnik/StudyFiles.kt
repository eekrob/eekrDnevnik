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
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
import java.io.InputStream
import java.io.PushbackInputStream
import java.net.URL
import java.security.MessageDigest
import java.util.UUID
import javax.net.ssl.HttpsURLConnection

object StudyFiles {
    private val saveLock = Any()
    private const val LIMIT = 100L * 1024 * 1024
    fun folder(context: Context, owner: String): File {
        val key = MessageDigest.getInstance("SHA-256").digest(owner.toByteArray()).joinToString("") { "%02x".format(it) }
        return File(context.filesDir, "study-files/$key")
    }
    fun list(context: Context, owner: String): List<File> = folder(context, owner).listFiles().orEmpty()
        .filter { it.isDirectory && !it.name.startsWith(".") }.flatMap { it.listFiles().orEmpty().filter(File::isFile) }
        .filterNot { it.name.startsWith(".") }.sortedBy { it.name.lowercase() }

    private suspend fun save(context: Context, owner: String, name: String, stream: InputStream, size: Long = -1, progress: (Float) -> Unit = {}): File {
        val clean = name.map { if (it in "/\\:" || it.isISOControl()) '_' else it }.joinToString("").trim()
        val safe = clean.takeUnless { it.isBlank() || it == "." || it == ".." } ?: "Вложение"
        val extension = safe.substringAfterLast('.', "").takeIf { it.length in 1..8 && it.all(Char::isLetterOrDigit) }
            ?.let { ".$it" }.orEmpty()
        var stem = safe.dropLast(extension.length)
        while ((stem + extension).toByteArray().size > 240) stem = stem.dropLast(Character.charCount(Character.codePointBefore(stem, stem.length)))
        val dir = File(folder(context, owner), UUID.randomUUID().toString())
        check(dir.mkdirs()) { "Не удалось создать папку" }
        val target = File(dir, stem + extension)
        val temporary = File(dir, ".partial")
        try {
            val digest = MessageDigest.getInstance("SHA-256")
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
                    digest.update(buffer, 0, n)
                    if (size > 0) {
                        val fraction = (total.toFloat() / size).coerceIn(0f, 1f)
                        if (fraction - lastProgress >= .02f) { lastProgress = fraction; progress(fraction) }
                    }
                }
            }
            currentCoroutineContext().ensureActive()
            val hash = digest.digest()
            synchronized(saveLock) {
                val duplicate = list(context, owner).filter { it.length() == temporary.length() }.firstOrNull { existing ->
                    runCatching {
                        val check = MessageDigest.getInstance("SHA-256")
                        existing.inputStream().use { input ->
                            val buffer = ByteArray(64 * 1024)
                            while (true) {
                                val n = input.read(buffer)
                                if (n < 0) break
                                check.update(buffer, 0, n)
                            }
                        }
                        check.digest().contentEquals(hash)
                    }.getOrDefault(false)
                }
                if (duplicate != null) { dir.deleteRecursively(); return duplicate }
                check(temporary.renameTo(target)) { "Не удалось сохранить файл" }
                return target
            }
        } catch (e: Exception) { dir.deleteRecursively(); throw e }
    }

    suspend fun backupFiles(context: Context, owner: String): List<PortableFile> = withContext(Dispatchers.IO) {
        val files = list(context, owner)
        require(files.size <= 200)
        var total = 0
        val result = files.map { file ->
            require(file.canonicalPath.startsWith(folder(context, owner).canonicalPath + File.separator))
            require(file.length() in 0..(StudyBackup.FILE_LIMIT - total).toLong())
            val data = file.readBytes()
            require(data.size <= StudyBackup.FILE_LIMIT - total)
            total += data.size
            PortableFile(file.name, java.util.Base64.getEncoder().encodeToString(data))
        }
        StudyBackup.validate(result)
        result
    }
    suspend fun restoreFile(context: Context, owner: String, file: PortableFile): File = withContext(Dispatchers.IO) {
        require(file.valid())
        val bytes = file.bytes()
        require(bytes.size <= StudyBackup.FILE_LIMIT)
        bytes.inputStream().use { save(context, owner, file.name, it, bytes.size.toLong()) }
    }

    @Serializable private data class ResumeRecord(val finalHash: String, val validator: String, val total: Long, val name: String, val contentType: String?)
    private val resumeJson = Json { ignoreUnknownKeys = false }
    private fun digest(value: String) = MessageDigest.getInstance("SHA-256").digest(value.toByteArray()).joinToString("") { "%02x".format(it) }

    suspend fun download(context: Context, owner: String, attachment: Attachment, progress: (Float) -> Unit): File = withContext(Dispatchers.IO) {
        check(attachment.downloadAvailable) { "Открой файл в браузере" }
        val folder = folder(context, owner).resolve(".downloads").apply { mkdirs() }
        folder.listFiles().orEmpty().filter { System.currentTimeMillis() - it.lastModified() > 604_800_000L }.forEach { it.delete() }
        val key = digest(attachment.url)
        val partial = folder.resolve("$key.part")
        val manifest = folder.resolve("$key.json")
        fun clear() { partial.delete(); manifest.delete() }
        fun readRecord(): ResumeRecord? = runCatching {
            if (!manifest.isFile || manifest.length() > 4096) null
            else resumeJson.decodeFromString<ResumeRecord>(manifest.readText())
        }.getOrNull()?.takeIf {
            it.total in 1L..LIMIT && partial.length() in 1L until it.total && it.validator.isNotBlank()
        }
        var saved = readRecord()
        if (saved == null) clear()
        var url = URL(attachment.url)
        try {
            repeat(8) {
                currentCoroutineContext().ensureActive()
                check(url.protocol == "https" && url.host.isNotBlank() && url.userInfo == null) { "Некорректная ссылка" }
                val hash = digest(url.toExternalForm())
                val prior = saved?.takeIf { it.finalHash == hash }
                val offset = if (prior != null) partial.length() else 0L
                val connection = url.openConnection() as HttpsURLConnection
                connection.instanceFollowRedirects = false
                connection.connectTimeout = 15_000
                connection.readTimeout = 30_000
                connection.useCaches = false
                connection.setRequestProperty("Accept-Encoding", "identity")
                if (prior != null) {
                    connection.setRequestProperty("Range", "bytes=$offset-")
                    connection.setRequestProperty("If-Range", prior.validator)
                }
                try {
                    val status = connection.responseCode
                    if (status in 300..399) {
                        val location = connection.getHeaderField("Location") ?: error("Файл недоступен")
                        url = URL(url, location)
                        return@repeat
                    }
                    val range = if (status == 206 && prior != null) parseDownloadRange(connection.getHeaderField("Content-Range"), offset, prior.total) else null
                    if (status == 416 || (status == 206 && range == null)) {
                        if (prior == null) throw InvalidHomeworkDownload("Сервер вернул некорректный диапазон")
                        clear(); saved = null
                        return@repeat
                    }
                    if (status !in listOf(200,206)) throw InvalidHomeworkDownload("Файл недоступен для скачивания")
                    val contentType = connection.contentType?.substringBefore(';')?.trim()?.lowercase()
                    val total = if (range != null) range.total else connection.contentLengthLong
                    check(total <= LIMIT) { "Файл больше 100 МБ" }
                    val name = if (range != null) prior!!.name else homeworkDownloadName(attachment, connection.getHeaderField("Content-Disposition"),
                        contentType?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) }, url.path)
                    val etag = connection.getHeaderField("ETag")?.takeIf { it.length <= 200 && it.startsWith('"') && it.endsWith('"') }
                    val modified = connection.getHeaderField("Last-Modified")?.takeIf { it.length <= 100 && it.isNotBlank() }
                    if (range != null) {
                        val known = requireNotNull(prior)
                        val returnedValidator = if (known.validator.startsWith('"')) etag else modified
                        if (returnedValidator != null && returnedValidator != known.validator) {
                            clear(); saved = null; return@repeat
                        }
                        if (connection.contentLengthLong > 0 && connection.contentLengthLong != range.end - range.start + 1) {
                            clear(); saved = null; return@repeat
                        }
                    } else {
                        clear(); saved = null
                    }
                    val validator = etag ?: modified
                    PushbackInputStream(connection.inputStream, 4096).use { stream ->
                        if (range == null) {
                            val prefix = ByteArray(4096)
                            var n = 0
                            while (n < prefix.size) {
                                val count = stream.read(prefix,n,prefix.size-n)
                                if (count <= 0) break
                                n += count
                            }
                            if (!isHomeworkPayload(prefix.copyOf(n), attachment, contentType)) throw InvalidHomeworkDownload("Сервер не вернул содержимое файла")
                            stream.unread(prefix,0,n)
                            if (total > 0 && validator != null && connection.getHeaderField("Accept-Ranges")?.equals("bytes", true) == true) {
                                val record = ResumeRecord(hash, validator, total, name, contentType)
                                manifest.writeText(resumeJson.encodeToString(record))
                                saved = record
                            }
                        } else if (!partial.inputStream().use { input -> val prefix = ByteArray(4096); val count = input.read(prefix).coerceAtLeast(0); isHomeworkPayload(prefix.copyOf(count), attachment, prior!!.contentType) }) {
                            clear(); saved = null
                            throw InvalidHomeworkDownload("Недействительная сохранённая часть файла")
                        }
                        var written = if (range != null) offset else 0L
                        java.io.FileOutputStream(partial, range != null).use { output ->
                            val buffer = ByteArray(64 * 1024)
                            var lastProgress = 0f
                            while (true) {
                                currentCoroutineContext().ensureActive()
                                val n = stream.read(buffer)
                                if (n < 0) break
                                written += n
                                if (written > LIMIT || (total > 0 && written > total) || (range != null && written > range.end + 1)) {
                                    saved = null
                                    throw InvalidHomeworkDownload("Неверный размер файла")
                                }
                                output.write(buffer,0,n)
                                if (total > 0) {
                                    val fraction = (written.toFloat()/total).coerceIn(0f,1f)
                                    if (fraction-lastProgress >= .02f) { lastProgress = fraction; progress(fraction) }
                                }
                            }
                        }
                        if (range != null && written != range.end + 1) throw java.io.IOException("Download incomplete")
                        if (total > 0 && written != total) throw java.io.IOException("Download incomplete")
                    }
                    currentCoroutineContext().ensureActive()
                    val result = partial.inputStream().use { save(context, owner, name, it, partial.length()) }
                    clear()
                    return@withContext result
                } finally { connection.disconnect() }
            }
            error("Слишком много перенаправлений")
        } catch (e: Exception) {
            if (e is CancellationException || saved == null || partial.length() !in 1L until (saved?.total ?: 0L)) clear()
            throw e
        }
    }
    suspend fun importFile(context: Context, owner: String, uri: Uri): File = withContext(Dispatchers.IO) {
        val name = context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: "Документ"
        val stream = context.contentResolver.openInputStream(uri) ?: error("Не удалось открыть документ")
        stream.use { save(context, owner, name, it) }
    }
    suspend fun scannedPhoto(context: Context, owner: String, source: File): File = withContext(Dispatchers.IO) {
        val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
        android.graphics.BitmapFactory.decodeFile(source.path, bounds)
        require(bounds.outWidth > 0 && bounds.outHeight > 0)
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 2400) sample *= 2
        val bitmap = android.graphics.BitmapFactory.decodeFile(source.path, android.graphics.BitmapFactory.Options().apply { inSampleSize = sample })
            ?: error("Не удалось открыть снимок")
        val pdf = File.createTempFile("scan-", ".pdf", context.cacheDir)
        try {
            val document = android.graphics.pdf.PdfDocument()
            try {
                val page = document.startPage(android.graphics.pdf.PdfDocument.PageInfo.Builder(595, 842, 1).create())
                val scale = minOf(563f / bitmap.width, 810f / bitmap.height)
                val w = bitmap.width * scale
                val h = bitmap.height * scale
                page.canvas.drawColor(android.graphics.Color.WHITE)
                page.canvas.drawBitmap(bitmap, null, android.graphics.RectF((595 - w) / 2, (842 - h) / 2, (595 + w) / 2, (842 + h) / 2), null)
                document.finishPage(page)
                pdf.outputStream().use { document.writeTo(it) }
            } finally { document.close() }
            pdf.inputStream().use { save(context, owner, "Конспект-${UUID.randomUUID().toString().take(8)}.pdf", it, pdf.length()) }
        } finally { bitmap.recycle(); pdf.delete() }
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

private class InvalidHomeworkDownload(message: String) : Exception(message)

class StudyDownloads(private val context: Context) {
    data class Transfer(val owner: String, val attachment: Attachment, val state: Status, val subject: String? = null)
    sealed interface Status {
        data class Running(val progress: Float? = null) : Status
        data class Saved(val file: File) : Status
        data class Failed(val message: String) : Status
        data object Cancelled : Status
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val jobs = mutableMapOf<Pair<String, String>, Job>()
    var eventScope: ((String) -> String?)? = null
    var onResult: ((String?, String, Boolean) -> Unit)? = null
    private val values = kotlinx.coroutines.flow.MutableStateFlow<List<Transfer>>(emptyList())
    val transfers: kotlinx.coroutines.flow.StateFlow<List<Transfer>> = values
    @Serializable private data class TransferRecord(val attachment: Attachment, val status: String, val relative: String? = null, val subject: String? = null)
    private val loaded = mutableSetOf<String>()
    private val json = Json { ignoreUnknownKeys = true }
    suspend fun restore(owner: String) = withContext(Dispatchers.Main.immediate) {
        if (!loaded.add(owner)) return@withContext
        val folder = StudyFiles.folder(context, owner)
        val rows = withContext(Dispatchers.IO) {
            runCatching { json.decodeFromString<List<TransferRecord>>(folder.resolve("transfers.json").readText()) }.getOrDefault(emptyList())
        }
        values.value += rows.map { row ->
            val file = row.relative?.let { folder.resolve(it) }
            val valid = file?.let { runCatching { it.canonicalPath.startsWith(folder.canonicalPath + File.separator) && it.isFile }.getOrDefault(false) } == true
            Transfer(owner, row.attachment, when {
                row.status == "saved" && valid -> Status.Saved(file!!)
                row.status == "cancelled" -> Status.Cancelled
                else -> Status.Failed("Загрузка прервана. Нажми «Повторить».")
            }, row.subject)
        }
    }
    private fun persist(owner: String) {
        val folder = StudyFiles.folder(context, owner)
        val rows = values.value.filter { it.owner == owner }.take(100).map { transfer ->
            when (val status = transfer.state) {
                is Status.Saved -> TransferRecord(transfer.attachment, "saved", status.file.relativeTo(folder).path, transfer.subject)
                is Status.Running -> TransferRecord(transfer.attachment, "running", subject = transfer.subject)
                is Status.Failed -> TransferRecord(transfer.attachment, "failed", subject = transfer.subject)
                Status.Cancelled -> TransferRecord(transfer.attachment, "cancelled", subject = transfer.subject)
            }
        }
        runCatching {
            folder.mkdirs()
            val file = android.util.AtomicFile(folder.resolve("transfers.json"))
            val out = file.startWrite()
            try { out.write(json.encodeToString(rows).toByteArray()); file.finishWrite(out) }
            catch (e: Exception) { file.failWrite(out); throw e }
        }
    }

    fun start(owner: String, attachment: Attachment, subject: String? = null, refresh: (suspend () -> Attachment?)? = null) {
        val key = owner to attachment.url
        val eventScope = eventScope?.invoke(owner)
        if (jobs[key]?.isActive == true) return
        fun update(status: Status) {
            val transfer = Transfer(owner, attachment, status, subject)
            val rows = values.value
            values.value = if (rows.any { it.owner to it.attachment.url == key })
                rows.map { if (it.owner to it.attachment.url == key) transfer else it }
            else listOf(transfer) + rows
            if (status !is Status.Running || status.progress == null) persist(owner)
        }
        update(Status.Running())
        jobs[key] = scope.launch(start = CoroutineStart.LAZY) {
            try {
                val report: (Float) -> Unit = { fraction ->
                    scope.launch { if (jobs[key]?.isActive == true && values.value.any { it.owner to it.attachment.url == key && it.state is Status.Running }) update(Status.Running(fraction)) }
                }
                val file = try { StudyFiles.download(context, owner, attachment, report) }
                catch (e: InvalidHomeworkDownload) {
                    val fresh = refresh?.invoke()?.takeIf(Attachment::downloadAvailable) ?: throw e
                    StudyFiles.download(context, owner, fresh, report)
                }
                update(Status.Saved(file))
                onResult?.invoke(eventScope, attachment.name, true)
            } catch (e: CancellationException) {
                update(Status.Cancelled)
                throw e
            } catch (e: Exception) {
                onResult?.invoke(eventScope, attachment.name, false)
                update(Status.Failed((e as? InvalidHomeworkDownload)?.message ?: "Не удалось скачать файл"))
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
        loaded.remove(owner)
    }
}

@Composable fun StudyAttachmentRow(file: Attachment, owner: String, downloads: StudyDownloads, browser: Boolean = true, subject: String? = null,
                                   refresh: (suspend () -> Attachment?)? = null) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var opening by remember(file.url, owner) { mutableStateOf(false) }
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
            } else EekrButton("Скачать") { downloads.start(owner, file, subject, refresh) }
        }
        else -> {
            if (current is StudyDownloads.Status.Failed) Caption(current.message, Eekr.current.error)
            EekrButton(if (current == null) "Скачать" else "Повторить") { downloads.start(owner, file, subject, refresh) }
        }
    }
    if (browser) EekrButton("Открыть в браузере", enabled = !opening) {
        opening = true
        scope.launch {
            try {
                val fresh = try { refresh?.invoke() ?: file }
                    catch (e: CancellationException) { throw e }
                    catch (_: Exception) { file }
                val uri = Uri.parse(if (fresh.downloadAvailable) fresh.url else fresh.browserUrl ?: fresh.url)
                if (uri.scheme == "https" && uri.host != null && uri.userInfo == null) {
                    context.startActivity(Intent(Intent.ACTION_VIEW, uri))
                }
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) { message = "Не удалось открыть браузер" }
            finally { opening = false }
        }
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
    var grouped by remember { mutableStateOf(true) }
    var message by remember { mutableStateOf("") }
    var importing by remember { mutableStateOf(false) }
    val completed = transfers.filter { it.owner == owner && it.state is StudyDownloads.Status.Saved }
    LaunchedEffect(owner, completed) { files = withContext(Dispatchers.IO) { StudyFiles.list(context, owner) } }
    var captureName by androidx.compose.runtime.saveable.rememberSaveable(owner) { mutableStateOf<String?>(null) }
    val capture = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { success ->
        val name = captureName
        captureName = null
        if (name != null) scope.launch {
            val file = context.cacheDir.resolve("schedule").resolve(name)
            importing = true
            try {
                if (success) StudyFiles.scannedPhoto(context, owner, file)
                message = ""
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) { message = "Не удалось сохранить снимок в PDF" }
            finally { file.delete(); importing = false; files = StudyFiles.list(context, owner) }
        }
    }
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
    EekrAlertDialog(onDismissRequest = close, title = { Text("eekr Files") }, text = {
        LazyColumn(Modifier.heightIn(max = 480.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            item {
                EekrField(query, { query = it }, "Поиск по названию или предмету")
                EekrToggle("Группировать по предметам", grouped) { grouped = it }
                EekrButton("Снять конспект в PDF", enabled = !importing && captureName == null) {
                    val folder = context.cacheDir.resolve("schedule").apply { mkdirs() }
                    val file = folder.resolve("scan-${UUID.randomUUID()}.jpg")
                    runCatching {
                        file.createNewFile()
                        captureName = file.name
                        capture.launch(FileProvider.getUriForFile(context, context.packageName + ".export", file))
                    }.onFailure { file.delete(); captureName = null; message = "Камера недоступна" }
                }
                EekrButton("Добавить файл", enabled = !importing) { picker.launch(arrayOf("*/*")) }
                if (importing) LinearProgressIndicator(Modifier.fillMaxWidth())
                if (message.isNotBlank()) Caption(message, Eekr.current.error)
                if (files.isEmpty()) Caption("Скачай вложение из задания или добавь свой документ.")
            }
            val downloading = transfers.filter { it.owner == owner }
            if (downloading.isNotEmpty()) item { Caption("Загрузки", Eekr.current.accent) }
            items(downloading, key = { it.attachment.url }) { transfer ->
                EekrCard { StudyAttachmentRow(transfer.attachment, owner, downloads, browser = false, subject = transfer.subject) }
            }
            fun subject(file: File): String = downloading.filter { (it.state as? StudyDownloads.Status.Saved)?.file == file }
                .mapNotNull(StudyDownloads.Transfer::subject).distinct().sorted().joinToString(" · ").ifBlank { "Без предмета" }
            val visible = files.filter { it.name.contains(query.trim(), true) || subject(it).contains(query.trim(), true) }
                .sortedWith(compareBy<File> { if (grouped) subject(it) else "" }.thenBy { it.name.lowercase() })
            if (files.isNotEmpty() && visible.isEmpty()) item { Caption("Ничего не найдено") }
            items(visible, key = { it.path }) { file ->
                if (grouped && visible.firstOrNull { subject(it) == subject(file) } == file) Caption(subject(file), Eekr.current.accent)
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
