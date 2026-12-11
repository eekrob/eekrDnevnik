package com.eekrob.eekrdnevnik

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import java.net.URI
import javax.net.ssl.HttpsURLConnection

private const val releasesWeb = "https://github.com/eekrob/eekrDnevnik/releases"
private data class ReleaseFile(val title: String, val url: String)
private data class VersionInfo(val tag: String, val date: String, val notes: String, val files: List<ReleaseFile>) {
    val newer: Boolean get() {
        val value = tag.removePrefix("v")
        if (!value.matches(Regex("^[0-9]+\\.[0-9]+\\.[0-9]+$"))) return false
        val remote = value.split(".").map { it.toIntOrNull() ?: 0 }
        val current = BuildConfig.VERSION_NAME.split(".").map { it.toIntOrNull() ?: 0 }
        for (index in 0..2) {
            val a = remote.getOrElse(index) { 0 }
            val b = current.getOrElse(index) { 0 }
            if (a != b) return a > b
        }
        return false
    }
}

private suspend fun recentVersion(): Pair<Int, VersionInfo?> = withContext(Dispatchers.IO) {
    val url = URI("https://api.github.com/repos/eekrob/eekrDnevnik/releases/latest").toURL()
    val connection = url.openConnection() as HttpsURLConnection
    try {
        connection.connectTimeout = 7_000
        connection.readTimeout = 7_000
        connection.setRequestProperty("Accept", "application/vnd.github+json")
        val status = connection.responseCode
        if (status != 200) return@withContext status to null
        val raw = connection.inputStream.bufferedReader().use { org.json.JSONObject(it.readText()) }
        val files = raw.array("assets").mapNotNull { item ->
            val urlString = item.text("browser_download_url")
            if (!urlString.startsWith("$releasesWeb/download/")) null else ReleaseFile(item.text("name"), urlString)
        }
        200 to VersionInfo(raw.text("tag_name"), raw.text("published_at").take(10), raw.text("body"), files)
    } finally { connection.disconnect() }
}

@Composable fun ReleaseDialog(close: () -> Unit) {
    val context = LocalContext.current
    var version by remember { mutableStateOf<VersionInfo?>(null) }
    var message by remember { mutableStateOf("Проверяем версию…") }
    LaunchedEffect(Unit) {
        try {
            val (status, found) = recentVersion()
            version = found
            if (found?.newer == true) context.dnevnik.recordRelease(found.tag)
            message = when {
                found != null -> ""
                status == 404 -> "Открой релизы в браузере под своим аккаунтом GitHub"
                status == 200 -> "Опубликованных релизов пока нет"
                else -> "Ответ GitHub · HTTP $status"
            }
        } catch (e: kotlinx.coroutines.CancellationException) { throw e }
        catch (_: Exception) { message = "Не удалось получить версию с GitHub" }
    }
    fun open(url: String) {
        runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
    }
    EekrAlertDialog(onDismissRequest = close, title = { Text("Обновления") }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Caption("Установлено · ${BuildConfig.VERSION_NAME}")
            version?.let { current ->
                Text(if (current.newer) "Доступна версия ${current.tag}" else "Последний релиз · ${current.tag}")
                Caption(current.date)
                if (current.notes.isNotBlank()) Text(current.notes)
                current.files.forEach { item ->
                    if (item.title.endsWith(".apk")) EekrButton(item.title) { open(item.url) }
                }
            }
            if (message.isNotBlank()) Caption(message)
        }
    }, confirmButton = { TextButton({ open(releasesWeb) }) { Text("Открыть GitHub") } },
        dismissButton = { TextButton(close) { Text("Закрыть") } })
}
