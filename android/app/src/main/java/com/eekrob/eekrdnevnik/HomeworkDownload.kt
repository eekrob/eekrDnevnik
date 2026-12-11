package com.eekrob.eekrdnevnik

import java.net.URLDecoder
import java.util.Locale

private val homeworkExtensions = setOf(
    "jpg", "jpeg", "png", "gif", "webp", "heic", "bmp", "tiff", "svg", "mp3", "ogg", "mp4", "flv",
    "avi", "wmv", "mov", "mpg", "3gp", "mkv", "ogv", "txt", "rtf", "doc", "docx", "xls", "xlsx",
    "pdf", "ppt", "pptx", "odt", "odf", "odp", "ods", "odg", "zip", "rar", "tar", "gz", "bz2",
    "7z", "epub", "mobi", "fb2", "csv", "djvu", "json", "xml"
)
private val utf8Filename = Regex("""(?:^|;)\s*filename\*\s*=\s*UTF-8'[^']*'([^;]+)""", RegexOption.IGNORE_CASE)
private val plainFilename = Regex("""(?:^|;)\s*filename\s*=\s*(?:"([^"]+)"|([^;]+))""", RegexOption.IGNORE_CASE)

private fun homeworkExtension(value: String?): String? =
    value?.lowercase(Locale.ROOT)?.trim('_', '.', ' ')?.takeIf { it in homeworkExtensions }

internal fun homeworkDownloadName(attachment: Attachment, disposition: String?, mimeExtension: String?, responsePath: String?): String {
    val header = disposition?.let { value ->
        utf8Filename.find(value)?.groupValues?.get(1)?.trim()?.let { encoded ->
            runCatching { URLDecoder.decode(encoded.replace("+", "%2B"), "UTF-8") }.getOrNull()
        } ?: plainFilename.find(value)?.groupValues?.drop(1)?.firstOrNull { it.isNotBlank() }?.trim()
    }
    if (header != null && homeworkExtension(header.substringAfterLast('.', "")) != null) return header
    val name = attachment.name
    if (homeworkExtension(name.substringAfterLast('.', "")) != null) return name
    val type = homeworkExtension(attachment.fileType) ?: homeworkExtension(mimeExtension)
        ?: homeworkExtension(responsePath?.substringAfterLast('/', "")?.substringAfterLast('.', ""))
    val filename = header?.takeIf(String::isNotBlank) ?: name
    return type?.let { "$filename.$it" } ?: filename
}

internal fun isHomeworkPayload(prefix: ByteArray, attachment: Attachment, contentType: String?): Boolean {
    if (prefix.isEmpty() || contentType in listOf("text/html", "application/xhtml+xml")) return false
    val text = prefix.toString(Charsets.UTF_8).trim { it.isWhitespace() || it == '\uFEFF' }
    val lower = text.lowercase(Locale.ROOT)
    if (listOf("<!doctype html", "<html", "<head", "<body").any { lower.startsWith(it) }) return false
    val name = attachment.name.trim()
    val type = homeworkExtension(attachment.fileType) ?: homeworkExtension(name.substringAfterLast('.', ""))
    return text != name || type == "txt"
}


data class DownloadRange(val start: Long, val end: Long, val total: Long)
fun parseDownloadRange(header: String?, expectedStart: Long, expectedTotal: Long): DownloadRange? {
    val match = Regex("^bytes ([0-9]+)-([0-9]+)/([0-9]+)$").matchEntire(header?.trim().orEmpty()) ?: return null
    val (start, end, total) = match.destructured
    val a = start.toLongOrNull() ?: return null
    val b = end.toLongOrNull() ?: return null
    val c = total.toLongOrNull() ?: return null
    return DownloadRange(a,b,c).takeIf { a == expectedStart && c == expectedTotal && a >= 0 && b >= a && b < c }
}
