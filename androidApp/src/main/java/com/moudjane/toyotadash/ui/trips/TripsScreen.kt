package com.moudjane.toyotadash.ui.trips

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.moudjane.toyotadash.core.trip.FuelSource
import com.moudjane.toyotadash.core.trip.TripAccumulator
import com.moudjane.toyotadash.core.trip.TripPoint
import com.moudjane.toyotadash.core.trip.TripStats
import com.moudjane.toyotadash.core.trip.TripTotals
import com.moudjane.toyotadash.data.trip.TripRecorder
import com.moudjane.toyotadash.data.trip.TripStore
import com.moudjane.toyotadash.ui.obd.Flat
import com.moudjane.toyotadash.ui.obd.Tnum
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import kotlin.math.roundToInt

/**
 * Trip history, master / detail for a landscape screen:
 *
 *   TRAJETS  12 trajets · 340 km                                   Fermer
 *   ┌ Vue d'ensemble ─┐ │  overview: totals, km per day, consumption per trip, records
 *   │ EN COURS 3,2 km │ │  — or —
 *   │ AUJOURD'HUI     │ │  one trip: KPIs, time split, speed / battery / power / fuel charts
 *   │ 17:42  12,4 km  │ │
 *   └─────────────────┘ │
 */
@Composable
fun TripsScreen(onClose: () -> Unit) {
    val context = LocalContext.current
    val store = remember { TripStore.get(context) }
    val trips by store.trips.collectAsState()
    val current by TripRecorder.current.collectAsState()
    var selectedId by rememberSaveable { mutableStateOf<Long?>(null) }
    val selected = trips.firstOrNull { it.id == selectedId }

    Column(Modifier.fillMaxSize().background(Flat.bg).padding(horizontal = 36.dp, vertical = 16.dp)) {
        // ── Top line
        Row(Modifier.fillMaxWidth().height(40.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("TRAJETS", color = Flat.text, fontSize = 16.sp, letterSpacing = 3.sp, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.width(16.dp))
            if (trips.isNotEmpty()) {
                val totals = remember(trips) { TripTotals.of(trips) }
                Text(
                    "${trips.size} trajet${if (trips.size > 1) "s" else ""}  ·  ${km(totals.distanceKm)} km",
                    color = Flat.text2, fontSize = 14.sp, style = Tnum,
                )
            }
            Spacer(Modifier.weight(1f))
            Pill("Fermer", Flat.text, onClose)
        }
        Spacer(Modifier.height(10.dp))

        Row(Modifier.weight(1f).fillMaxWidth()) {
            // ── Left: list
            TripList(
                trips = trips, current = current, selectedId = selectedId,
                onSelect = { selectedId = it },
                modifier = Modifier.weight(0.36f).fillMaxHeight(),
            )
            Box(Modifier.padding(horizontal = 28.dp).width(1.dp).fillMaxHeight().background(Flat.line))
            // ── Right: detail
            Box(Modifier.weight(1f).fillMaxHeight()) {
                AnimatedContent(
                    targetState = selected,
                    transitionSpec = { fadeIn(tween(220)) togetherWith fadeOut(tween(120)) },
                    label = "trip-detail",
                ) { trip ->
                    if (trip == null) {
                        Overview(trips, onOpen = { selectedId = it })
                    } else {
                        TripDetail(trip, store, onDeleted = { store.delete(trip.id); selectedId = null })
                    }
                }
            }
        }
    }
}

// ── List ───────────────────────────────────────────────────────────────────

@Composable
private fun TripList(
    trips: List<TripStats>,
    current: TripStats?,
    selectedId: Long?,
    onSelect: (Long?) -> Unit,
    modifier: Modifier,
) {
    val byDay = remember(trips) { trips.groupBy { dayKey(it.startMs) } }
    LazyColumn(modifier) {
        item(key = "overview") {
            ListRow(selected = selectedId == null, onClick = { onSelect(null) }) {
                Text("Vue d'ensemble", color = Flat.text, fontSize = 18.sp)
                Text("Totaux, tendances et records", color = Flat.text3, fontSize = 13.sp)
            }
        }
        // The trip being recorded right now (not openable until it is closed).
        current?.takeIf { it.isMeaningful || it.durationS > 5f }?.let { live ->
            item(key = "live") { LiveRow(live) }
        }
        if (trips.isEmpty()) {
            item(key = "empty") {
                Column(Modifier.padding(top = 24.dp)) {
                    Text("Aucun trajet pour l'instant.", color = Flat.text, fontSize = 18.sp, fontWeight = FontWeight.Light)
                    Spacer(Modifier.height(6.dp))
                    Text(
                        "Chaque trajet s'enregistre tout seul : de la connexion du dongle à sa déconnexion.",
                        color = Flat.text3, fontSize = 14.sp, lineHeight = 19.sp,
                    )
                }
            }
        }
        for ((day, list) in byDay) {
            item(key = "day-$day") {
                Text(
                    dayLabel(list.first().startMs), color = Flat.text3, fontSize = 11.sp, letterSpacing = 2.sp,
                    fontWeight = FontWeight.Medium, modifier = Modifier.padding(top = 18.dp, bottom = 4.dp),
                )
            }
            items(list, key = { it.id }) { t ->
                ListRow(selected = t.id == selectedId, onClick = { onSelect(t.id) }) {
                    Row(verticalAlignment = Alignment.Bottom) {
                        Text(time(t.startMs), color = Flat.text2, fontSize = 15.sp, style = Tnum)
                        Spacer(Modifier.weight(1f))
                        Text(km(t.distanceKm), color = Flat.text, fontSize = 22.sp, fontWeight = FontWeight.Light, style = Tnum)
                        Text(" km", color = Flat.text2, fontSize = 13.sp, modifier = Modifier.padding(bottom = 3.dp))
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(duration(t.durationS), color = Flat.text3, fontSize = 13.sp, style = Tnum)
                        t.consumption?.let {
                            Dot(); Text("${dec(it)} L/100", color = Flat.text3, fontSize = 13.sp, style = Tnum)
                        }
                        t.evDistancePct?.let {
                            Dot(); Text("${it.roundToInt()} % EV", color = Flat.regen.copy(alpha = 0.85f), fontSize = 13.sp, style = Tnum)
                        }
                    }
                }
            }
        }
        item { Spacer(Modifier.height(24.dp)) }
    }
}

@Composable
private fun Dot() = Text("  ·  ", color = Flat.text3, fontSize = 13.sp)

/** A list entry: a white bar on the left marks the selection. */
@Composable
private fun ListRow(selected: Boolean, onClick: () -> Unit, content: @Composable () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(if (selected) Flat.track else Color.Transparent)
            .clickable(onClick = onClick)
            .padding(vertical = 10.dp),
    ) {
        Box(
            Modifier.padding(start = 6.dp, end = 12.dp).width(3.dp).height(40.dp)
                .clip(RoundedCornerShape(2.dp)).background(if (selected) Flat.text else Color.Transparent)
        )
        Column(Modifier.weight(1f).padding(end = 12.dp)) { content() }
    }
}

@Composable
private fun LiveRow(live: TripStats) {
    val pulse by rememberInfiniteTransition(label = "live").animateFloat(
        initialValue = 0.3f, targetValue = 1f,
        animationSpec = infiniteRepeatable(tween(1000), RepeatMode.Reverse), label = "live",
    )
    Row(
        Modifier.fillMaxWidth().padding(top = 8.dp)
            .clip(RoundedCornerShape(10.dp))
            .border(1.dp, Flat.regen.copy(alpha = 0.35f), RoundedCornerShape(10.dp))
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.size(8.dp).alpha(pulse).background(Flat.regen, CircleShape))
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text("EN COURS", color = Flat.regen, fontSize = 11.sp, letterSpacing = 2.sp, fontWeight = FontWeight.SemiBold)
            Text("Depuis ${time(live.startMs)}  ·  ${duration(live.durationS)}", color = Flat.text3, fontSize = 13.sp, style = Tnum)
        }
        Text(km(live.distanceKm), color = Flat.text, fontSize = 22.sp, fontWeight = FontWeight.Light, style = Tnum)
        Text(" km", color = Flat.text2, fontSize = 13.sp)
    }
}

// ── Overview ───────────────────────────────────────────────────────────────

@Composable
private fun Overview(trips: List<TripStats>, onOpen: (Long) -> Unit) {
    val totals = remember(trips) { TripTotals.of(trips) }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        Text("VUE D'ENSEMBLE", color = Flat.text2, fontSize = 13.sp, letterSpacing = 2.5.sp, fontWeight = FontWeight.Medium)
        Spacer(Modifier.height(6.dp))

        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            BigStat("DISTANCE", km(totals.distanceKm), "km", Modifier.weight(1f), big = true)
            BigStat("AU VOLANT", hours(totals.durationS), null, Modifier.weight(1f), big = true)
            BigStat("CONSOMMATION", totals.consumption?.let(::dec), "L/100", Modifier.weight(1f), big = true)
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(64.dp), contentAlignment = Alignment.Center) {
                    ShareRing(totals.evPct, Flat.regen, Modifier.fillMaxSize())
                    Text(totals.evPct?.let { "${it.roundToInt()}" } ?: "—", color = Flat.text, fontSize = 20.sp, style = Tnum)
                }
                Spacer(Modifier.width(12.dp))
                Column {
                    Text("ÉLECTRIQUE", color = Flat.text3, fontSize = 11.sp, letterSpacing = 2.sp, fontWeight = FontWeight.Medium)
                    Text("${km(totals.evKm)} km sans essence", color = Flat.text2, fontSize = 13.sp, style = Tnum)
                }
            }
        }
        Spacer(Modifier.height(18.dp))
        Row(Modifier.fillMaxWidth()) {
            BigStat("TRAJETS", "${totals.count}", null, Modifier.weight(1f))
            BigStat("ESSENCE BRÛLÉE", dec(totals.fuelL), "L", Modifier.weight(1f))
            BigStat("ÉNERGIE RÉCUPÉRÉE", dec(totals.kwhRegen), "kWh", Modifier.weight(1f), color = Flat.regen)
            BigStat("TRAJET MOYEN", if (totals.count > 0) km(totals.distanceKm / totals.count) else null, "km", Modifier.weight(1f))
        }

        Spacer(Modifier.height(26.dp))
        // Distance per day, last 14 days
        val days = remember(trips) { lastDays(trips, 14) }
        ChartBlock(
            title = "DISTANCE · 14 DERNIERS JOURS",
            headline = "${km(days.sumOf { it.second.toDouble() }.toFloat())} km",
            xLabels = days.map { it.first },
            centeredLabels = true,
        ) {
            BarChart(
                days.map { it.second }, Modifier.fillMaxWidth().height(110.dp),
                color = { i, _ -> if (i == days.lastIndex) Flat.text else Flat.text2 },
            )
        }

        Spacer(Modifier.height(26.dp))
        // Consumption per trip (oldest → newest), dashed average
        val withConso = remember(trips) { trips.filter { it.consumption != null }.take(24).reversed() }
        ChartBlock(
            title = "CONSOMMATION PAR TRAJET",
            headline = totals.consumption?.let { "moyenne ${dec(it)} L/100" },
            legend = {
                LegendDot("sous la moyenne", Flat.regen)
                LegendDot("au-dessus", Flat.engine)
            },
            xLabels = if (withConso.size >= 2) listOf(shortDate(withConso.first().startMs), shortDate(withConso.last().startMs)) else emptyList(),
        ) {
            val avg = totals.consumption
            BarChart(
                withConso.map { it.consumption }, Modifier.fillMaxWidth().height(110.dp),
                color = { _, v -> if (avg != null && v > avg) Flat.engine else Flat.regen },
                average = avg,
            )
        }

        Spacer(Modifier.height(26.dp))
        Text("RECORDS", color = Flat.text3, fontSize = 11.sp, letterSpacing = 2.sp, fontWeight = FontWeight.Medium)
        Spacer(Modifier.height(8.dp))
        val longest = trips.maxByOrNull { it.distanceKm }
        val thrifty = trips.filter { it.distanceKm >= 3f }.minByOrNull { it.consumption ?: Float.MAX_VALUE }
            ?.takeIf { it.consumption != null }
        val greenest = trips.filter { it.distanceKm >= 2f }.maxByOrNull { it.evDistancePct ?: -1f }
            ?.takeIf { it.evDistancePct != null }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            RecordCard("PLUS LONG", longest?.let { "${km(it.distanceKm)} km" }, longest, Flat.text, Modifier.weight(1f), onOpen)
            RecordCard("PLUS SOBRE", thrifty?.consumption?.let { "${dec(it)} L/100" }, thrifty, Flat.regen, Modifier.weight(1f), onOpen)
            RecordCard("PLUS ÉLECTRIQUE", greenest?.evDistancePct?.let { "${it.roundToInt()} % EV" }, greenest, Flat.regen, Modifier.weight(1f), onOpen)
        }
        Spacer(Modifier.height(24.dp))
    }
}

@Composable
private fun RecordCard(label: String, value: String?, trip: TripStats?, color: Color, modifier: Modifier, onOpen: (Long) -> Unit) {
    Column(
        modifier
            .clip(RoundedCornerShape(12.dp))
            .border(1.dp, Flat.line, RoundedCornerShape(12.dp))
            .clickable(enabled = trip != null) { trip?.let { onOpen(it.id) } }
            .padding(horizontal = 16.dp, vertical = 12.dp),
    ) {
        Text(label, color = Flat.text3, fontSize = 11.sp, letterSpacing = 2.sp, fontWeight = FontWeight.Medium)
        Text(value ?: "—", color = if (value != null) color else Flat.text3, fontSize = 24.sp, fontWeight = FontWeight.Light, style = Tnum)
        Text(trip?.let { "${shortDate(it.startMs)} · ${time(it.startMs)}" } ?: "Pas encore", color = Flat.text3, fontSize = 12.sp, style = Tnum)
    }
}

// ── One trip ───────────────────────────────────────────────────────────────

@Composable
private fun TripDetail(t: TripStats, store: TripStore, onDeleted: () -> Unit) {
    val points by produceState<List<TripPoint>?>(null, t.id) {
        value = withContext(Dispatchers.IO) { store.points(t.id) }
    }
    var confirmDelete by remember(t.id) { mutableStateOf(false) }

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(dayLabel(t.startMs), color = Flat.text2, fontSize = 13.sp, letterSpacing = 2.5.sp, fontWeight = FontWeight.Medium)
                Text(
                    "${time(t.startMs)} → ${time(t.endMs)}   ·   ${duration(t.durationS)}",
                    color = Flat.text3, fontSize = 14.sp, style = Tnum,
                )
            }
            if (confirmDelete) {
                Pill("Annuler", Flat.text2) { confirmDelete = false }
                Spacer(Modifier.width(10.dp))
                Pill("Supprimer définitivement", Flat.alert, onDeleted)
            } else {
                Pill("Supprimer", Flat.text3) { confirmDelete = true }
            }
        }
        Spacer(Modifier.height(12.dp))

        // ── KPIs
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            BigStat("DISTANCE", km(t.distanceKm), "km", Modifier.weight(1f), big = true)
            BigStat(
                "CONSOMMATION", t.consumption?.let(::dec), "L/100", Modifier.weight(1f), big = true,
                note = when (t.fuelSource) {
                    FuelSource.MAF -> "${dec(t.fuelUsedL, 2)} L · débit d'air"
                    FuelSource.TANK -> "${dec(t.fuelUsedL)} L · jauge"
                    FuelSource.NONE -> "non mesurée"
                },
            )
            BigStat("VITESSE MOY.", t.avgSpeed?.roundToInt()?.toString(), "km/h", Modifier.weight(1f), big = true,
                note = "max ${t.maxSpeed.roundToInt()} km/h")
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(64.dp), contentAlignment = Alignment.Center) {
                    ShareRing(t.evDistancePct, Flat.regen, Modifier.fillMaxSize())
                    Text(t.evDistancePct?.let { "${it.roundToInt()}" } ?: "—", color = Flat.text, fontSize = 20.sp, style = Tnum)
                }
                Spacer(Modifier.width(12.dp))
                Column {
                    Text("ÉLECTRIQUE", color = Flat.text3, fontSize = 11.sp, letterSpacing = 2.sp, fontWeight = FontWeight.Medium)
                    Text("${km(t.evKm)} km sans essence", color = Flat.text2, fontSize = 13.sp, style = Tnum)
                }
            }
        }

        // ── Time split
        Spacer(Modifier.height(22.dp))
        val stopped = (t.durationS - t.movingS).coerceAtLeast(0f)
        val petrolMoving = (t.movingS - t.evS).coerceAtLeast(0f)
        ChartBlock(
            title = "RÉPARTITION DU TEMPS",
            legend = {
                LegendDot("électrique ${duration(t.evS)}", Flat.regen)
                LegendDot("thermique ${duration(petrolMoving)}", Flat.engine)
                LegendDot("arrêté ${duration(stopped)}", Flat.text3)
            },
        ) {
            SplitBar(
                listOf(t.evS to Flat.regen, petrolMoving to Flat.engine, stopped to Flat.text3),
                Modifier.fillMaxWidth().height(10.dp),
            )
        }

        val pts = points
        if (pts == null) {
            Spacer(Modifier.height(40.dp))
        } else if (pts.size < 2) {
            Spacer(Modifier.height(24.dp))
            Text("Pas de courbes pour ce trajet.", color = Flat.text3, fontSize = 14.sp)
        } else {
            val axis = timeAxis(pts.last().t)
            Spacer(Modifier.height(26.dp))
            ChartBlock(
                title = "VITESSE",
                headline = "${t.maxSpeed.roundToInt()} km/h max",
                legend = { LegendDot("en électrique", Flat.regen) },
                xLabels = axis,
            ) {
                val top = ((t.maxSpeed / 20f).toInt() + 1) * 20f
                SeriesChart(
                    pts, { it.speed }, Flat.text, 0f, top.coerceAtLeast(40f),
                    Modifier.fillMaxWidth().height(120.dp),
                    band = { (it.speed ?: 0f) >= TripAccumulator.MOVING_KMH && it.rpm != null && it.rpm!! < TripAccumulator.ENGINE_ON_RPM },
                    guideValues = listOf(50f, 90f).filter { it < top },
                )
            }

            Spacer(Modifier.height(26.dp))
            val lo = ((t.socMin ?: 40f) - 5f).coerceAtMost(40f)
            val hi = ((t.socMax ?: 80f) + 5f).coerceAtLeast(80f)
            ChartBlock(
                title = "BATTERIE HYBRIDE",
                headline = if (t.socStart != null && t.socEnd != null)
                    "${t.socStart!!.roundToInt()} % → ${t.socEnd!!.roundToInt()} %" else null,
                xLabels = axis,
            ) {
                SeriesChart(
                    pts, { it.soc }, Flat.text, lo, hi, Modifier.fillMaxWidth().height(90.dp),
                    guideValues = listOf(40f, 80f), fill = false,
                )
            }

            Spacer(Modifier.height(26.dp))
            ChartBlock(
                title = "PUISSANCE BATTERIE",
                headline = "${dec(t.kwhOut, 2)} kWh fournis · ${dec(t.kwhRegen, 2)} kWh récupérés",
                legend = {
                    LegendDot("fournie", Flat.text2)
                    LegendDot("récupérée", Flat.regen)
                },
                xLabels = axis,
            ) {
                PowerChart(pts, Modifier.fillMaxWidth().height(110.dp))
            }

            if (pts.any { (it.fuelRate ?: 0f) > 0f }) {
                Spacer(Modifier.height(26.dp))
                val maxRate = pts.maxOf { it.fuelRate ?: 0f }
                ChartBlock(
                    title = "DÉBIT D'ESSENCE",
                    headline = "${dec(t.fuelUsedL, 2)} L au total",
                    headlineColor = Flat.engine,
                    xLabels = axis,
                ) {
                    SeriesChart(
                        pts, { it.fuelRate }, Flat.engine, 0f, (maxRate * 1.1f).coerceAtLeast(2f),
                        Modifier.fillMaxWidth().height(90.dp),
                    )
                }
            }
        }

        // ── Details
        Spacer(Modifier.height(28.dp))
        Text("DÉTAILS", color = Flat.text3, fontSize = 11.sp, letterSpacing = 2.sp, fontWeight = FontWeight.Medium)
        Spacer(Modifier.height(6.dp))
        val rows = listOfNotNull(
            "Temps moteur thermique" to duration(t.engineS),
            if (t.fuelStartPct != null && t.fuelEndPct != null)
                "Réservoir" to "${t.fuelStartPct!!.roundToInt()} % → ${t.fuelEndPct!!.roundToInt()} %" else null,
            "Puissance max batterie" to "${dec(t.maxKw)} kW",
            "Récupération max" to "${dec(t.maxRegenKw)} kW",
            t.coolantMax?.let { "Moteur, temp. max" to "${it.roundToInt()} °C" },
            t.hvTempMax?.let { "Batterie, temp. max" to "${it.roundToInt()} °C" },
            t.ambient?.let { "Température extérieure" to "${it.roundToInt()} °C" },
            t.socMin?.let { "Batterie min / max" to "${it.roundToInt()} % / ${t.socMax?.roundToInt()} %" },
        )
        rows.chunked(2).forEach { pair ->
            Row(Modifier.fillMaxWidth()) {
                pair.forEachIndexed { i, (k, v) ->
                    DetailRow(k, v, Modifier.weight(1f).padding(end = if (i == 0) 28.dp else 0.dp))
                }
                if (pair.size == 1) Spacer(Modifier.weight(1f))
            }
        }
        Spacer(Modifier.height(24.dp))
    }
}

@Composable
private fun DetailRow(label: String, value: String, modifier: Modifier) {
    Column(modifier) {
        Row(Modifier.fillMaxWidth().padding(vertical = 9.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(label, color = Flat.text2, fontSize = 14.sp, modifier = Modifier.weight(1f))
            Text(value, color = Flat.text, fontSize = 15.sp, style = Tnum)
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(Flat.line))
    }
}

// ── Shared pieces ──────────────────────────────────────────────────────────

@Composable
private fun BigStat(
    label: String, value: String?, unit: String?, modifier: Modifier = Modifier,
    big: Boolean = false, color: Color = Flat.text, note: String? = null,
) {
    Column(modifier) {
        Text(label, color = Flat.text3, fontSize = 11.sp, letterSpacing = 2.sp, fontWeight = FontWeight.Medium)
        Row(verticalAlignment = Alignment.Bottom) {
            Text(
                value ?: "—", color = if (value != null) color else Flat.text3,
                fontSize = if (big) 40.sp else 26.sp, lineHeight = if (big) 44.sp else 30.sp,
                fontWeight = FontWeight.Light, style = Tnum,
            )
            unit?.let {
                Text(" $it", color = Flat.text2, fontSize = 13.sp, modifier = Modifier.padding(bottom = if (big) 7.dp else 4.dp))
            }
        }
        note?.let { Text(it, color = Flat.text3, fontSize = 12.sp, style = Tnum) }
    }
}

@Composable
private fun Pill(text: String, color: Color, onClick: () -> Unit) {
    Text(
        text, color = color, fontSize = 14.sp, fontWeight = FontWeight.Medium, letterSpacing = 1.sp,
        modifier = Modifier
            .clip(RoundedCornerShape(50))
            .border(1.dp, color.copy(alpha = 0.35f), RoundedCornerShape(50))
            .clickable(onClick = onClick)
            .padding(horizontal = 18.dp, vertical = 8.dp),
    )
}

// ── Formatting (French) ────────────────────────────────────────────────────

private val FR = Locale.FRANCE

private fun dec(v: Float, digits: Int = 1) = String.format(FR, "%.${digits}f", v)

/** 3,4 km under 100 km, then whole kilometres with a thin space for thousands. */
private fun km(v: Float) = if (v < 100f) dec(v) else String.format(FR, "%,d", v.roundToInt()).replace(' ', ' ').replace(' ', ' ')

private fun duration(seconds: Float): String {
    val m = (seconds / 60f).roundToInt()
    return when {
        seconds < 60f -> "${seconds.roundToInt()} s"
        m < 60 -> "$m min"
        else -> "${m / 60} h ${"%02d".format(m % 60)}"
    }
}

/** Total driving time: "12 h 30" or "45 min". */
private fun hours(seconds: Float): String = if (seconds < 3600f) duration(seconds) else {
    val m = (seconds / 60f).roundToInt()
    "${m / 60} h ${"%02d".format(m % 60)}"
}

private fun time(ms: Long) = SimpleDateFormat("HH:mm", FR).format(Date(ms))
private fun shortDate(ms: Long) = SimpleDateFormat("d MMM", FR).format(Date(ms))

private fun dayKey(ms: Long): Int {
    val c = Calendar.getInstance().apply { timeInMillis = ms }
    return c.get(Calendar.YEAR) * 1000 + c.get(Calendar.DAY_OF_YEAR)
}

private fun dayLabel(ms: Long): String {
    val today = dayKey(System.currentTimeMillis())
    val yesterday = dayKey(System.currentTimeMillis() - 86_400_000L)
    return when (dayKey(ms)) {
        today -> "AUJOURD'HUI"
        yesterday -> "HIER"
        else -> SimpleDateFormat("EEEE d MMMM", FR).format(Date(ms)).uppercase(FR)
    }
}

/** Kilometres per day for the last [n] days, oldest first, labelled with the day of the month. */
private fun lastDays(trips: List<TripStats>, n: Int): List<Pair<String, Float>> {
    val perDay = trips.groupBy { dayKey(it.startMs) }.mapValues { (_, l) -> l.sumOf { it.distanceKm.toDouble() }.toFloat() }
    val cal = Calendar.getInstance()
    return (n - 1 downTo 0).map { back ->
        val ms = System.currentTimeMillis() - back * 86_400_000L
        cal.timeInMillis = ms
        cal.get(Calendar.DAY_OF_MONTH).toString() to (perDay[dayKey(ms)] ?: 0f)
    }
}

/** Three time labels under a trip chart: start, middle, end. */
private fun timeAxis(endS: Float): List<String> {
    fun lbl(s: Float) = if (endS < 120f) "${s.roundToInt()} s" else "${(s / 60f).roundToInt()} min"
    return listOf("0", lbl(endS / 2f), lbl(endS))
}
