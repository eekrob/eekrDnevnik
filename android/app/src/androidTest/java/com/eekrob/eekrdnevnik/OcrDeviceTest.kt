package com.eekrob.eekrdnevnik

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class OcrDeviceTest {
    @Test fun recognizesBundledRussianAndEnglishWithoutNetwork() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val bitmap = Bitmap.createBitmap(1000, 340, Bitmap.Config.ARGB_8888)
        try {
            val canvas = Canvas(bitmap)
            canvas.drawColor(Color.WHITE)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.BLACK; textSize = 64f; typeface = Typeface.create("sans-serif", Typeface.NORMAL)
            }
            canvas.drawText("МАТЕМАТИКА", 60f, 100f, paint)
            canvas.drawText("ENGLISH", 60f, 220f, paint)
            val text = LocalOcr.recognize(context, bitmap).uppercase()
            assertTrue("Russian OCR failed", "МАТЕМАТИКА" in text)
            assertTrue("English OCR failed", "ENGLISH" in text)
        } finally { bitmap.recycle() }
    }
}
