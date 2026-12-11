package com.eekrob.eekrdnevnik

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import androidx.core.content.FileProvider
import java.io.File
import java.util.UUID

object ScheduleExport {
    fun share(context: Context, lessons: List<Lesson>, pdf: Boolean) {
        val file = prepareText(context, "Расписание", lessons.map { lesson -> "${lesson.date} · №${lesson.number} · ${lesson.name}\n${lesson.details}" + if (lesson.cancelled) " · Отм." else "" }, pdf) ?: run {
            android.widget.Toast.makeText(context, "Не удалось подготовить расписание", android.widget.Toast.LENGTH_SHORT).show()
            return
        }
        val type = if (pdf) "application/pdf" else "image/png"
        val uri = FileProvider.getUriForFile(context, context.packageName + ".export", file)
        val intent = Intent(Intent.ACTION_SEND).setType(type).putExtra(Intent.EXTRA_STREAM, uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(Intent.createChooser(intent, "Поделиться расписанием"))
    }

    fun shareCalendar(context: Context, lessons: List<Lesson>, zone: java.time.ZoneId) {
        val content = calendarDocument(lessons, zone)
        if (content == null) {
            android.widget.Toast.makeText(context, "Нет занятий с известным временем", android.widget.Toast.LENGTH_SHORT).show()
            return
        }
        runCatching {
            val directory = File(context.cacheDir, "schedule").apply { mkdirs() }
            val file = File(directory, "eekr-${UUID.randomUUID()}.ics").apply { writeText(content) }
            val uri = FileProvider.getUriForFile(context, context.packageName + ".export", file)
            val intent = Intent(Intent.ACTION_SEND).setType("text/calendar").putExtra(Intent.EXTRA_STREAM, uri)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            context.startActivity(Intent.createChooser(intent, "Передать события в календарь"))
        }.onFailure {
            android.widget.Toast.makeText(context, "Не удалось передать события", android.widget.Toast.LENGTH_SHORT).show()
        }
    }

    internal fun calendarDocument(lessons: List<Lesson>, zone: java.time.ZoneId): String? {
        val time = java.time.format.DateTimeFormatter.ofPattern("yyyyMMdd'T'HHmmss'Z'", java.util.Locale.ROOT)
            .withZone(java.time.ZoneOffset.UTC)
        val stamp = time.format(java.time.Instant.now())
        fun escape(text: String): String = text.replace("\\", "\\\\").replace("\r\n", "\n")
            .replace("\r", "\n").replace("\n", "\\n").replace(",", "\\,").replace(";", "\\;")
        fun fold(line: String): String = buildString {
            var bytes = 0
            line.codePoints().forEachOrdered { code ->
                val part = String(Character.toChars(code))
                val size = part.toByteArray(Charsets.UTF_8).size
                if (bytes + size > 75) { append("\r\n "); bytes = 1 }
                append(part)
                bytes += size
            }
        }
        val events = lessons.distinctBy { it.id to it.date }.mapNotNull { lesson ->
            val start = lesson.startAt(zone)
            val end = lesson.endAt(zone)
            if (lesson.cancelled || start == null || end == null || end <= start) null
            else listOf("BEGIN:VEVENT", "UID:${escape(lesson.id)}-${lesson.date}@eekrDnevnik",
                "DTSTAMP:$stamp", "DTSTART:${time.format(start)}", "DTEND:${time.format(end)}",
                "SUMMARY:${escape(lesson.name)}", "LOCATION:${escape(lesson.room)}", "END:VEVENT")
        }
        if (events.isEmpty()) return null
        return (listOf("BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//eekrDnevnik//Schedule//RU") +
            events.flatten() + "END:VCALENDAR").joinToString("\r\n", postfix = "\r\n", transform = ::fold)
    }

    internal fun prepareText(context: Context, heading: String, rows: List<String>, pdf: Boolean): File? = runCatching {
        val width = 660
        val pageHeight = 860
        val margin = 32
        val title = TextPaint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.rgb(40, 35, 29)
            textSize = 25f
            typeface = Typeface.createFromAsset(context.assets, "Unbounded.ttf")
        }
        val body = TextPaint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.rgb(40, 35, 29)
            textSize = 18f
            typeface = Typeface.createFromAsset(context.assets, "Inter.ttf")
        }
        val cancelled = TextPaint(body).apply { color = Color.rgb(172, 48, 58) }
        val layouts = rows.flatMap { it.chunked(700) }.map { line ->
            StaticLayout.Builder.obtain(line, 0, line.length, if (heading == "Расписание" && line.endsWith(" · Отм.")) cancelled else body, width - 2 * margin)
                .setAlignment(Layout.Alignment.ALIGN_NORMAL).setIncludePad(false).build()
        }
        fun header(canvas: Canvas) {
            canvas.drawColor(Color.WHITE)
            canvas.drawText("eekrDnevnik · $heading", margin.toFloat(), 49f, title)
        }
        fun draw(canvas: Canvas, layout: StaticLayout, y: Int) {
            canvas.save()
            canvas.translate(margin.toFloat(), y.toFloat())
            layout.draw(canvas)
            canvas.restore()
        }
        val cache = File(context.cacheDir, "schedule").apply { mkdirs() }
        cache.listFiles()?.filter { it.isFile && System.currentTimeMillis() - it.lastModified() > 86_400_000 }?.forEach { it.delete() }
        val target = File(cache, "eekrDnevnik-${UUID.randomUUID()}.${if (pdf) "pdf" else "png"}")
        val top = 76
        if (pdf) {
            val document = PdfDocument()
            try {
                var page = document.startPage(PdfDocument.PageInfo.Builder(width, pageHeight, 1).create())
                header(page.canvas)
                var y = top
                var index = 1
                layouts.forEach { line ->
                    if (y + line.height > pageHeight - margin) {
                        document.finishPage(page)
                        page = document.startPage(PdfDocument.PageInfo.Builder(width, pageHeight, ++index).create())
                        header(page.canvas)
                        y = top
                    }
                    draw(page.canvas, line, y)
                    y += line.height + 10
                }
                document.finishPage(page)
                target.outputStream().use { document.writeTo(it) }
            } finally { document.close() }
        } else {
            val height = top + margin + layouts.sumOf { it.height + 10 }
            require(height in 1..14_000)
            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            try {
                val canvas = Canvas(bitmap)
                header(canvas)
                var y = top
                layouts.forEach {
                    draw(canvas, it, y)
                    y += it.height + 10
                }
                target.outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
            } finally { bitmap.recycle() }
        }
        target
    }.getOrNull()
}
