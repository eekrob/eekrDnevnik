package com.eekrob.eekrdnevnik

import android.content.Context
import android.os.Build
import android.os.PowerManager
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.snap
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.kyant.backdrop.Backdrop
import com.kyant.backdrop.backdrops.layerBackdrop
import com.kyant.backdrop.backdrops.rememberLayerBackdrop
import com.kyant.backdrop.drawBackdrop
import com.kyant.backdrop.effects.blur
import com.kyant.backdrop.effects.lens
import com.kyant.backdrop.effects.vibrancy
import com.kyant.backdrop.highlight.Highlight

enum class GlassLevel { CLASSIC, STATIC, BLUR, REFRACTION }
fun glassLevel(api: Int, enabled: Boolean, quality: String, profile: String, powerSave: Boolean): GlassLevel = when {
    !enabled || quality == "off" || profile == "Classic" -> GlassLevel.CLASSIC
    powerSave || quality == "economy" || api < 31 || profile == "eekr Glass" || profile == "Dark Glass" -> GlassLevel.STATIC
    api < 33 || profile == "Frosted Glass" -> GlassLevel.BLUR
    else -> GlassLevel.REFRACTION
}
@Composable fun currentGlassLevel(prefs: Preferences): GlassLevel {
    val context = LocalContext.current
    val manager = context.getSystemService(PowerManager::class.java)
    var powerSave by remember { mutableStateOf(manager.isPowerSaveMode) }
    DisposableEffect(manager) {
        val receiver = object : android.content.BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: android.content.Intent?) { powerSave = manager.isPowerSaveMode }
        }
        androidx.core.content.ContextCompat.registerReceiver(context, receiver,
            android.content.IntentFilter(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED),
            androidx.core.content.ContextCompat.RECEIVER_NOT_EXPORTED)
        onDispose { context.unregisterReceiver(receiver) }
    }
    return glassLevel(Build.VERSION.SDK_INT, prefs.glassEnabled, prefs.glassQuality, prefs.glassProfile, powerSave)
}

@Composable
fun GlassNavBar(prefs: Preferences, page: String, backdrop: Backdrop?, level: GlassLevel, select: (String) -> Unit, modifier: Modifier = Modifier, dense: Boolean = false) {
    val p = Eekr.current
    val shape = RoundedCornerShape(prefs.glassRadius.coerceIn(16f, 40f).dp)
    val opacity = prefs.glassOpacity.coerceIn(.15f, 1f)
    val glass = if (!prefs.glassNav) GlassLevel.CLASSIC else level
    val surface = when {
        (glass == GlassLevel.REFRACTION || glass == GlassLevel.BLUR) && backdrop != null ->
            Modifier.drawBackdrop(backdrop = backdrop, shape = { shape }, effects = {
                vibrancy()
                blur((prefs.glassBlur.coerceIn(0f, 24f) * if (prefs.glassQuality == "balanced") .7f else 1f).dp.toPx())
                if (glass == GlassLevel.REFRACTION) lens(14.dp.toPx(), prefs.glassRefraction.coerceIn(0f, 32f).dp.toPx(), depthEffect = true)
            }, highlight = if (prefs.glassHighlights) ({ Highlight.Default.copy(alpha = prefs.glassHighlightStrength.coerceIn(0f, 1f)) }) else null,
                onDrawSurface = { drawRect(lerp(p.surface, p.accent, prefs.glassTint.coerceIn(0f, .5f)).copy(alpha = opacity)) })
        glass == GlassLevel.STATIC -> Modifier.background(Brush.verticalGradient(listOf(p.raised.copy(alpha = .98f), p.surface.copy(alpha = .94f))), shape)
            .border(1.dp, p.border, shape)
        else -> Modifier.background(p.surface, shape).border(1.dp, p.border, shape)
    }
    val target = destinations.indexOfFirst { it.id == page }.coerceAtLeast(0)
    BoxWithConstraints(modifier.fillMaxWidth().then(surface).padding(5.dp)) {
        val width = maxWidth / destinations.size
        val fontScale = LocalDensity.current.fontScale
        val abbreviated = width < 72.dp || fontScale > 1.15f
        val showLabels = fontScale <= 1.6f && width >= 45.dp
        val direction = LocalLayoutDirection.current
        val offset by animateDpAsState(targetValue = width * target,
            animationSpec = if (prefs.motion && prefs.glassMotion) spring(dampingRatio = .72f, stiffness = 420f) else snap(), label = "glass-tab")
        val stretch by animateFloatAsState(if (prefs.motion && prefs.glassMotion && kotlin.math.abs(offset.value - (width * target).value) > 3f) 1.12f else 1f,
            animationSpec = if (prefs.motion && prefs.glassMotion) spring(dampingRatio = .7f, stiffness = 430f) else snap(), label = "glass-stretch")
        Box(Modifier.offset(x = if (direction == LayoutDirection.Ltr) offset else -offset)
            .width(width).height(if (dense) 44.dp else 58.dp).padding(horizontal = 4.dp).graphicsLayer { scaleX = stretch }.background(p.accent.copy(alpha = .16f), RoundedCornerShape(24.dp)))
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            destinations.forEachIndexed { i, tab ->
                val targetModifier = Modifier.weight(1f).heightIn(min = if (dense) 44.dp else 58.dp)
                    .selectable(selected = i == target, onClick = { select(tab.id) }, role = Role.Tab)
                    .semantics { contentDescription = tab.title }
                    .padding(vertical = if (dense) 3.dp else 8.dp, horizontal = 1.dp)
                val tone = if (i == target) p.text else p.muted
                val iconTone = if (i == target) p.accent else p.muted
                val label = if (abbreviated) when(tab.id) { "schedule" -> "Распис."; "settings" -> "Настр."; else -> tab.title } else tab.title
                if (dense) Row(targetModifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.Center) {
                    Icon(tab.icon, contentDescription = null, tint = iconTone, modifier = Modifier.size(18.dp))
                    if (showLabels) { Spacer(Modifier.width(3.dp)); Text(label, color = tone, maxLines = 1, overflow = TextOverflow.Ellipsis, fontSize = 10.sp) }
                } else Column(targetModifier, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                    Icon(tab.icon, contentDescription = null, tint = iconTone, modifier = Modifier.size(22.dp))
                    if (showLabels) Text(label, color = tone, maxLines = 1, overflow = TextOverflow.Ellipsis, fontSize = if (abbreviated) 9.sp else 10.sp,
                        textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                }

            }
        }
    }
}

val LocalGlassLevel = staticCompositionLocalOf { GlassLevel.CLASSIC }
val LocalGlassPrefs = staticCompositionLocalOf { Preferences(glassEnabled = false) }
val LocalGlassBackdrop = staticCompositionLocalOf<Backdrop?> { null }

@Composable
fun glassSurface(shape: Shape, active: Boolean, source: Backdrop? = null): Modifier {
    val level = LocalGlassLevel.current
    val prefs = LocalGlassPrefs.current
    val backdrop = source ?: LocalGlassBackdrop.current
    val palette = Eekr.current
    if (!active || backdrop == null || level !in listOf(GlassLevel.BLUR, GlassLevel.REFRACTION)) return Modifier
    return Modifier.drawBackdrop(backdrop = backdrop, shape = { shape }, effects = {
        vibrancy()
        blur((prefs.glassBlur.coerceIn(0f, 24f) * .75f).dp.toPx())
        if (level == GlassLevel.REFRACTION) lens(10.dp.toPx(), (prefs.glassRefraction.coerceIn(0f, 32f) * .65f).dp.toPx(), depthEffect = true)
    }, highlight = if (prefs.glassHighlights) ({ Highlight.Default.copy(alpha = prefs.glassHighlightStrength.coerceIn(0f, 1f)) }) else null,
        onDrawSurface = { drawRect(lerp(palette.surface, palette.accent, prefs.glassTint.coerceIn(0f, .5f)).copy(alpha = prefs.glassOpacity.coerceIn(.35f, 1f))) })
}

@Composable
fun EekrGlassSwitch(checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    val prefs = LocalGlassPrefs.current
    val p = Eekr.current
    val level = LocalGlassLevel.current
    val enabled = prefs.glassControls && level in listOf(GlassLevel.BLUR, GlassLevel.REFRACTION)
    if (!enabled) { Switch(checked, onCheckedChange); return }
    val backdrop = rememberLayerBackdrop()
    val haptic = LocalHapticFeedback.current
    val offset by animateDpAsState(if (checked) 22.dp else 2.dp,
        animationSpec = if (prefs.motion && prefs.glassMotion) spring(dampingRatio = .75f, stiffness = 450f) else snap(), label = "glass-switch")
    Box(Modifier.width(58.dp).height(48.dp).toggleable(value = checked, role = Role.Switch, onValueChange = {
        if (prefs.haptics) haptic.performHapticFeedback(HapticFeedbackType.LongPress)
        onCheckedChange(it)
    }), contentAlignment = Alignment.Center) {
        val shape = RoundedCornerShape(18.dp)
        Box(Modifier.width(52.dp).height(30.dp)) {
            Box(Modifier.fillMaxSize().layerBackdrop(backdrop).background(Brush.horizontalGradient(
                if (checked) listOf(p.accent.copy(alpha = .75f), p.accent) else listOf(p.border, p.raised)), shape).border(1.dp,p.border,shape))
            Box(Modifier.offset(x = offset, y = 2.dp).size(26.dp)
                .then(glassSurface(RoundedCornerShape(15.dp), true, backdrop))
                .border(1.dp, p.text.copy(alpha = .38f), RoundedCornerShape(15.dp)))
        }
    }
}
@Composable
fun EekrSlider(value: Float, onValueChange: (Float) -> Unit, valueRange: ClosedFloatingPointRange<Float>) {
    val p = Eekr.current
    val glass = LocalGlassPrefs.current.glassControls && LocalGlassLevel.current in listOf(GlassLevel.BLUR, GlassLevel.REFRACTION)
    val effect = glassSurface(RoundedCornerShape(22.dp), glass)
    Slider(value = value, onValueChange = onValueChange, valueRange = valueRange,
        modifier = Modifier.then(effect).then(if (glass) Modifier.padding(horizontal = 8.dp) else Modifier),
        colors = SliderDefaults.colors(thumbColor = p.accent, activeTrackColor = p.accent, inactiveTrackColor = p.border))
}
@Composable
fun EekrAlertDialog(onDismissRequest: () -> Unit, confirmButton: @Composable () -> Unit,
                    title: (@Composable () -> Unit)? = null,
                    text: (@Composable () -> Unit)? = null,
                    dismissButton: (@Composable () -> Unit)? = null) {
    val p = Eekr.current
    val glass = LocalGlassPrefs.current.glassDialogs && LocalGlassLevel.current in listOf(GlassLevel.BLUR, GlassLevel.REFRACTION)
    val shape = RoundedCornerShape(26.dp)
    AlertDialog(onDismissRequest = onDismissRequest, confirmButton = confirmButton, title = title, text = text, dismissButton = dismissButton,
        shape = shape, modifier = if (glass) Modifier.then(glassSurface(shape, true)).border(1.dp,p.border,shape) else Modifier,
        containerColor = if (glass) Color.Transparent else p.surface)
}
@Composable
fun GlassSettings(prefs: Preferences, change: ((Preferences) -> Preferences) -> Unit) {
    val level = LocalGlassLevel.current
    EekrCard {
        Text("Liquid Glass", style = MaterialTheme.typography.titleMedium)
        Caption(when (level) {
            GlassLevel.REFRACTION -> "Backdrop · преломление (Android 13+)"
            GlassLevel.BLUR -> "Backdrop · размытие (Android 12+)"
            GlassLevel.STATIC -> "Облегчённый eekr Glass"
            GlassLevel.CLASSIC -> "Classic · эффекты отключены"
        })
        EekrToggle("Liquid Glass", prefs.glassEnabled) { enabled -> change { it.copy(glassEnabled = enabled) } }
        EekrToggle("Стеклянная навигация", prefs.glassNav) { enabled -> change { it.copy(glassNav = enabled) } }
        EekrMenu(prefs.glassProfile, listOf("Automatic", "Liquid Glass", "Frosted Glass", "Clear Glass", "Dark Glass", "eekr Glass", "Classic", "Custom"), { it }) {
            profile -> change { value ->
                when (profile) {
                    "Clear Glass" -> value.copy(glassProfile = profile, glassOpacity = .25f, glassBlur = 2f)
                    "Frosted Glass" -> value.copy(glassProfile = profile, glassOpacity = .65f, glassBlur = 18f)
                    "Dark Glass" -> value.copy(glassProfile = profile, glassOpacity = .9f)
                    else -> value.copy(glassProfile = profile)
                }
            }
        }
        val quality = mapOf("automatic" to "Автоматическое", "max" to "Максимальное", "balanced" to "Сбалансированное", "economy" to "Энергосберегающее", "off" to "Отключено")
        EekrMenu(quality[prefs.glassQuality] ?: quality.getValue("automatic"), quality.keys.toList(), { quality.getValue(it) }) { mode -> change { it.copy(glassQuality = mode) } }
        Caption("Размытие · ${prefs.glassBlur.toInt()}")
        EekrSlider(prefs.glassBlur.coerceIn(0f, 24f), { value -> change { it.copy(glassBlur = value) } }, valueRange = 0f..24f)
        Caption("Преломление · ${prefs.glassRefraction.toInt()}")
        EekrSlider(prefs.glassRefraction.coerceIn(0f, 32f), { value -> change { it.copy(glassRefraction = value) } }, valueRange = 0f..32f)
        Caption("Непрозрачность · ${(prefs.glassOpacity * 100).toInt()}%")
        EekrSlider(prefs.glassOpacity.coerceIn(.15f, 1f), { value -> change { it.copy(glassOpacity = value) } }, valueRange = .15f..1f)
        Caption("Скругление · ${prefs.glassRadius.toInt()}")
        EekrSlider(prefs.glassRadius.coerceIn(16f, 40f), { value -> change { it.copy(glassRadius = value) } }, valueRange = 16f..40f)
        EekrToggle("Стеклянные карточки", prefs.glassCards) { v -> change { it.copy(glassCards = v) } }
        EekrToggle("Стеклянные основные кнопки", prefs.glassButtons) { v -> change { it.copy(glassButtons = v) } }
        EekrToggle("Стеклянная верхняя панель", prefs.glassHeader) { v -> change { it.copy(glassHeader = v) } }
        EekrToggle("Стеклянные переключатели и ползунки", prefs.glassControls) { v -> change { it.copy(glassControls = v) } }
        EekrToggle("Стеклянные диалоги", prefs.glassDialogs) { v -> change { it.copy(glassDialogs = v) } }
        Caption("Тонирование · ${(prefs.glassTint * 100).toInt()}%")
        EekrSlider(prefs.glassTint.coerceIn(0f, .5f), { v -> change { it.copy(glassTint = v) } }, valueRange = 0f..0.5f)
        Caption("Интенсивность бликов · ${(prefs.glassHighlightStrength * 100).toInt()}%")
        EekrSlider(prefs.glassHighlightStrength.coerceIn(0f, 1f), { v -> change { it.copy(glassHighlightStrength = v) } }, valueRange = 0f..1f)
        EekrToggle("Блики", prefs.glassHighlights) { value -> change { it.copy(glassHighlights = value) } }
        EekrToggle("Анимация индикатора", prefs.glassMotion) { value -> change { it.copy(glassMotion = value) } }
        val backdrop = rememberLayerBackdrop()
        var selected by remember { mutableStateOf("home") }
        val palette = Eekr.current
        Box(Modifier.fillMaxWidth().height(136.dp)) {
            Box(Modifier.fillMaxSize().layerBackdrop(backdrop).background(Brush.linearGradient(listOf(palette.accent, palette.background, palette.raised))))
            GlassNavBar(prefs, selected, backdrop, level, { selected = it }, Modifier.align(Alignment.Center).padding(6.dp))
        }
        EekrButton("Сбросить Liquid Glass") {
            change { it.copy(glassEnabled = true, glassProfile = "Automatic", glassQuality = "automatic", glassBlur = 8f,
                glassRefraction = 24f, glassOpacity = .5f, glassRadius = 30f, glassHighlights = true, glassMotion = true, glassNav = true, glassCards = true, glassButtons = false, glassHeader = false, glassHighlightStrength = .75f, glassTint = .12f, glassControls = false, glassDialogs = false) }
        }
    }
}
