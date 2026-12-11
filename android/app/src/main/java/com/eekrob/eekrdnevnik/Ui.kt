package com.eekrob.eekrdnevnik

import android.content.Context
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.json.JSONObject
import com.kyant.backdrop.backdrops.rememberCanvasBackdrop

private fun color(value: String) = Color(android.graphics.Color.parseColor("#$value"))
data class EekrPalette(val background: Color, val surface: Color, val raised: Color, val border: Color,
    val accent: Color, val text: Color, val muted: Color, val success: Color, val warning: Color,
    val error: Color, val radius: Int, val control: Int, val spacing: Int, val inset: Int, val alpha: Float)
object EekrThemes {
    private val base = listOf("System", "eekr Dark", "eekr AMOLED", "eekr Light", "eekr Glass")

    fun tokens(context: Context): JSONObject =
        JSONObject(context.assets.open("eekr.json").bufferedReader().use { it.readText() })

    fun names(raw: JSONObject): List<String> {
        val order = raw.getJSONArray("themeOrder")
        return base + List(order.length(), order::getString)
    }

    fun names(context: Context): List<String> = names(tokens(context))

    fun light(raw: JSONObject, theme: String, systemLight: Boolean): Boolean = when (theme) {
        "System" -> systemLight
        "eekr Light" -> true
        else -> raw.getJSONObject("themes").optJSONObject(theme)?.optString("appearance") == "light"
    }
}

internal fun eekrPalette(raw: JSONObject, light: Boolean, prefs: Preferences): EekrPalette {
    val colors = raw.getJSONObject(if (light) "light" else "dark")
    val geometry = raw.getJSONObject("geometry")
    val preset = raw.getJSONObject("themes").optJSONObject(prefs.theme)
    fun from(key: String) = color(preset?.optString(key, colors.getString(key)) ?: colors.getString(key))
    val accent = if (prefs.accent.isBlank()) from("accent") else runCatching { color(prefs.accent) }.getOrElse { from("accent") }
    return EekrPalette(if (prefs.theme == "eekr AMOLED") Color.Black else from("background"), from("surface"), from("raised"),
        from("border"), accent, from("text"), from("muted"), from("success"), from("warning"), from("error"),
        geometry.getInt("card"), geometry.getInt("control"), if (prefs.compact) 8 else geometry.getInt("spacing"),
        if (prefs.compact) 12 else geometry.getInt("inset"), prefs.opacity * if (prefs.theme == "eekr Glass") .78f else 1f)
}
val Eekr = staticCompositionLocalOf<EekrPalette> { error("eekrUI") }
val EekrBrand = staticCompositionLocalOf<FontFamily> { FontFamily.SansSerif }
val EekrMono = staticCompositionLocalOf<FontFamily> { FontFamily.Monospace }

@Composable fun EekrTheme(prefs: Preferences, content: @Composable () -> Unit) {
    val context = LocalContext.current
    val built = remember(context) { EekrThemes.tokens(context) }
    val light = EekrThemes.light(built, prefs.theme, !androidx.compose.foundation.isSystemInDarkTheme())
    val p = remember(prefs, light) { eekrPalette(built, light, prefs) }
    val brand = remember { FontFamily(android.graphics.Typeface.createFromAsset(context.assets, "Unbounded.ttf")) }
    val body = remember { FontFamily(android.graphics.Typeface.createFromAsset(context.assets, "Inter.ttf")) }
    val mono = remember { FontFamily(android.graphics.Typeface.createFromAsset(context.assets, "JetBrainsMono.ttf")) }
    val typography = Typography(
        bodyLarge = TextStyle(fontFamily = body, fontSize = 16.sp, lineHeight = 23.sp),
        bodyMedium = TextStyle(fontFamily = body, fontSize = 14.sp, lineHeight = 20.sp),
        bodySmall = TextStyle(fontFamily = body, fontSize = 12.sp, lineHeight = 17.sp),
        titleLarge = TextStyle(fontFamily = brand, fontSize = 20.sp, lineHeight = 28.sp),
        titleMedium = TextStyle(fontFamily = brand, fontSize = 14.sp, lineHeight = 21.sp),
        labelLarge = TextStyle(fontFamily = body, fontSize = 14.sp, lineHeight = 20.sp)
    )
    val scheme = if (light) lightColorScheme(primary = p.accent, background = p.background, surface = p.surface,
        onSurface = p.text, onBackground = p.text, onPrimary = if (p.accent.luminance() > .179f) Color.Black else Color.White, error = p.error, outline = p.border,
        secondaryContainer = p.raised, onSecondaryContainer = p.accent, surfaceContainer = p.surface,
        surfaceContainerHigh = p.raised, onSurfaceVariant = p.muted, outlineVariant = p.border, inverseSurface = p.text, inverseOnSurface = p.background)
    else darkColorScheme(primary = p.accent, background = p.background, surface = p.surface,
        onSurface = p.text, onBackground = p.text, onPrimary = if (p.accent.luminance() > .179f) Color.Black else Color.White, error = p.error, outline = p.border,
        secondaryContainer = p.raised, onSecondaryContainer = p.accent, surfaceContainer = p.surface,
        surfaceContainerHigh = p.raised, onSurfaceVariant = p.muted, outlineVariant = p.border, inverseSurface = p.text, inverseOnSurface = p.background)
    val level = currentGlassLevel(prefs)
    val background = rememberCanvasBackdrop {
        drawRect(Brush.linearGradient(listOf(p.background, p.raised, p.background)))
    }
    CompositionLocalProvider(Eekr provides p, EekrBrand provides brand, EekrMono provides mono,
        LocalGlassLevel provides level, LocalGlassPrefs provides prefs, LocalGlassBackdrop provides background) {
        MaterialTheme(colorScheme = scheme, typography = typography, content = content)
    }
}

@Composable fun EekrCard(modifier: Modifier = Modifier, glass: Boolean = false, content: @Composable ColumnScope.() -> Unit) {
    val p = Eekr.current
    val shape = RoundedCornerShape(p.radius.dp)
    val actualGlass = glass && LocalGlassPrefs.current.glassCards && LocalGlassLevel.current in listOf(GlassLevel.BLUR, GlassLevel.REFRACTION)
    val effect = glassSurface(shape, actualGlass)
    Surface(modifier = modifier.fillMaxWidth().then(effect), color = Color.Transparent, shape = shape, border = BorderStroke(1.dp, p.border)) {
        Column((if (actualGlass) Modifier else Modifier.background(if (glass) Brush.linearGradient(listOf(p.raised.copy(alpha = p.alpha), p.surface.copy(alpha = p.alpha)))
            else Brush.linearGradient(listOf(p.surface.copy(alpha = p.alpha), p.surface.copy(alpha = p.alpha)))))
            .padding(p.spacing.dp + 2.dp), verticalArrangement = Arrangement.spacedBy(8.dp), content = content)
    }
}

@Composable fun EekrButton(label: String, modifier: Modifier = Modifier, primary: Boolean = false, enabled: Boolean = true, action: () -> Unit) {
    val p = Eekr.current
    val shape = RoundedCornerShape((p.control + 6).dp)
    val actualGlass = enabled && primary && LocalGlassPrefs.current.glassButtons && LocalGlassLevel.current in listOf(GlassLevel.BLUR, GlassLevel.REFRACTION)
    val effect = glassSurface(shape, actualGlass)
    Button(onClick = action, modifier = modifier.defaultMinSize(minHeight = 44.dp).then(effect), enabled = enabled,
        shape = shape, border = if (primary) null else BorderStroke(1.dp, p.border), colors = ButtonDefaults.buttonColors(
            containerColor = if (actualGlass) Color.Transparent else if (primary) p.accent else p.raised,
            contentColor = if (actualGlass) p.text else if (primary) MaterialTheme.colorScheme.onPrimary else p.text
        )) { Text(label) }
}

@Composable fun EekrField(value: String, onValue: (String) -> Unit, label: String, secure: Boolean = false, multiline: Boolean = false) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(label, style = MaterialTheme.typography.bodySmall, color = Eekr.current.muted)
        OutlinedTextField(value, onValue, Modifier.fillMaxWidth(),
            singleLine = !multiline, shape = RoundedCornerShape(Eekr.current.control.dp),
            visualTransformation = if (secure) PasswordVisualTransformation() else VisualTransformation.None,
            keyboardOptions = if (secure) androidx.compose.foundation.text.KeyboardOptions(keyboardType = androidx.compose.ui.text.input.KeyboardType.Password)
                              else androidx.compose.foundation.text.KeyboardOptions.Default)
    }
}

@Composable fun EekrProgress(progress: Float, modifier: Modifier = Modifier) {
    val p = Eekr.current
    Box(modifier.fillMaxWidth().height(4.dp).clip(RoundedCornerShape(4.dp)).background(p.border)) {
        Box(Modifier.fillMaxWidth(progress.coerceIn(0f, 1f)).fillMaxHeight().background(p.accent))
    }
}

@Composable fun EekrEmpty(title: String, message: String = "") = EekrCard {
    Text(title, style = MaterialTheme.typography.titleMedium)
    if (message.isNotBlank()) Text(message, color = Eekr.current.muted)
}

@Composable fun Caption(text: String, tone: Color = Eekr.current.muted) =
    Text(text, color = tone, style = MaterialTheme.typography.bodySmall)

@Composable fun EekrToggle(title: String, enabled: Boolean, action: (Boolean) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f))
        EekrGlassSwitch(enabled, action)
    }
}

@Composable fun <T> EekrMenu(title: String, choices: List<T>, text: (T) -> String, change: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        val p = Eekr.current
        val glass = LocalGlassPrefs.current.glassControls && LocalGlassLevel.current in listOf(GlassLevel.BLUR, GlassLevel.REFRACTION)
        val shape = RoundedCornerShape((p.control + 4).dp)
        val effect = glassSurface(shape, glass)
        OutlinedButton(onClick = { open = true }, enabled = choices.isNotEmpty(),
            shape = shape, border = BorderStroke(1.dp, p.border),
            colors = ButtonDefaults.outlinedButtonColors(containerColor = if (glass) Color.Transparent else p.raised, contentColor = p.text),
            modifier = Modifier.defaultMinSize(minHeight = 48.dp).then(effect)) {
            Text(title, Modifier.weight(1f, fill = false))
            Spacer(Modifier.width(6.dp))
            Icon(Icons.Outlined.KeyboardArrowDown, contentDescription = "Раскрыть", tint = p.accent, modifier = Modifier.size(18.dp))
        }
        DropdownMenu(open, { open = false }, modifier = if (glass) Modifier.then(glassSurface(shape, true)) else Modifier,
            shape = shape, containerColor = if (glass) Color.Transparent else p.surface) {
            choices.forEach { value -> DropdownMenuItem(text = { Text(text(value)) }, onClick = { open = false; change(value) }) }
        }
    }
}

fun shareText(context: Context, title: String, value: String) {
    val intent = android.content.Intent(android.content.Intent.ACTION_SEND).setType("text/plain")
        .putExtra(android.content.Intent.EXTRA_TEXT, value).putExtra(android.content.Intent.EXTRA_SUBJECT, title)
    context.startActivity(android.content.Intent.createChooser(intent, title))
}
