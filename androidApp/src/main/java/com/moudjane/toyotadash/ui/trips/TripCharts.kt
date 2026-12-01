package com.moudjane.toyotadash.ui.trips

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.moudjane.toyotadash.core.trip.TripPoint
import com.moudjane.toyotadash.ui.obd.Flat
import com.moudjane.toyotadash.ui.obd.Tnum
import kotlin.math.abs
import kotlin.math.max

/** 0 → 1 once, when a chart first appears: lines draw themselves left to right. */
@Composable
internal fun rememberReveal(key: Any?): Float {
    val a = remember(key) { Animatable(0f) }
    LaunchedEffect(key) { a.animateTo(1f, tween(700, easing = FastOutSlowInEasing)) }
    return a.value
}

/** Card frame shared by every chart: title + headline value on top, the chart, axis labels under. */
@Composable
internal fun ChartBlock(
    title: String,
    headline: String? = null,
    headlineColor: Color = Flat.text,
    legend: (@Composable () -> Unit)? = null,
    xLabels: List<String> = emptyList(),
    /** One label per bar, centred under it (bar charts) instead of start / middle / end. */
    centeredLabels: Boolean = false,
    modifier: Modifier = Modifier,
    chart: @Composable () -> Unit,
) {
    Column(modifier) {
        Row(verticalAlignment = Alignment.Bottom) {
            Text(title, color = Flat.text3, fontSize = 11.sp, letterSpacing = 2.sp, fontWeight = FontWeight.Medium)
            Spacer(Modifier.weight(1f))
            legend?.invoke()
            headline?.let {
                Spacer(Modifier.width(14.dp))
                Text(it, color = headlineColor, fontSize = 15.sp, style = Tnum)
            }
        }
        Spacer(Modifier.height(8.dp))
        chart()
        if (xLabels.isNotEmpty()) {
            Spacer(Modifier.height(4.dp))
            Row(Modifier.fillMaxWidth()) {
                xLabels.forEachIndexed { i, l ->
                    Text(
                        l, color = Flat.text3, fontSize = 11.sp, style = Tnum, modifier = Modifier.weight(1f),
                        textAlign = when {
                            centeredLabels -> TextAlign.Center
                            i == 0 -> TextAlign.Start
                            i == xLabels.lastIndex -> TextAlign.End
                            else -> TextAlign.Center
                        },
                    )
                }
            }
        }
    }
}

@Composable
internal fun LegendDot(text: String, color: Color) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(start = 12.dp)) {
        Box(Modifier.size(8.dp).clip(RoundedCornerShape(2.dp)).background(color))
        Spacer(Modifier.width(6.dp))
        Text(text, color = Flat.text2, fontSize = 11.sp)
    }
}

/** Faint horizontal guide lines at the given fractions of the height (0 = bottom). */
private fun DrawScope.guides(fractions: List<Float>, dashed: Boolean = true) {
    val effect = if (dashed) PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 4.dp.toPx())) else null
    for (f in fractions) {
        val y = size.height * (1f - f)
        drawLine(Flat.line, Offset(0f, y), Offset(size.width, y), 1.dp.toPx(), pathEffect = effect)
    }
}

/**
 * A value over the trip's time: line + flat area under it.
 * [band] highlights moments (e.g. driving on electricity) as a tinted strip behind the line.
 */
@Composable
internal fun SeriesChart(
    points: List<TripPoint>,
    select: (TripPoint) -> Float?,
    color: Color,
    yMin: Float,
    yMax: Float,
    modifier: Modifier = Modifier,
    band: ((TripPoint) -> Boolean)? = null,
    bandColor: Color = Flat.regen,
    guideValues: List<Float> = emptyList(),
    fill: Boolean = true,
) {
    val reveal = rememberReveal(points.size)
    Canvas(modifier) {
        if (points.size < 2 || yMax <= yMin) { guides(listOf(0f)); return@Canvas }
        val tEnd = points.last().t.coerceAtLeast(1f)
        fun x(t: Float) = t / tEnd * size.width
        fun y(v: Float) = size.height * (1f - ((v - yMin) / (yMax - yMin)).coerceIn(0f, 1f))
        val clipX = size.width * reveal

        // Band (contiguous runs where band(point) is true)
        if (band != null) {
            var runStart: Float? = null
            for ((i, p) in points.withIndex()) {
                val on = band(p)
                if (on && runStart == null) runStart = p.t
                val endRun = runStart != null && (!on || i == points.lastIndex)
                if (endRun) {
                    val x0 = x(runStart!!)
                    val x1 = minOf(x(p.t), clipX)
                    if (x1 > x0) drawRect(bandColor.copy(alpha = 0.13f), Offset(x0, 0f), Size(x1 - x0, size.height))
                    runStart = null
                }
            }
        }
        guides(listOf(0f) + guideValues.map { (it - yMin) / (yMax - yMin) })

        val line = Path()
        val area = Path()
        var open = false
        var firstX = 0f
        var lastX = 0f
        fun closeArea() {
            if (open && fill) {
                area.lineTo(lastX, size.height); area.lineTo(firstX, size.height); area.close()
            }
            open = false
        }
        for (p in points) {
            val px = x(p.t)
            if (px > clipX) break
            val v = select(p)
            if (v == null) { closeArea(); continue }
            val py = y(v)
            if (!open) {
                line.moveTo(px, py); area.moveTo(px, py); firstX = px; open = true
            } else {
                line.lineTo(px, py); area.lineTo(px, py)
            }
            lastX = px
        }
        closeArea()
        if (fill) drawPath(area, color.copy(alpha = 0.10f))
        drawPath(line, color, style = Stroke(2.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
    }
}

/**
 * Battery power around a zero line: drawn power up (white), recovered power down (green).
 * Points are bucketed to the pixel width, keeping each bucket's peak, so spikes stay visible.
 */
@Composable
internal fun PowerChart(points: List<TripPoint>, modifier: Modifier = Modifier, scaleKw: Float = 20f) {
    val reveal = rememberReveal(points.size)
    Canvas(modifier) {
        val mid = size.height / 2f
        drawLine(Flat.line, Offset(0f, mid), Offset(size.width, mid), 1.dp.toPx())
        if (points.size < 2) return@Canvas
        val buckets = (size.width / 4.dp.toPx()).toInt().coerceAtLeast(10)
        val tEnd = points.last().t.coerceAtLeast(1f)
        val up = FloatArray(buckets)
        val down = FloatArray(buckets)
        for (p in points) {
            val kw = p.kw ?: continue
            val b = ((p.t / tEnd) * (buckets - 1)).toInt().coerceIn(0, buckets - 1)
            if (kw > 0) up[b] = max(up[b], kw) else down[b] = max(down[b], -kw)
        }
        val step = size.width / buckets
        val w = step * 0.62f
        val shown = (buckets * reveal).toInt()
        for (b in 0 until shown) {
            val x = b * step + (step - w) / 2
            val hu = (up[b] / scaleKw).coerceIn(0f, 1f) * (mid - 1f)
            val hd = (down[b] / scaleKw).coerceIn(0f, 1f) * (mid - 1f)
            if (hu > 0.5f) drawRoundRect(Flat.text2, Offset(x, mid - hu), Size(w, hu), CornerRadius(1.5f))
            if (hd > 0.5f) drawRoundRect(Flat.regen, Offset(x, mid), Size(w, hd), CornerRadius(1.5f))
        }
    }
}

/**
 * Vertical bars (one per day or per trip), optional dashed average line.
 * [highlight] = index drawn in full white (e.g. the selected or latest bar).
 */
@Composable
internal fun BarChart(
    values: List<Float?>,
    modifier: Modifier = Modifier,
    color: (Int, Float) -> Color = { _, _ -> Flat.text2 },
    average: Float? = null,
    maxValue: Float? = null,
) {
    val reveal = rememberReveal(values.size)
    Canvas(modifier) {
        guides(listOf(0f), dashed = false)
        if (values.isEmpty()) return@Canvas
        val top = (maxValue ?: values.filterNotNull().maxOrNull() ?: 0f).coerceAtLeast(0.001f) * 1.1f
        val n = values.size
        val slot = size.width / n
        val w = (slot * 0.56f).coerceAtMost(28.dp.toPx())
        for ((i, v) in values.withIndex()) {
            if (v == null || v <= 0f) {
                // Empty slot: a tiny tick so the day still reads as "nothing"
                drawRect(Flat.track, Offset(i * slot + (slot - w) / 2, size.height - 2.dp.toPx()), Size(w, 2.dp.toPx()))
                continue
            }
            val h = (v / top * size.height * reveal).coerceAtLeast(2.dp.toPx())
            drawRoundRect(
                color(i, v), Offset(i * slot + (slot - w) / 2, size.height - h), Size(w, h),
                CornerRadius(3.dp.toPx()),
            )
        }
        average?.let {
            val y = size.height * (1f - it / top)
            drawLine(
                Flat.text, Offset(0f, y), Offset(size.width, y), 1.dp.toPx(),
                pathEffect = PathEffect.dashPathEffect(floatArrayOf(6.dp.toPx(), 5.dp.toPx())),
            )
        }
    }
}

/** One horizontal bar split into coloured shares (e.g. EV / petrol / stopped). */
@Composable
internal fun SplitBar(parts: List<Pair<Float, Color>>, modifier: Modifier = Modifier) {
    val reveal = rememberReveal(parts.map { it.first })
    Canvas(modifier) {
        val total = parts.sumOf { it.first.toDouble() }.toFloat()
        val r = CornerRadius(size.height / 2)
        drawRoundRect(Flat.track, cornerRadius = r)
        if (total <= 0f) return@Canvas
        val gap = 3.dp.toPx()
        var x = 0f
        val visible = parts.filter { it.first / total > 0.005f }
        for ((i, part) in visible.withIndex()) {
            val w = part.first / total * size.width * reveal
            val drawW = if (i < visible.lastIndex) (w - gap).coerceAtLeast(0f) else w
            if (drawW > 0f) drawRoundRect(part.second, Offset(x, 0f), Size(drawW, size.height), r)
            x += w
        }
    }
}

/** Thin ring showing a share (0–100), e.g. electric distance. */
@Composable
internal fun ShareRing(pct: Float?, color: Color, modifier: Modifier = Modifier) {
    val reveal = rememberReveal(pct)
    Canvas(modifier) {
        val stroke = 7.dp.toPx()
        val inset = stroke / 2
        val arcSize = Size(size.width - stroke, size.height - stroke)
        drawArc(Flat.track, -90f, 360f, false, Offset(inset, inset), arcSize, style = Stroke(stroke))
        val sweep = ((pct ?: 0f) / 100f).coerceIn(0f, 1f) * 360f * reveal
        if (abs(sweep) > 0.5f) {
            drawArc(color, -90f, sweep, false, Offset(inset, inset), arcSize, style = Stroke(stroke, cap = StrokeCap.Round))
        }
    }
}
