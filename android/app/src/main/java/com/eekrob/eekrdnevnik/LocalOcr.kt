package com.eekrob.eekrdnevnik

import android.content.Context
import android.graphics.Bitmap
import com.googlecode.tesseract.android.TessBaseAPI
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

object LocalOcr {
    private val lock = Any()
    private val expected = mapOf("eng.traineddata" to 4113088L, "rus.traineddata" to 3861738L)
    private fun models(context: Context): java.io.File = synchronized(lock) {
        val root = context.filesDir.resolve("ocr-v1")
        val folder = root.resolve("tessdata").apply { mkdirs() }
        expected.forEach { (name, size) ->
            val target = folder.resolve(name)
            if (target.isFile && target.length() == size) return@forEach
            val part = folder.resolve("$name.part")
            try {
                context.assets.open("tessdata/$name").use { input -> part.outputStream().use { input.copyTo(it) } }
                check(part.length() == size)
                check(part.renameTo(target) || (target.delete() && part.renameTo(target)))
            } finally { part.delete() }
        }
        root
    }

    suspend fun recognize(context: Context, image: Bitmap): String = withContext(Dispatchers.Default) {
        val root = withContext(Dispatchers.IO) { models(context) }
        val tess = TessBaseAPI()
        try {
            check(tess.init(root.absolutePath, "rus+eng")) { "OCR initialization failed" }
            tess.setImage(image)
            tess.getUTF8Text().orEmpty().trim().take(100_000)
        } finally { tess.recycle() }
    }
}
