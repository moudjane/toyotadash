import Charts
import SwiftData
import SwiftUI

/// One trip: key figures, time split, then speed / battery / power / fuel-flow charts and details.
struct TripDetailView: View {
    let trip: Trip
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var points: [TripPoint] = []
    @State private var confirmDelete = false

    var body: some View {
        let s = trip.stats
        ScrollView {
            GlassEffectContainer(spacing: 14) {
                VStack(spacing: 14) {
                    kpis(s)
                    GlassCard { timeSplit(s) }
                    if points.count >= 2 {
                        GlassCard { speedChart(s) }
                        GlassCard { socChart(s) }
                        GlassCard { powerChart(s) }
                        if points.contains(where: { ($0.fuelRate ?? 0) > 0 }) { GlassCard { fuelChart(s) } }
                    }
                    GlassCard { details(s) }
                }
                .padding()
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(Fmt.dayTitle(s.start))
        .navigationSubtitle("\(Fmt.time(s.start)) → \(Fmt.time(s.end)) · \(Fmt.duration(s.durationS))")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Supprimer", systemImage: "trash", role: .destructive) { confirmDelete = true }
            }
        }
        .confirmationDialog("Supprimer ce trajet ?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) {
                context.delete(trip)
                try? context.save()
                dismiss()
            }
        }
        .task(id: trip.id) {
            let data = trip.pointsData
            points = await Task.detached { (try? JSONDecoder().decode([TripPoint].self, from: data)) ?? [] }.value
        }
    }

    // MARK: Sections

    private func kpis(_ s: TripStats) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
            kpi("Distance", "road.lanes", Fmt.km(s.distanceKm), "km", note: nil)
            kpi("Consommation", "drop.fill", Fmt.dec(s.consumption), "L/100",
                note: s.fuelSource == .none ? "non mesurée" : "\(Fmt.dec(s.fuelUsedL, 2)) L · \(s.fuelSource.label)")
            kpi("Vitesse moy.", "speedometer", Fmt.int(s.avgSpeed), "km/h", note: "max \(Fmt.int(s.maxSpeed)) km/h")
            kpi("Électrique", "leaf.fill", Fmt.int(s.evDistancePct), "%", note: "\(Fmt.km(s.evKm)) km sans essence", color: .green)
        }
    }

    private func kpi(_ label: String, _ symbol: String, _ value: String, _ unit: String, note: String?, color: Color = .primary) -> some View {
        GlassCard(padding: 14) {
            VStack(alignment: .leading, spacing: 4) {
                CardLabel(text: label, symbol: symbol)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(value).font(.system(size: 30, weight: .light, design: .rounded)).monospacedDigit().foregroundStyle(color)
                    Text(unit).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
                if let note { Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
    }

    private func timeSplit(_ s: TripStats) -> some View {
        let stopped = max(s.durationS - s.movingS, 0)
        let petrol = max(s.movingS - s.evS, 0)
        let parts: [(String, Double, Color)] = [("Électrique", s.evS, .green), ("Thermique", petrol, .orange), ("Arrêté", stopped, .gray)]
        return VStack(alignment: .leading, spacing: 12) {
            CardLabel(text: "Répartition du temps", symbol: "clock")
            Chart(parts, id: \.0) { name, secs, color in
                BarMark(x: .value("s", secs), stacking: .normalized)
                    .foregroundStyle(color)
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .clipShape(.capsule)
            .frame(height: 14)
            HStack(alignment: .top) {
                ForEach(parts, id: \.0) { name, secs, color in
                    VStack(alignment: .leading, spacing: 2) {
                        Label(name, systemImage: "circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .labelStyle(TintedIconLabel(color: color))
                        Text(Fmt.duration(secs)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func speedChart(_ s: TripStats) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardLabel(text: "Vitesse", symbol: "speedometer")
                Spacer()
                Label("en électrique", systemImage: "circle.fill").font(.caption).foregroundStyle(.secondary)
                    .labelStyle(TintedIconLabel(color: .green))
            }
            Chart {
                ForEach(evRuns, id: \.0) { start, end in
                    RectangleMark(xStart: .value("t", start / 60), xEnd: .value("t", end / 60))
                        .foregroundStyle(.green.opacity(0.15))
                }
                ForEach(points) { p in
                    if let v = p.speed {
                        AreaMark(x: .value("min", p.t / 60), y: .value("km/h", v))
                            .foregroundStyle(.linearGradient(colors: [Color.primary.opacity(0.18), .clear], startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("min", p.t / 60), y: .value("km/h", v))
                            .foregroundStyle(Color.primary)
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                    }
                }
            }
            .chartXScale(domain: minutes)
            .chartXAxis { minuteAxis }
            .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine(); AxisValueLabel() } }
            .frame(height: 160)
        }
    }

    private func socChart(_ s: TripStats) -> some View {
        let lo = min((s.socMin ?? 40) - 5, 40)
        let hi = max((s.socMax ?? 80) + 5, 80)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardLabel(text: "Batterie hybride", symbol: "minus.plus.batteryblock.fill")
                Spacer()
                if let a = s.socStart, let b = s.socEnd {
                    Text("\(Fmt.int(a)) % → \(Fmt.int(b)) %").font(.subheadline.weight(.semibold))
                }
            }
            Chart {
                RectangleMark(yStart: .value("%", 40), yEnd: .value("%", 80)).foregroundStyle(.green.opacity(0.08))
                ForEach(points) { p in
                    if let v = p.soc {
                        LineMark(x: .value("min", p.t / 60), y: .value("%", v))
                            .foregroundStyle(.green)
                            .interpolationMethod(.monotone)
                    }
                }
            }
            .chartYScale(domain: lo...hi)
            .chartXScale(domain: minutes)
            .chartXAxis { minuteAxis }
            .chartYAxis { AxisMarks(position: .leading, values: [40, 60, 80]) { _ in AxisGridLine(); AxisValueLabel() } }
            .frame(height: 120)
        }
    }

    private func powerChart(_ s: TripStats) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardLabel(text: "Puissance batterie", symbol: "bolt.fill")
                Spacer()
                Text("\(Fmt.dec(s.kwhOut, 2)) ↑ · \(Fmt.dec(s.kwhRegen, 2)) ↓ kWh").font(.caption.weight(.semibold))
            }
            Chart(bucketedPower, id: \.0) { t, up, down in
                BarMark(x: .value("min", t / 60), yStart: .value("kW", 0), yEnd: .value("kW", up))
                    .foregroundStyle(.secondary)
                BarMark(x: .value("min", t / 60), yStart: .value("kW", -down), yEnd: .value("kW", 0))
                    .foregroundStyle(.green)
            }
            .chartXScale(domain: minutes)
            .chartXAxis { minuteAxis }
            .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine(); AxisValueLabel() } }
            .frame(height: 130)
        }
    }

    private func fuelChart(_ s: TripStats) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardLabel(text: "Débit d'essence", symbol: "fuelpump.fill")
                Spacer()
                Text("\(Fmt.dec(s.fuelUsedL, 2)) L").font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
            }
            Chart(points) { p in
                AreaMark(x: .value("min", p.t / 60), y: .value("L/h", p.fuelRate ?? 0))
                    .foregroundStyle(.linearGradient(colors: [.orange.opacity(0.5), .orange.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.stepEnd)
            }
            .chartXScale(domain: minutes)
            .chartXAxis { minuteAxis }
            .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine(); AxisValueLabel() } }
            .frame(height: 100)
        }
    }

    private func details(_ s: TripStats) -> some View {
        let rows: [(String, String)] = [
            ("Temps moteur thermique", Fmt.duration(s.engineS)),
            s.fuelStartPct.flatMap { a in s.fuelEndPct.map { ("Réservoir", "\(Fmt.int(a)) % → \(Fmt.int($0)) %") } },
            ("Puissance max batterie", "\(Fmt.dec(s.maxKw)) kW"),
            ("Récupération max", "\(Fmt.dec(s.maxRegenKw)) kW"),
            s.coolantMax.map { ("Moteur, temp. max", "\(Fmt.int($0)) °C") },
            s.hvTempMax.map { ("Batterie, temp. max", "\(Fmt.int($0)) °C") },
            s.ambient.map { ("Température extérieure", "\(Fmt.int($0)) °C") },
            s.socMin.map { ("Batterie min / max", "\(Fmt.int($0)) % / \(Fmt.int(s.socMax)) %") },
        ].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 0) {
            CardLabel(text: "Détails", symbol: "list.bullet").padding(.bottom, 6)
            ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                HStack {
                    Text(row.0).foregroundStyle(.secondary)
                    Spacer()
                    Text(row.1).monospacedDigit()
                }
                .font(.subheadline)
                .padding(.vertical, 9)
                if i < rows.count - 1 { Divider() }
            }
        }
    }

    // MARK: Data helpers

    /// Time domain of the charts, in minutes: exactly the trip.
    private var minutes: ClosedRange<Double> { 0...max((points.last?.t ?? 60) / 60, 1) }

    private var minuteAxis: some AxisContent {
        AxisMarks { v in
            AxisGridLine()
            AxisValueLabel { if let m = v.as(Double.self) { Text("\(Int(m)) min") } }
        }
    }

    /// Contiguous EV stretches (start, end) in seconds, for the green bands.
    private var evRuns: [(Double, Double)] {
        var runs: [(Double, Double)] = []
        var start: Double?
        for p in points {
            if p.isEV { if start == nil { start = p.t } }
            else if let s = start { runs.append((s, p.t)); start = nil }
        }
        if let s = start, let last = points.last { runs.append((s, last.t)) }
        return runs
    }

    /// Power peaks per bucket (~150 buckets), so short spikes stay visible.
    private var bucketedPower: [(Double, Double, Double)] {
        guard let end = points.last?.t, end > 0 else { return [] }
        let n = 150
        var up = [Double](repeating: 0, count: n)
        var down = [Double](repeating: 0, count: n)
        for p in points {
            guard let kw = p.kw else { continue }
            let b = min(Int(p.t / end * Double(n - 1)), n - 1)
            if kw > 0 { up[b] = max(up[b], kw) } else { down[b] = max(down[b], -kw) }
        }
        return (0..<n).map { (Double($0) / Double(n - 1) * end, up[$0], down[$0]) }
    }
}

/// Label whose icon takes a colour while the title stays secondary (chart legends).
struct TintedIconLabel: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.foregroundStyle(color).imageScale(.small)
            configuration.title
        }
    }
}
