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
        val file = prepare(context, lessons, pdf) ?: run {
            android.widget.Toast.makeText(context, "Не удалось подготовить расписание", android.widget.Toast.LENGTH_SHORT).show()
            return
        }
        val type = if (pdf) "application/pdf" else "image/png"
        val uri = FileProvider.getUriForFile(context, context.packageName + ".export", file)
        val intent = Intent(Intent.ACTION_SEND).setType(type).putExtra(Intent.EXTRA_STREAM, uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(Intent.createChooser(intent, "Поделиться расписанием"))
    }

    private fun prepare(context: Context, rows: List<Lesson>, pdf: Boolean): File? = runCatching {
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
        val layouts = rows.map { lesson ->
            val line = "${lesson.date} · №${lesson.number} · ${lesson.name}\n${lesson.details}" +
                if (lesson.cancelled) " · Отм." else ""
            StaticLayout.Builder.obtain(line, 0, line.length, if (lesson.cancelled) cancelled else body, width - 2 * margin)
                .setAlignment(Layout.Alignment.ALIGN_NORMAL).setIncludePad(false).build()
        }
        fun header(canvas: Canvas) {
            canvas.drawColor(Color.WHITE)
            canvas.drawText("eekrDnevnik · Расписание", margin.toFloat(), 49f, title)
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
