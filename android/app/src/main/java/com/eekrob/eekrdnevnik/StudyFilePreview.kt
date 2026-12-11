package com.eekrob.eekrdnevnik

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.webkit.MimeTypeMap
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

private data class PreviewPage(val bitmap: Bitmap?, val pages: Int = 0)

private fun loadPage(file: File, page: Int): PreviewPage {
    if (file.extension.equals("pdf", true)) {
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { descriptor ->
            PdfRenderer(descriptor).use { pdf ->
                if (pdf.pageCount == 0) return@use PreviewPage(null)
                pdf.openPage(page.coerceIn(0, pdf.pageCount - 1)).use { sheet ->
                    val scale = 1500f / maxOf(sheet.width, sheet.height)
                    val bitmap = Bitmap.createBitmap((sheet.width * scale).toInt().coerceAtLeast(1),
                        (sheet.height * scale).toInt().coerceAtLeast(1), Bitmap.Config.ARGB_8888)
                    bitmap.eraseColor(Color.WHITE)
                    sheet.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    PreviewPage(bitmap, pdf.pageCount)
                }
            }
        }
    }
    val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase())
    if (mime?.startsWith("image/") != true) return PreviewPage(null)
    val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(file.path, options)
    var sample = 1
    while (maxOf(options.outWidth, options.outHeight) / sample > 1600) sample *= 2
    options.inSampleSize = sample
    options.inJustDecodeBounds = false
    return PreviewPage(BitmapFactory.decodeFile(file.path, options))
}

@Composable
fun StudyFilePreview(file: File, close: () -> Unit) {
    val context = LocalContext.current
    var page by remember(file) { mutableIntStateOf(0) }
    var failed by remember(file) { mutableStateOf(false) }
    var recognizing by remember(file, page) { mutableStateOf(false) }
    var recognized by remember(file, page) { mutableStateOf<String?>(null) }
    var ocrError by remember(file, page) { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    val owner = remember(file) { context.dnevnik.state.value.let { it.account?.cacheKey ?: if (it.manual) "manual" else null } }
    val result by produceState<PreviewPage?>(null, file, page) {
        value = null
        value = withContext(Dispatchers.IO) { runCatching { loadPage(file, page) }.getOrElse { PreviewPage(null) } }
    }
    EekrAlertDialog(onDismissRequest = close, title = { Text(file.name, maxLines = 2) }, text = {
        Column(Modifier.heightIn(max = 530.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val shown = result
            val bitmap = shown?.bitmap
            when {
                bitmap != null -> Image(bitmap.asImageBitmap(), file.name, Modifier.fillMaxWidth())
                shown == null -> Caption("Открываю файл…")
                else -> Caption("Предпросмотр недоступен для этого файла")
            }
            if (shown != null && shown.pages > 1) {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    TextButton({ page-- }, enabled = page > 0 && !recognizing) { Text("Назад") }
                    TextButton({ page++ }, enabled = page + 1 < shown.pages && !recognizing) { Text("Далее") }
                }
                Caption("${page + 1} из ${shown.pages}")
            }
            if (bitmap != null) {
                EekrButton(if (recognizing) "Распознаю…" else "Распознать текст (RU / EN)", enabled = !recognizing) {
                    val sourcePage = page
                    scope.launch {
                        recognizing = true; ocrError = ""
                        try {
                            val value = LocalOcr.recognize(context, bitmap)
                            if (page == sourcePage) recognized = value
                        } catch (e: kotlinx.coroutines.CancellationException) { throw e }
                        catch (_: Exception) { ocrError = "Не удалось распознать текст" }
                        finally { recognizing = false }
                    }
                }
                Caption("Обработка на устройстве, фото не отправляется.")
            }
            recognized?.let { value ->
                if (value.isBlank()) Caption("Текст не найден") else {
                    Text(value)
                    EekrButton("Скопировать текст") {
                        val clipboard = context.getSystemService(android.content.ClipboardManager::class.java)
                        clipboard.setPrimaryClip(android.content.ClipData.newPlainText("Распознанный текст", value))
                    }
                    if (owner != null) EekrButton("Сохранить в конспекты") {
                        scope.launch {
                            val current = context.dnevnik.state.value
                            val active = current.account?.cacheKey ?: if (current.manual) "manual" else null
                            if (active != owner) { ocrError = "Аккаунт изменился"; return@launch }
                            context.dnevnik.editData(owner) { data ->
                                data.copy(study = data.study.copy(notebook = data.study.notebook + StudyEntryItem(title = file.name, detail = value)))
                            }
                            val after = context.dnevnik.state.value
                            if ((after.account?.cacheKey ?: if (after.manual) "manual" else null) == owner) ocrError = "Текст сохранён в конспект текущего аккаунта"
                        }
                    }
                }
            }
            if (ocrError.isNotBlank()) Caption(ocrError)
            if (failed) Caption("Не удалось открыть файл", Eekr.current.error)
        }
    }, confirmButton = { TextButton(close) { Text("Закрыть") } }, dismissButton = {
        TextButton({ failed = !StudyFiles.open(context, file) }) { Text("Открыть в другом приложении") }
    })
}
